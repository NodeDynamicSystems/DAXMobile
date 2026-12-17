import CoreLocation
import SwiftUI

// MARK: - Models

struct ActivityEvent: Codable, Identifiable, Hashable {
    let id: String
    let at: Date
    let userId: String?
    let userName: String
    let action: String
    let target: String
    let detail: String?
    let via: String

    var symbol: String {
        let a = action.lowercased()
        if a.contains("unlock") || a.contains("lock") { return "lock.fill" }
        if a.contains("open") || a.contains("close") { return "door.garage.closed" }
        if a.contains("arrived") { return "house.fill" }
        if a.contains("left home") { return "figure.walk" }
        if a.contains("alert") { return "bell.fill" }
        if a.contains("signed") || a.contains("invite") { return "iphone" }
        if a.contains("access") || a.contains("removed") { return "person.badge.key.fill" }
        if a.contains("reboot") || a.contains("start") || a.contains("shut") || a.contains("stop") { return "power" }
        if a.contains("list") { return "checklist" }
        return "lightbulb.fill"
    }
}

struct ActivityResponse: Decodable { let events: [ActivityEvent] }

struct PresencePerson: Codable, Identifiable, Hashable {
    let id: String
    let firstName: String
    let lastName: String
    let home: Bool?
    let since: Date?

    var name: String { "\(firstName) \(lastName)".trimmingCharacters(in: .whitespaces) }
}

struct PresenceResponse: Decodable { let people: [PresencePerson] }

struct DirectoryPerson: Codable, Identifiable, Hashable {
    let id: String
    let firstName: String
    let lastName: String
    var name: String { "\(firstName) \(lastName)".trimmingCharacters(in: .whitespaces) }
}

struct DirectoryResponse: Decodable { let people: [DirectoryPerson] }

struct BackupItem: Codable, Hashable {
    let name: String
    let size: Int
    let createdAt: Date
}

struct BackupStatus: Codable {
    let enabled: Bool
    let keep: Int
    let count: Int
    let last: BackupItem?
    let lastError: String?
}

struct PlacesWatchResponse: Decodable { let places: [String] }

struct PlaceDecision: Decodable {
    let notify: Bool
    let title: String
    let body: String
}

// MARK: - Activity log

struct ActivityView: View {
    @EnvironmentObject private var app: DAXAppState
    @State private var person = "everyone"

    private var shown: [ActivityEvent] {
        person == "everyone" ? app.activity : app.activity.filter { $0.userId == person }
    }

    private var days: [(Date, [ActivityEvent])] {
        let grouped = Dictionary(grouping: shown) { Calendar.current.startOfDay(for: $0.at) }
        return grouped.keys.sorted(by: >).map { ($0, grouped[$0]!.sorted { $0.at > $1.at }) }
    }

