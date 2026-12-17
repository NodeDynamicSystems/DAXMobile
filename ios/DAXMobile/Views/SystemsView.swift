import SwiftUI
import SafariServices

// MARK: - Models

/// A shortcut to one of your services. Stored only on this iPhone (or served by your gateway),
/// never in the app's code, so your hostnames stay private.
struct QuickLink: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var subtitle: String
    var url: String
    var symbol: String
    var group: String

    static let groups = ["Applications & Services", "Infrastructure & Network", "DAX Platform"]
    static let symbols = ["cloud.fill", "photo.on.rectangle", "film.fill", "house.fill", "video.fill", "chart.bar.fill",
                          "shippingbox.fill", "server.rack", "network", "gearshape.2.fill", "lock.shield.fill",
                          "globe", "tv.fill", "doc.text.fill", "externaldrive.fill", "link"]
}

struct LinksResponse: Decodable { let links: [QuickLink] }

struct UPSUnit: Decodable, Identifiable, Hashable {
    var id: String { name }
    let name: String
    let health: String          // online | warning | critical | unknown
    let battery: Double?
    let load: Double?
    let runtime: Double?        // seconds
    let inputVoltage: Double?
    let outputVoltage: Double?
}

struct BackupVM: Decodable, Identifiable, Hashable {
    var id: Int { vmid }
    let vmid: Int
    let name: String
    let status: String          // current | overdue | missing | unknown
    let latestBackup: Date?
    let ageDays: Double?
    let backupSize: Double?
    let backupHost: String?
}

struct BackupSummary: Decodable, Hashable {
    let total: Int
    let current: Int
    let overdue: Int
    let missing: Int
    let archiveCount: Int
    let thresholdDays: Int?
    let vms: [BackupVM]
}

struct CertificateInfo: Decodable, Identifiable, Hashable {
    var id: String { name + (hostname ?? "") }
    let name: String
    let hostname: String?
    let expires: Date?
    let days: Int?

    var status: String {
        guard let days else { return "unknown" }
        if days < 0 { return "expired" }
        if days <= 7 { return "critical" }
        if days <= 30 { return "warning" }
        return "healthy"
    }
}

/// Your existing dashboard collectors (ups.json, backup-health.json, health.json), via the gateway.
struct OpsResponse: Decodable {
    let ups: [UPSUnit]?
    let backups: BackupSummary?
    let certificates: [CertificateInfo]?
    let updated: Date?
}

// MARK: - Systems tab

struct SystemsView: View {
    @EnvironmentObject var app: DAXAppState
    @State private var segment = DemoMode.screen == "sentry" ? 3 : DemoMode.screen == "health" ? 2 : DemoMode.screen == "servers" ? 1 : 0
    @State private var browsing: URL?
    @State private var editing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                OfflineBanner()
                Picker("View", selection: $segment) {
                    Text("Links").tag(0)
                    Text("Servers").tag(1)
                    Text("Health").tag(2)
                    if app.canSeeSentry { Text("Sentry").tag(3) }
                }
                .pickerStyle(.segmented)

                if let error = app.connectionError, segment != 0 {
                    ConnectionBanner(message: error)
                }

