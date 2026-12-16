import SwiftUI

@main
struct DAXWatchApp: App {
    @StateObject private var store = WatchStore()

    var body: some Scene {
        WindowGroup {
            WatchRootView()
                .environmentObject(store)
                .tint(WatchTheme.accent)
        }
    }
}

enum WatchTheme {
    static let accent = Color(red: 0.25, green: 0.72, blue: 1.0)

    static func color(_ severity: String) -> Color {
        switch severity {
        case "critical": return .red
        case "warning": return .orange
        default: return .blue
        }
    }
}

struct WatchRootView: View {
    @EnvironmentObject var store: WatchStore
    @State private var page = WatchRootView.initialPage

    /// Screenshot runs pass -DAXPage <n>.
    private static var initialPage: Int { UserDefaults.standard.integer(forKey: "DAXPage") }

    var body: some View {
        NavigationStack {
            TabView(selection: $page) {
                StatusPage().tag(0)
                TalkPage().tag(1)
                ListsPage().tag(2)
                DevicesPage().tag(3)
                AlertsPage().tag(4)
            }
            .tabViewStyle(.verticalPage)
        }
        .task { await store.refresh() }
    }
}

// MARK: - Status

struct StatusPage: View {
    @EnvironmentObject var store: WatchStore

    var body: some View {
        let s = store.snapshot
        ScrollView {
            VStack(spacing: 8) {
                HStack {
                    Text("DAX").font(.headline).foregroundStyle(WatchTheme.accent)
                    Spacer()
                    if s.demo { Text("DEMO").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary).fixedSize() }
                }
                Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                    GridRow {
                        tile("Services", "\(s.servicesUp)/\(s.servicesTotal)", s.servicesUp == s.servicesTotal ? .green : .orange)
                        tile("Alerts", "\(s.alerts.count)", s.alerts.isEmpty ? .green : .red)
                    }
                    GridRow {
                        tile("Inside", s.insideTemperature.map { String(format: "%.1f°", $0) } ?? "–", .primary)
                        tile("UPS", s.upsBattery.map { "\(Int($0))%" } ?? "–", .green)
                    }
                }
                if let error = store.error {
                    Text(error).font(.caption2).foregroundStyle(.orange).multilineTextAlignment(.center)
                }
            }
        }
        .navigationTitle("Status")
    }

    private func tile(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.system(.title3, design: .rounded).weight(.semibold)).foregroundStyle(color)
                .minimumScaleFactor(0.6).lineLimit(1)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 54)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Talk to DAX

struct TalkPage: View {
    @EnvironmentObject var store: WatchStore

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                TextFieldLink(prompt: Text("Ask DAX")) {
                    Label("Talk to DAX", systemImage: "waveform")
                        .frame(maxWidth: .infinity)
                } onSubmit: { text in
                    Task { await store.ask(text) }
                }
                .buttonStyle(.borderedProminent)

                if store.asking {
                    ProgressView("Thinking…")
                }
                if let reply = store.lastReply {
                    Text(LocalizedStringKey(reply.text))
                        .font(.footnote)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onTapGesture { store.stopSpeaking() }
                    ForEach(reply.pending) { PendingRow(pending: $0) }
                }
                Text("Saved to History on your iPhone.").font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Ask DAX")
    }
}

struct PendingRow: View {
    @EnvironmentObject var store: WatchStore
    let pending: WatchPending

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(pending.description).font(.footnote.weight(.semibold))
            if let status = store.pendingStatus[pending.id] {
                Text(status).font(.caption2).foregroundStyle(.secondary)
            } else if pending.requiresBiometrics {
                Text("Confirm on your iPhone (Face ID).").font(.caption2).foregroundStyle(.orange)
            } else {
                HStack {
                    Button("Cancel") { Task { await store.cancel(pending) } }
                    Button("Confirm") { Task { await store.confirm(pending) } }.tint(.green)
                }
                .font(.caption)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Lists

struct ListsPage: View {
    @EnvironmentObject var store: WatchStore

    var body: some View {
        List {
            if store.snapshot.lists.isEmpty {
                Text("No lists yet.").foregroundStyle(.secondary)
            }
            ForEach(store.snapshot.lists) { list in
                NavigationLink {
                    ListItemsView(listID: list.id)
                } label: {
                    HStack {
                        Image(systemName: list.icon).foregroundStyle(WatchTheme.accent)
                        Text(list.title).lineLimit(1)
                        Spacer()
                        Text("\(list.items.filter { !$0.done }.count)").foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Lists")
    }
}

struct ListItemsView: View {
    @EnvironmentObject var store: WatchStore
    let listID: String

    var body: some View {
        if let list = store.snapshot.lists.first(where: { $0.id == listID }) {
            List(list.items) { item in
                Button {
                    Task { await store.toggle(item, in: list) }
                } label: {
                    HStack {
                        Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(item.done ? .green : .secondary)
                        Text(item.text).strikethrough(item.done).foregroundStyle(item.done ? .secondary : .primary)
                    }
                }
            }
            .navigationTitle(list.title)
        }
    }
}

// MARK: - House

struct DevicesPage: View {
    @EnvironmentObject var store: WatchStore

    var body: some View {
        List {
            ForEach(store.snapshot.devices) { device in
                Button {
                    Task { await store.toggle(device) }
                } label: {
                    HStack {
                        Image(systemName: icon(device)).foregroundStyle(device.isOn ? .yellow : .secondary)
                        VStack(alignment: .leading) {
                            Text(device.name).lineLimit(1)
                            Text(caption(device)).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("House")
    }

    private func icon(_ d: WatchDevice) -> String {
        switch d.domain {
        case "light": return d.isOn ? "lightbulb.fill" : "lightbulb"
        case "lock": return d.state == "locked" ? "lock.fill" : "lock.open.fill"
        case "cover": return d.isOn ? "door.garage.open" : "door.garage.closed"
        case "scene": return "sparkles"
        case "fan": return "fan.fill"
        default: return "power"
        }
    }

    private func caption(_ d: WatchDevice) -> String {
        switch d.domain {
        case "lock": return d.state == "locked" ? "Locked · unlock on iPhone" : "Unlocked · tap to lock"
        case "cover": return d.isOn ? "Open · tap to close" : "Closed · open on iPhone"
        case "scene": return "Tap to activate"
        default: return d.isOn ? "On" : "Off"
        }
    }
}

// MARK: - Alerts

struct AlertsPage: View {
    @EnvironmentObject var store: WatchStore

    var body: some View {
        List {
            if store.snapshot.alerts.isEmpty {
                Label("All clear", systemImage: "checkmark.shield").foregroundStyle(.green)
            }
            ForEach(store.snapshot.alerts) { alert in
                VStack(alignment: .leading, spacing: 2) {
                    Text(alert.title).font(.footnote.weight(.semibold)).foregroundStyle(WatchTheme.color(alert.severity))
                    Text(alert.date, style: .relative).font(.caption2).foregroundStyle(.secondary)
                }
                .swipeActions {
                    Button("Ack") { Task { await store.acknowledge(alert) } }.tint(.green)
                }
            }
        }
        .navigationTitle("Alerts")
    }
}