    var body: some View {
        List {
            if app.isOwner && app.viewAs == nil {
                Picker("Show", selection: $person) {
                    Text("Everyone").tag("everyone")
                    ForEach(app.people) { Text($0.fullName).tag($0.id) }
                }
            }
            if shown.isEmpty {
                ContentUnavailableView("Nothing yet", systemImage: "clock.arrow.circlepath",
                                       description: Text("Doors, devices, sign-ins and server actions will show here."))
            }
            ForEach(days, id: \.0) { day, events in
                Section(Calendar.current.isDateInToday(day) ? "Today" : Calendar.current.isDateInYesterday(day) ? "Yesterday" : day.formatted(date: .complete, time: .omitted)) {
                    ForEach(events) { event in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: event.symbol)
                                .foregroundStyle(DAXTheme.accent)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(Text(event.userName).bold()) \(event.action.lowercasedFirst)\(event.target == "Home" && event.action.lowercased().hasSuffix("home") ? "" : " " + event.target)")
                                HStack(spacing: 6) {
                                    Text(event.at, style: .time)
                                    if event.via.hasPrefix("DAX") {
                                        Label(event.via == "DAX" ? "via DAX" : "via DAX, confirmed", systemImage: "sparkles")
                                    }
                                }
                                .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .navigationTitle("Activity")
        .refreshable { await app.loadActivity() }
        .task { await app.loadActivity() }
    }
}

private extension String {
    var lowercasedFirst: String {
        guard let first else { return self }
        // Keep names and acronyms as they are ("Turn on Kitchen Lights" → "turned on…" is left to the server).
        return first.lowercased() + dropFirst()
    }
}

// MARK: - Who's home

struct WhosHomeCard: View {
    @EnvironmentObject private var app: DAXAppState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Who's home", systemImage: "house.fill").font(.headline)
                Spacer()
                let count = app.presence.filter { $0.home == true }.count
                Text("\(count) home").font(.caption).foregroundStyle(.secondary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(app.presence) { person in
                        VStack(spacing: 4) {
                            ZStack(alignment: .bottomTrailing) {
                                Circle().fill(DAXTheme.accent.opacity(person.home == true ? 0.25 : 0.08))
                                    .frame(width: 46, height: 46)
                                    .overlay(Text(String(person.firstName.prefix(1))).font(.headline))
                                Circle().fill(person.home == true ? Color.green : person.home == false ? Color.gray : Color.clear)
                                    .frame(width: 13, height: 13)
                                    .overlay(Circle().stroke(DAXTheme.card, lineWidth: 2))
                            }
                            Text(person.firstName).font(.caption)
                            Group {
                                if let since = person.since, person.home != nil {
                                    Text(person.home == true ? "since \(since.formatted(date: .omitted, time: .shortened))" : "away")
                                } else {
                                    Text("unknown")
                                }
                            }
                            .font(.caption2).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .padding()
        .background(DAXTheme.card, in: RoundedRectangle(cornerRadius: 16))
    }
}

/// Tells the gateway when this phone arrives home or leaves, using one geofence around home.
@MainActor
final class HomePresence: NSObject, ObservableObject {
    static let enabledKey = "dax.presence.enabled"
    nonisolated private static let regionID = "dax-home"

    @Published private(set) var enabled = UserDefaults.standard.bool(forKey: HomePresence.enabledKey)
    @Published private(set) var hasHome = UserDefaults.standard.bool(forKey: "dax.presence.hasHome") {
        didSet { UserDefaults.standard.set(hasHome, forKey: "dax.presence.hasHome") }
    }
    @Published var lastError: String?

    var report: (Bool) -> Void = { _ in }
    private var settingHome = false

    /// Created only once someone turns this on, so app launch never waits on Location Services.
    private lazy var manager: CLLocationManager = {
        let m = CLLocationManager()
        m.delegate = self
        return m
    }()

    override init() {
        super.init()
        if enabled { _ = manager }     // keep receiving arrive/leave events
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if on {
            if manager.authorizationStatus != .authorizedAlways { manager.requestAlwaysAuthorization() }
            if !hasHome { setHomeHere() }
        } else {
            for region in manager.monitoredRegions where region.identifier == Self.regionID { manager.stopMonitoring(for: region) }
            hasHome = false
        }
    }

    /// Uses where the phone is right now as home (150 m around it).
    func setHomeHere() {
        settingHome = true
        manager.requestLocation()
    }

    fileprivate func place(at location: CLLocation) {
        let region = CLCircularRegion(center: location.coordinate, radius: 150, identifier: Self.regionID)
        region.notifyOnEntry = true
        region.notifyOnExit = true
        manager.startMonitoring(for: region)
        hasHome = true
        report(true)
    }
}

extension HomePresence: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        Task { @MainActor in
            guard self.settingHome else { return }
            self.settingHome = false
            self.place(at: location)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.lastError = "Couldn't find your location: \(error.localizedDescription)" }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        guard region.identifier == HomePresence.regionID else { return }
        Task { @MainActor in if self.enabled { self.report(true) } }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        guard region.identifier == HomePresence.regionID else { return }
        Task { @MainActor in if self.enabled { self.report(false) } }
    }
}

// MARK: - Server power controls

struct GuestPowerMenu: View {
    @EnvironmentObject private var app: DAXAppState
    let guest: ProxmoxGuest
    @State private var pending: String?
    @State private var result: String?

    private static let titles = ["start": "Start", "shutdown": "Shut down", "reboot": "Reboot", "stop": "Force stop"]

    var body: some View {
        Menu {
            if guest.isRunning {
                Button("Shut down", systemImage: "power") { pending = "shutdown" }
                Button("Reboot", systemImage: "arrow.clockwise") { pending = "reboot" }
                Button("Force stop", systemImage: "stop.fill", role: .destructive) { pending = "stop" }
            } else {
                Button("Start", systemImage: "play.fill") { pending = "start" }
            }
        } label: {
            Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
        }
        .accessibilityLabel("Power options for \(guest.name)")
        .confirmationDialog(pending.map { "\(Self.titles[$0] ?? $0) \(guest.name)?" } ?? "",
                            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible) {
            if let action = pending {
                Button(Self.titles[action] ?? action, role: action == "start" ? nil : .destructive) {
                    Task { result = await app.power(guest, action: action) }
                }
            }
        } message: {
            Text(pending == "stop"
                 ? "Force stop is like pulling the plug. Unsaved work in \(guest.name) is lost. You'll confirm with Face ID."
                 : "You'll confirm with Face ID. This is recorded in Activity.")
        }
        .alert(result ?? "", isPresented: Binding(get: { result != nil }, set: { if !$0 { result = nil } })) {
            Button("OK") {}
        }
    }
}

// MARK: - Gateway backups (Systems › Health, owner only)

struct GatewayBackupCard: View {
    @EnvironmentObject private var app: DAXAppState
    @State private var working = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Gateway backup", systemImage: "externaldrive.badge.checkmark").font(.headline)
                Spacer()
                Button {
                    working = true
                    Task { message = await app.backupNow(); working = false }
                } label: {
                    if working { ProgressView() } else { Text("Back up now").font(.subheadline) }
                }
                .disabled(working)
            }
            if let status = app.backupStatus {
                if let error = status.lastError {
                    Label("Last backup failed: \(error)", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.red)
                }
                if let last = status.last {
                    let age = Date().timeIntervalSince(last.createdAt)
                    Label("Last: \(last.createdAt.formatted(.relative(presentation: .named))) · \(formatBytes(Double(last.size)))",
                          systemImage: age < 30 * 3600 ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(age < 30 * 3600 ? .green : .orange)
                } else {
                    Text("No backups yet. The first runs tonight.").font(.subheadline).foregroundStyle(.secondary)
                }
                Text("Nightly · keeps the last \(status.keep) · \(status.count) stored")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("People, lists, inbox and activity are backed up every night.").font(.caption).foregroundStyle(.secondary)
            }
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DAXTheme.card, in: RoundedRectangle(cornerRadius: 16))
        .task { await app.loadBackups() }
    }
}
