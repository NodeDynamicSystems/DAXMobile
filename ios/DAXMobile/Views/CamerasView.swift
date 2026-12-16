import SwiftUI

// MARK: - Models (Frigate, via the gateway)

struct FrigateCamera: Decodable, Identifiable, Hashable {
    var id: String { name }
    let name: String
    let label: String?
    let online: Bool

    var displayName: String { label ?? name.replacingOccurrences(of: "_", with: " ").capitalized }
}

struct CameraEvent: Decodable, Identifiable, Hashable {
    let id: String
    let camera: String
    let label: String           // person, car, dog, package…
    let score: Double?
    let startTime: Date
    let hasSnapshot: Bool

    var icon: String {
        switch label {
        case "person": return "figure.walk"
        case "car": return "car.fill"
        case "dog", "cat": return "pawprint.fill"
        case "package": return "shippingbox.fill"
        default: return "eye.fill"
        }
    }
}

struct CamerasResponse: Decodable { let cameras: [FrigateCamera] }
struct CameraEventsResponse: Decodable { let events: [CameraEvent] }

// MARK: - Views

struct CamerasView: View {
    @EnvironmentObject var app: DAXAppState
    @State private var selected: FrigateCamera?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if app.visibleCameras.isEmpty {
                    ContentUnavailableView {
                        Label("No cameras yet", systemImage: "video.slash")
                    } description: {
                        Text("Add FRIGATE_URL to the gateway's .env file to see your Frigate cameras here.")
                    }
                    .padding(.top, 40)
                }
                ForEach(app.visibleCameras) { camera in
                    CameraTile(camera: camera)
                        .onTapGesture { selected = camera }
                }
                let events = app.cameraEvents.filter { e in app.visibleCameras.contains { $0.name == e.camera } }
                if !events.isEmpty {
                    SectionHeader("Recent detections")
                    ForEach(events.prefix(12)) { event in
                        CameraEventRow(event: event, cameraName: name(of: event.camera))
                    }
                }
            }
            .padding()
        }
        .background(DAXTheme.background.ignoresSafeArea())
        .refreshable { await app.refresh() }
        .fullScreenCover(item: $selected) { camera in
            CameraDetailView(camera: camera)
        }
    }

    private func name(of camera: String) -> String {
        app.cameras.first { $0.name == camera }?.displayName ?? camera
    }
}

struct CameraTile: View {
    let camera: FrigateCamera

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            CameraFeed(camera: camera)
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 16))
            HStack(spacing: 6) {
                Circle().fill(camera.online ? Color.red : Color.gray).frame(width: 8, height: 8)
                Text(camera.online ? "LIVE" : "OFFLINE").font(.caption2.bold())
                Text(camera.displayName).font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(10)
        }
    }
}

/// A camera picture that refreshes every few seconds while it's on screen.
struct CameraFeed: View {
    @EnvironmentObject var app: DAXAppState
    let camera: FrigateCamera
    var height = 360
    var interval: Double = 3

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if DemoMode.isOn {
                DemoCameraPicture(name: camera.displayName)
            } else if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Rectangle().fill(Color.black)
                ProgressView()
            }
        }
        .task(id: camera.name) {
            guard !DemoMode.isOn else { return }
            while !Task.isCancelled {
                if let data = await app.cameraSnapshot(camera.name, height: height), let ui = UIImage(data: data) {
                    image = ui
                }
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }
}

struct CameraDetailView: View {
    @EnvironmentObject var app: DAXAppState
    @Environment(\.dismiss) private var dismiss
    let camera: FrigateCamera

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    CameraFeed(camera: camera, height: 720, interval: 1)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    Text("Refreshes every second. Smooth live video is coming in a later version.")
                        .font(.caption).foregroundStyle(.secondary)
                    let events = app.cameraEvents.filter { $0.camera == camera.name }
                    SectionHeader(events.isEmpty ? "No recent detections" : "Detections")
                    ForEach(events) { CameraEventRow(event: $0, cameraName: camera.displayName) }
                }
                .padding()
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle(camera.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
        .preferredColorScheme(.dark)
    }
}

struct CameraEventRow: View {
    @EnvironmentObject var app: DAXAppState
    let event: CameraEvent
    let cameraName: String
    @State private var thumbnail: UIImage?

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                if let thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFill()
                } else {
                    DAXTheme.card
                    Image(systemName: event.icon).foregroundStyle(DAXTheme.accent)
                }
            }
            .frame(width: 72, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(event.label.capitalized).font(.subheadline.weight(.semibold))
                Text(cameraName).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(event.startTime.formatted(date: .omitted, time: .shortened)).font(.caption).monospacedDigit()
                if let score = event.score {
                    Text("\(Int(score * 100))%").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .background(DAXTheme.card, in: RoundedRectangle(cornerRadius: 12))
        .task(id: event.id) {
            guard event.hasSnapshot, !DemoMode.isOn,
                  let data = await app.eventSnapshot(event.id), let ui = UIImage(data: data) else { return }
            thumbnail = ui
        }
    }
}

/// Stand-in picture for demo mode: no real camera footage is bundled with the app.
struct DemoCameraPicture: View {
    let name: String

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            ZStack(alignment: .topTrailing) {
                LinearGradient(colors: [Color(red: 0.10, green: 0.13, blue: 0.17), Color(red: 0.03, green: 0.05, blue: 0.07)],
                               startPoint: .top, endPoint: .bottom)
                Canvas { gc, size in
                    // Simple perspective "floor" grid so the frame reads as a camera view.
                    let horizon = size.height * 0.45
                    var path = Path()
                    for i in 0...10 {
                        let x = size.width * CGFloat(i) / 10
                        path.move(to: CGPoint(x: size.width / 2 + (x - size.width / 2) * 0.15, y: horizon))
                        path.addLine(to: CGPoint(x: x, y: size.height))
                    }
                    for j in 1...6 {
                        let t = CGFloat(j) / 6
                        let y = horizon + (size.height - horizon) * t * t
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: size.width, y: y))
                    }
                    gc.stroke(path, with: .color(DAXTheme.accent.opacity(0.18)), lineWidth: 1)
                }
                VStack(alignment: .trailing, spacing: 2) {
                    Text(context.date.formatted(date: .numeric, time: .standard))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                    Text("DEMO · \(name.uppercased())").font(.system(size: 9, weight: .bold, design: .monospaced))
                }
                .foregroundStyle(.white.opacity(0.75))
                .padding(8)
            }
        }
    }
}
