import SwiftUI

struct HomeView: View {
    @EnvironmentObject var app: DAXAppState

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                OfflineBanner()
                if DemoMode.isOn && !DemoMode.isScreenshotRun {
                    Label("Demo mode: sample data, not your servers", systemImage: "sparkles")
                        .font(.footnote)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(DAXTheme.accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                }
                if let error = app.connectionError {
                    ConnectionBanner(message: error)
                }

                if app.can("app.systems") {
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
                }

                if app.can("app.systems") { intelligenceCard }

                if let briefing = app.inbox.first(where: { $0.kind == "briefing" }) {
                    Button { app.selectedTab = 3 } label: {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: "sun.horizon.fill").font(.title2).foregroundStyle(.orange)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(briefing.title).font(.headline)
                                    if !briefing.read { Circle().fill(DAXTheme.accent).frame(width: 8, height: 8) }
                                }
                                Text(MarkdownText.plain(briefing.body))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(3)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding()
                        .background(DAXTheme.card, in: RoundedRectangle(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)
                }

                if app.canSeePresence, !app.presence.isEmpty { WhosHomeCard() }

                if app.canUseHouse, let home = app.visibleHome, !home.entities.isEmpty { HouseSummaryCard(home: home) }

                if let user = app.me, !app.isOwner, !DemoMode.isOn {
                    Label("Signed in as \(user.fullName)", systemImage: "person.crop.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if DemoMode.isOn, let user = app.viewAs {
                    Label("Previewing as \(user.fullName) (\(user.role.title))", systemImage: "eye")
                        .font(.footnote)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
                }

                if app.can("app.systems") && !problemMonitors.isEmpty {
                    SectionHeader("Services needing attention")
                    ForEach(problemMonitors) { MonitorRow(monitor: $0) }
                }

                if app.can("app.systems") && !app.activeAlerts.isEmpty {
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
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { SettingsView() } label: { Image(systemName: "gearshape") }
            }
            if app.isRefreshing {
                ToolbarItem(placement: .topBarLeading) { ProgressView() }
            }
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
                    if health?.homeAssistant != nil {
                        StatusDot(label: "HA", ok: health?.homeAssistant)
                    }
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


/// At-a-glance house status on the Overview.
struct HouseSummaryCard: View {
    let home: HomeResponse

    private var lightsOn: Int { home.entities.filter { $0.domain == "light" && $0.isOn }.count }
    private var openings: [HomeEntity] {
        home.entities.filter {
            ($0.domain == "binary_sensor" && ["door", "window", "garage_door", "opening"].contains($0.deviceClass ?? "") && $0.state == "on")
            || ($0.domain == "cover" && $0.isOn)
        }
    }
    private var unlocked: [HomeEntity] { home.entities.filter { $0.domain == "lock" && $0.state != "locked" } }
    private var thermostat: HomeEntity? { home.entities.first { $0.domain == "climate" } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("House", systemImage: "house.fill").font(.headline)
            HStack(spacing: 0) {
                metric("\(lightsOn)", "lights on", "lightbulb.fill", lightsOn > 0 ? .yellow : .secondary)
                metric("\(openings.count)", "open", "door.left.hand.open",
                       openings.isEmpty ? .secondary : .orange)
                metric("\(unlocked.count)", "unlocked", "lock.open.fill", unlocked.isEmpty ? .secondary : .orange)
                if let t = thermostat, let current = t.currentTemperature {
                    metric(String(format: "%.1f°", current), "inside", "thermometer.medium", .secondary)
                }
            }
            if !openings.isEmpty || !unlocked.isEmpty {
                Text((unlocked + openings).map(fullName).joined(separator: ", "))
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .padding()
        .background(DAXTheme.card, in: RoundedRectangle(cornerRadius: 16))
    }

    /// "Window" alone is ambiguous on the Overview, so prefix the area: "Kitchen Window".
    private func fullName(_ e: HomeEntity) -> String {
        guard let area = e.area, !e.name.localizedCaseInsensitiveContains(area) else { return e.name }
        return "\(area) \(e.name)"
    }

    private func metric(_ value: String, _ label: String, _ icon: String, _ color: Color) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).foregroundStyle(color)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}
