import SwiftUI

struct HomeView: View {
    @EnvironmentObject var app: DAXAppState

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let error = app.connectionError {
                    ConnectionBanner(message: error)
                }

                LazyVGrid(columns: columns, spacing: 12) {
                    StatTile(title: "Nodes",
                             value: app.summary.map { "\($0.nodesOnline)/\($0.nodesTotal)" } ?? "–",
                             caption: "online",
                             systemImage: "server.rack",
                             tint: tint(ok: app.summary.map { $0.nodesOnline == $0.nodesTotal }))
                    StatTile(title: "Guests",
                             value: app.summary.map { "\($0.guestsRunning)/\($0.guestsTotal)" } ?? "–",
                             caption: "VMs and containers running",
                             systemImage: "shippingbox.fill",
                             tint: DAXTheme.accent)
                    StatTile(title: "Services",
                             value: app.summary.map { "\($0.monitorsUp)/\($0.monitorsTotal)" } ?? "–",
                             caption: "Uptime Kuma monitors up",
                             systemImage: "waveform.path.ecg",
                             tint: tint(ok: app.summary.map { $0.monitorsUp == $0.monitorsTotal }))
                    StatTile(title: "Alerts",
                             value: "\(app.activeAlerts.count)",
                             caption: "unacknowledged",
                             systemImage: "bell.badge.fill",
                             tint: app.activeAlerts.isEmpty ? .green : .red)
                }

                intelligenceCard

                if !problemMonitors.isEmpty {
                    SectionHeader("Services needing attention")
                    ForEach(problemMonitors) { MonitorRow(monitor: $0) }
                }

                if !app.activeAlerts.isEmpty {
                    SectionHeader("Latest alerts")
                    ForEach(app.activeAlerts.prefix(3)) { AlertRow(alert: $0) }
                }

                if let last = app.lastRefresh {
                    Text("Updated \(last.formatted(date: .omitted, time: .standard))")
                        .font(.caption2).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding()
        }
        .background(DAXTheme.background.ignoresSafeArea())
        .navigationTitle("DAX")
        .refreshable { await app.refresh() }
        .toolbar {
            if app.isRefreshing { ProgressView() }
        }
    }

    private var problemMonitors: [Monitor] {
        app.monitors.filter { $0.status != "up" }
    }

    private var intelligenceCard: some View {
        let health = app.gatewayHealth
        return HStack(spacing: 14) {
            DAXRing(size: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text("Intelligence").font(.headline)
                HStack(spacing: 12) {
                    StatusDot(label: "LLM", ok: health?.llm)
                    StatusDot(label: "Proxmox", ok: health?.proxmox)
                    StatusDot(label: "Kuma", ok: health?.kuma)
                }
            }
            Spacer()
        }
        .padding()
        .background(DAXTheme.card, in: RoundedRectangle(cornerRadius: 16))
    }

    private func tint(ok: Bool?) -> Color {
        guard let ok else { return .gray }
        return ok ? .green : .orange
    }
}

// MARK: - Shared components

struct StatTile: View {
    let title: String
    let value: String
    let caption: String
    let systemImage: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(tint)
            Text(value)
                .font(.system(size: 30, weight: .semibold, design: .rounded))
                .monospacedDigit()
            Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
        .padding()
        .background(DAXTheme.card, in: RoundedRectangle(cornerRadius: 16))
    }
}

struct StatusDot: View {
    let label: String
    let ok: Bool?

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(ok == nil ? Color.gray : (ok! ? Color.green : Color.red))
                .frame(width: 8, height: 8)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct SectionHeader: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased())
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.top, 8)
    }
}

struct ConnectionBanner: View {
    let message: String
    var body: some View {
        Label(message, systemImage: "wifi.exclamationmark")
            .font(.footnote)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct MonitorRow: View {
    let monitor: Monitor
    var body: some View {
        HStack {
            Circle().fill(DAXTheme.color(forStatus: monitor.status)).frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(monitor.name)
                if let url = monitor.url, !url.isEmpty {
                    Text(url).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if let ms = monitor.responseMs, monitor.status == "up" {
                Text("\(Int(ms)) ms").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            } else {
                Text(monitor.status.capitalized).font(.caption.bold())
                    .foregroundStyle(DAXTheme.color(forStatus: monitor.status))
            }
        }
        .padding(12)
        .background(DAXTheme.card, in: RoundedRectangle(cornerRadius: 12))
    }
}