                switch segment {
                case 0: linksSection
                case 1: serversSection
                case 3: SentrySection()
                default: healthSection
                }
            }
            .padding()
        }
        .background(DAXTheme.background.ignoresSafeArea())
        .navigationTitle("Systems")
        .refreshable { await app.refresh() }
        .toolbar {
            if segment == 0 {
                Button(editing ? "Done" : "Edit") { editing.toggle() }
            }
        }
        .sheet(item: $browsing) { url in
            SafariView(url: url).ignoresSafeArea()
        }
        .sheet(isPresented: $editing) {
            NavigationStack { LinksEditorView() }
        }
    }

    // MARK: Links

    @ViewBuilder
    private var linksSection: some View {
        if app.links.isEmpty {
            ContentUnavailableView {
                Label("No links yet", systemImage: "link")
            } description: {
                Text("Add the services you use. They're saved only on this iPhone.")
            } actions: {
                Button("Add links") { editing = true }.buttonStyle(.borderedProminent)
            }
        }
        ForEach(QuickLink.groups + otherGroups, id: \.self) { group in
            let items = app.links.filter { $0.group == group }
            if !items.isEmpty {
                SectionHeader(group)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(items) { link in
                        LinkTile(link: link)
                            .onTapGesture { if let url = URL(string: link.url) { browsing = url } }
                            .contextMenu {
                                if let url = URL(string: link.url) {
                                    Button("Open in Safari", systemImage: "safari") { UIApplication.shared.open(url) }
                                    Button("Copy address", systemImage: "doc.on.doc") { UIPasteboard.general.string = link.url }
                                }
                            }
                    }
                }
            }
        }
    }

    private var otherGroups: [String] {
        Array(Set(app.links.map(\.group)).subtracting(QuickLink.groups)).sorted()
    }

    // MARK: Servers

    @ViewBuilder
    private var serversSection: some View {
        if app.nodes.isEmpty {
            Text("No Proxmox data yet.").foregroundStyle(.secondary)
        }
        ForEach(app.nodes) { node in
            SectionHeader(node.name)
            VStack(spacing: 0) {
                NodeCard(node: node).padding(12)
                ForEach(app.guests.filter { $0.node == node.name }) { guest in
                    Divider()
                    HStack {
                        GuestRow(guest: guest)
                        if app.isOwner || app.actingUser?.role == .admin { GuestPowerMenu(guest: guest) }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                }
            }
            .background(DAXTheme.card, in: RoundedRectangle(cornerRadius: 16))
        }
    }

    // MARK: Health

    @ViewBuilder
    private var healthSection: some View {
        let up = app.monitors.filter { $0.status == "up" }.count
        HStack(spacing: 12) {
            StatTile(title: "Services", value: "\(up)/\(app.monitors.count)", caption: "online",
                     systemImage: "waveform.path.ecg", tint: up == app.monitors.count ? .green : .orange)
            StatTile(title: "Alerts", value: "\(app.activeAlerts.count)", caption: "active",
                     systemImage: "bell.badge.fill", tint: app.activeAlerts.isEmpty ? .green : .red)
        }

        if let ups = app.ops?.ups, !ups.isEmpty {
            SectionHeader("Power & UPS")
            ForEach(ups) { UPSCard(ups: $0) }
        }

        if let backups = app.ops?.backups {
            SectionHeader("Backups")
            BackupCard(summary: backups)
        }
        if app.isOwner && app.viewAs == nil {
            if app.ops?.backups == nil { SectionHeader("Backups") }
            GatewayBackupCard()
        }

        if let certs = app.ops?.certificates, !certs.isEmpty {
            SectionHeader("Certificates")
            let sorted = certs.sorted { ($0.days ?? -9999) < ($1.days ?? -9999) }
            VStack(spacing: 0) {
                ForEach(sorted) { cert in
                    CertificateRow(cert: cert).padding(12)
                    if cert != sorted.last { Divider() }
                }
            }
            .background(DAXTheme.card, in: RoundedRectangle(cornerRadius: 16))
        }

        if app.ops == nil {
            Text("UPS, backup and certificate data comes from your dashboard collectors once the gateway is connected.")
                .font(.footnote).foregroundStyle(.secondary)
        }

        SectionHeader("Uptime Kuma")
        ForEach(app.monitors) { MonitorRow(monitor: $0) }
    }
}

// MARK: - Components

struct LinkTile: View {
    let link: QuickLink

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: link.symbol)
                .font(.title3)
                .foregroundStyle(DAXTheme.accent)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(link.name).font(.subheadline.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.85)
                Text(link.subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                Text(URL(string: link.url)?.host ?? link.url)
                    .font(.caption2).foregroundStyle(DAXTheme.accent.opacity(0.8)).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
        .background(DAXTheme.card, in: RoundedRectangle(cornerRadius: 14))
        .contentShape(Rectangle())
    }
}

struct UPSCard: View {
    let ups: UPSUnit

    private var stateText: String {
        ["online": "Utility power", "warning": "On battery / warning", "critical": "Critical"][ups.health] ?? "Status unknown"
    }
    private var color: Color {
        ["online": Color.green, "warning": .orange, "critical": .red][ups.health] ?? .gray
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(ups.name).font(.subheadline.bold())
                Spacer()
                Text(stateText.uppercased()).font(.caption2.bold()).foregroundStyle(color)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(ups.battery.map { "\(Int($0))%" } ?? "–%")
                    .font(.system(size: 34, weight: .bold, design: .rounded)).foregroundStyle(color).monospacedDigit()
                Text("battery").font(.caption).foregroundStyle(.secondary)
            }
            ProgressView(value: (ups.battery ?? 0) / 100).tint(color)
            HStack {
                metric("Load", ups.load.map { "\(Int($0))%" })
                metric("Runtime", ups.runtime.map { "\(Int($0 / 60)) min" })
                metric("Input", ups.inputVoltage.map { "\(Int($0)) V" })
                metric("Output", ups.outputVoltage.map { "\(Int($0)) V" })
            }
        }
        .padding()
        .background(DAXTheme.card, in: RoundedRectangle(cornerRadius: 16))
    }

    private func metric(_ label: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value ?? "N/A").font(.caption.bold()).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct BackupCard: View {
    let summary: BackupSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                stat("\(summary.current)/\(summary.total)", "current", .green)
                stat("\(summary.overdue)", "overdue", summary.overdue > 0 ? .orange : .secondary)
                stat("\(summary.missing)", "missing", summary.missing > 0 ? .red : .secondary)
                stat("\(summary.archiveCount)", "archives", .secondary)
            }
            let problems = summary.vms.filter { $0.status != "current" }
            if problems.isEmpty {
                Label("All monitored VMs have recent local backups.", systemImage: "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(.green)
            } else {
                ForEach(problems) { vm in
                    Label {
                        Text("VM \(vm.vmid) \(vm.name): \(problemText(vm))")
                    } icon: {
                        Image(systemName: vm.status == "missing" ? "xmark.octagon.fill" : "clock.badge.exclamationmark")
                            .foregroundStyle(vm.status == "missing" ? .red : .orange)
                    }
                    .font(.caption)
                }
            }
        }
        .padding()
        .background(DAXTheme.card, in: RoundedRectangle(cornerRadius: 16))
    }

    private func problemText(_ vm: BackupVM) -> String {
        switch vm.status {
        case "missing": return "no local archive found"
        case "overdue": return "last backup \(Int(vm.ageDays ?? 0)) days ago"
        default: return "status unknown"
        }
    }

    private func stat(_ value: String, _ label: String, _ color: Color) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.title3.bold()).monospacedDigit().foregroundStyle(color)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

struct CertificateRow: View {
    let cert: CertificateInfo

    private var color: Color {
        ["healthy": Color.green, "warning": .orange, "critical": .red, "expired": .red][cert.status] ?? .gray
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(cert.name).font(.subheadline)
                Text(cert.hostname ?? "Local certificate").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(cert.status.uppercased()).font(.caption2.bold()).foregroundStyle(color)
                Text(cert.days.map { "\($0) days" } ?? "Unknown").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Link editor

struct LinksEditorView: View {
    @EnvironmentObject var app: DAXAppState
    @Environment(\.dismiss) private var dismiss
    @State private var editingLink: QuickLink?

    var body: some View {
        List {
            ForEach(QuickLink.groups + Array(Set(app.links.map(\.group)).subtracting(QuickLink.groups)).sorted(), id: \.self) { group in
                let items = app.links.filter { $0.group == group }
                if !items.isEmpty {
                    Section(group) {
                        ForEach(items) { link in
                            Button { editingLink = link } label: {
                                Label {
                                    VStack(alignment: .leading) {
                                        Text(link.name).foregroundStyle(.primary)
                                        Text(link.url).font(.caption).foregroundStyle(.secondary)
                                    }
                                } icon: { Image(systemName: link.symbol) }
                            }
                        }
                        .onDelete { offsets in
                            let ids = offsets.map { items[$0].id }
                            app.links.removeAll { ids.contains($0.id) }
                            app.saveLinks()
                        }
                    }
                }
            }
            Section {
                Button("Add link", systemImage: "plus") {
                    editingLink = QuickLink(name: "", subtitle: "", url: "https://", symbol: "link", group: QuickLink.groups[0])
                }
                if app.isPaired && !DemoMode.isOn {
                    Button("Load links from gateway", systemImage: "arrow.down.circle") {
                        Task { await app.loadLinksFromGateway() }
                    }
                }
            } footer: {
                Text("Links are stored only on this iPhone. Your gateway can also provide them from a private file on your server.")
            }
        }
        .navigationTitle("Edit links")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done") { dismiss() } }
        .sheet(item: $editingLink) { link in
            NavigationStack { LinkForm(link: link) }
        }
    }
}

struct LinkForm: View {
    @EnvironmentObject var app: DAXAppState
    @Environment(\.dismiss) private var dismiss
    @State var link: QuickLink

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $link.name)
                TextField("Description", text: $link.subtitle)
                TextField("https://service.example.com", text: $link.url)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            Section("Group") {
                Picker("Group", selection: $link.group) {
                    ForEach(QuickLink.groups, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Section("Icon") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 14) {
                    ForEach(QuickLink.symbols, id: \.self) { symbol in
                        Image(systemName: symbol)
                            .font(.title3)
                            .frame(width: 40, height: 40)
                            .background(symbol == link.symbol ? DAXTheme.accent.opacity(0.3) : Color.clear, in: Circle())
                            .onTapGesture { link.symbol = symbol }
                    }
                }
            }
        }
        .navigationTitle(link.name.isEmpty ? "New link" : link.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    app.upsert(link)
                    dismiss()
                }
                .disabled(link.name.isEmpty || URL(string: link.url)?.host == nil)
            }
        }
    }
}

struct SafariView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.preferredControlTintColor = UIColor(DAXTheme.accent)
        controller.dismissButtonStyle = .done
        return controller
    }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}

extension QuickLink {
    /// Links from the gateway's file may leave out `id`.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        subtitle = (try? c.decode(String.self, forKey: .subtitle)) ?? ""
        url = try c.decode(String.self, forKey: .url)
        symbol = (try? c.decode(String.self, forKey: .symbol)) ?? "link"
        group = (try? c.decode(String.self, forKey: .group)) ?? QuickLink.groups[0]
    }
}
