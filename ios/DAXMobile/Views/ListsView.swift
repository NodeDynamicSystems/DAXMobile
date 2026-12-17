import SwiftUI
import CoreLocation
import MapKit
import UserNotifications

// MARK: - Models

/// A kind of place a list can remind you about when you pass one.
enum PlaceKind: String, Codable, CaseIterable, Identifiable {
    case grocery, pharmacy, store, gas, bakery
    case postOffice = "post_office"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .grocery: return "Grocery stores"
        case .pharmacy: return "Pharmacies"
        case .store: return "Hardware & general stores"
        case .gas: return "Gas stations"
        case .bakery: return "Bakeries"
        case .postOffice: return "Post offices"
        }
    }

    var icon: String {
        switch self {
        case .grocery: return "cart.fill"
        case .pharmacy: return "cross.case.fill"
        case .store: return "wrench.and.screwdriver.fill"
        case .gas: return "fuelpump.fill"
        case .bakery: return "birthday.cake.fill"
        case .postOffice: return "envelope.fill"
        }
    }

    var category: MKPointOfInterestCategory {
        switch self {
        case .grocery: return .foodMarket
        case .pharmacy: return .pharmacy
        case .store: return .store
        case .gas: return .gasStation
        case .bakery: return .bakery
        case .postOffice: return .postOffice
        }
    }
}

struct ListItem: Codable, Identifiable, Hashable {
    var id = UUID().uuidString
    var text: String
    var done = false
    var addedBy = "You"
    var reason: String? = nil       // why DAX added or suggested it
    var suggested = false           // suggestions wait for your approval
    var addedAt = Date()
}

/// A list DAX (or you) created: groceries, a project checklist, packing, anything.
struct DAXList: Codable, Identifiable, Hashable {
    var id = UUID().uuidString
    var title: String
    var icon = "checklist"
    var createdBy = "You"
    var place: PlaceKind? = nil
    var items: [ListItem] = []
    var updatedAt = Date()
    var ownerId: String? = nil          // who the list belongs to (nil: this phone's person)
    var sharedWith: [String]? = nil     // people who can also see and edit it

    var isShared: Bool { !(sharedWith ?? []).isEmpty }
    var remaining: [ListItem] { items.filter { !$0.done && !$0.suggested } }
    var suggestions: [ListItem] { items.filter { $0.suggested } }
    var completed: [ListItem] { items.filter { $0.done && !$0.suggested } }
}

struct ListsResponse: Decodable { let lists: [DAXList] }

// MARK: - All lists

struct ListsOverview: View {
    @EnvironmentObject var app: DAXAppState
    @State private var creating = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if app.lists.isEmpty {
                    ContentUnavailableView("No lists yet", systemImage: "checklist",
                                           description: Text("Lists DAX makes for you appear here. Ask DAX to start one, or tap New list."))
                        .padding(.top, 40)
                }
                let sorted = app.lists.sorted { $0.updatedAt > $1.updatedAt }
                let mine = sorted.filter { app.ownsList($0) && !$0.isShared }
                let shared = sorted.filter { !app.ownsList($0) || $0.isShared }
                if !mine.isEmpty {
                    if !shared.isEmpty { SectionHeader("Just me") }
                    ForEach(mine) { listLink($0) }
                }
                if !shared.isEmpty {
                    SectionHeader("Shared")
                    ForEach(shared) { listLink($0) }
                }
                Button {
                    creating = true
                } label: {
                    Label("New list", systemImage: "plus")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.bordered)

                Toggle(isOn: Binding(get: { app.places.enabled }, set: { app.setPlaceReminders($0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Let DAX nudge me near places")
                        Text(app.places.enabled ? app.places.status
                             : "Your phone tells DAX when you pass a store it cares about. DAX decides whether to say anything.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding()
                .background(DAXTheme.card, in: RoundedRectangle(cornerRadius: 16))
            }
            .padding()
        }
        .sheet(isPresented: $creating) {
            NavigationStack { NewListView() }
        }
    }

    private func listLink(_ list: DAXList) -> some View {
        NavigationLink(value: ListRoute(id: list.id)) { ListCard(list: list) }
            .buttonStyle(.plain)
            .contextMenu {
                if app.ownsList(list) {
                    Button("Delete list", systemImage: "trash", role: .destructive) { app.deleteList(list) }
                }
            }
    }
}

/// Navigation value for opening one list.
struct ListRoute: Hashable { let id: String }

struct ListCard: View {
    let list: DAXList

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: list.icon)
                .font(.title2)
                .foregroundStyle(DAXTheme.accent)
                .frame(width: 34)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(list.title).font(.headline)
                    if list.createdBy == "DAX" {
                        Image(systemName: "sparkles").font(.caption).foregroundStyle(DAXTheme.accent)
                            .accessibilityLabel("Made by DAX")
                    }
                    if list.isShared {
                        Image(systemName: "person.2.fill").font(.caption).foregroundStyle(.secondary)
                            .accessibilityLabel("Shared")
                    }
                    Spacer()
                    Text("\(list.remaining.count)").font(.headline).monospacedDigit()
                        .foregroundStyle(list.remaining.isEmpty ? Color.secondary : Color.primary)
                }
                Text(list.remaining.isEmpty ? "All done" : list.remaining.prefix(4).map(\.text).joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 10) {
                    if let place = list.place {
                        Label(place.title, systemImage: "location.fill").font(.caption2).foregroundStyle(.secondary)
                    }
                    if !list.suggestions.isEmpty {
                        Label("\(list.suggestions.count) suggested", systemImage: "sparkles")
                            .font(.caption2).foregroundStyle(DAXTheme.accent)
                    }
                    Spacer()
                    Text(list.updatedAt.formatted(.relative(presentation: .named)))
                        .font(.caption2).foregroundStyle(.tertiary)
                }
            }
        }
        .padding()
        .background(DAXTheme.card, in: RoundedRectangle(cornerRadius: 16))
        .contentShape(Rectangle())
    }
}

// MARK: - One list

struct ListDetailView: View {
    @EnvironmentObject var app: DAXAppState
    @Environment(\.dismiss) private var dismiss
    let listID: String
    @State private var newItem = ""
    @State private var confirmDelete = false
    @FocusState private var adding: Bool

    private var list: DAXList? { app.lists.first { $0.id == listID } }

    var body: some View {
        if let list {
            List {
                Section {
                    HStack {
                        Image(systemName: "plus.circle.fill").foregroundStyle(DAXTheme.accent)
                        TextField("Add an item", text: $newItem)
                            .focused($adding)
                            .submitLabel(.done)
                            .onSubmit { add(to: list) }
                    }
                }

                if !list.suggestions.isEmpty {
                    Section {
                        ForEach(list.suggestions) { item in
                            HStack(spacing: 12) {
                                Image(systemName: "sparkles").foregroundStyle(DAXTheme.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.text)
                                    if let reason = item.reason {
                                        Text(reason).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Button { app.resolveSuggestion(item, in: list, accept: false) } label: {
                                    Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Dismiss")
                                Button { app.resolveSuggestion(item, in: list, accept: true) } label: {
                                    Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Add to list")
                            }
                        }
                    } header: {
                        Text("Suggested by DAX")
                    } footer: {
                        Text("Nothing is added until you approve it.")
                    }
                }

                Section(list.remaining.isEmpty ? "Nothing left" : "To do · \(list.remaining.count)") {
                    ForEach(list.remaining) { row($0, in: list) }
                        .onDelete { remove($0, from: list.remaining, in: list) }
                }

                if !list.completed.isEmpty {
                    Section {
                        ForEach(list.completed) { row($0, in: list) }
                            .onDelete { remove($0, from: list.completed, in: list) }
                    } header: {
                        HStack {
                            Text("Done")
                            Spacer()
                            Button("Clear") { app.clearCompleted(in: list) }.font(.caption)
                        }
                    }
                }

                Section {
                    Picker(selection: Binding(get: { list.place }, set: { app.setPlace($0, for: list) })) {
                        Text("None").tag(PlaceKind?.none)
                        ForEach(PlaceKind.allCases) { Label($0.title, systemImage: $0.icon).tag(PlaceKind?.some($0)) }
                    } label: {
                        Label("Needs", systemImage: "location")
                    }
                } footer: {
                    Text(list.createdBy == "DAX"
                         ? "DAX made this list and keeps it up to date. When you pass this kind of place, DAX decides whether to remind you."
                         : "DAX can see and update this list too, and may remind you when you pass this kind of place.")
                }

                if app.ownsList(list) {
                    Section {
                        ForEach(app.shareablePeople) { person in
                            Toggle(isOn: Binding(
                                get: { (list.sharedWith ?? []).contains(person.id) },
                                set: { app.setShared($0, with: person.id, list: list) })) {
                                Text(person.name)
                            }
                        }
                        if app.shareablePeople.isEmpty {
                            Text("Add people in Settings › People & Access to share lists.").foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("Shared with")
                    } footer: {
                        Text("People you share with can see and edit this list. Nobody else can, and DAX only uses it when one of you asks.")
                    }

                    Section {
                        Button("Delete list", role: .destructive) { confirmDelete = true }
                    }
                } else {
                    Section {
                        Label("Shared with you by \(app.personName(list.ownerId))", systemImage: "person.2.fill")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(DAXTheme.background.ignoresSafeArea())
            .navigationTitle(list.title)
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Delete \(list.title)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    app.deleteList(list)
                    dismiss()
                }
            }
        } else {
            ContentUnavailableView("List not found", systemImage: "checklist")
        }
    }

    private func row(_ item: ListItem, in list: DAXList) -> some View {
        Button {
            app.toggle(item, in: list)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(item.done ? .green : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.text).strikethrough(item.done).foregroundStyle(item.done ? .secondary : .primary)
                    if item.addedBy != "You" {
                        Text("Added by \(item.addedBy)" + (item.reason.map { " · \($0)" } ?? ""))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func add(to list: DAXList) {
        let text = newItem.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        app.addItem(text, to: list)
        newItem = ""
        adding = true
    }

    private func remove(_ offsets: IndexSet, from items: [ListItem], in list: DAXList) {
        app.removeItems(offsets.map { items[$0].id }, from: list)
    }
}

struct NewListView: View {
    @EnvironmentObject var app: DAXAppState
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var place: PlaceKind?
    @State private var sharedWith: Set<String> = []

    var body: some View {
        Form {
            TextField("List name", text: $title)
            Picker("Needs", selection: $place) {
                Text("None").tag(PlaceKind?.none)
                ForEach(PlaceKind.allCases) { Text($0.title).tag(PlaceKind?.some($0)) }
            }
            if !app.shareablePeople.isEmpty {
                Section {
                    ForEach(app.shareablePeople) { person in
                        Toggle(person.name, isOn: Binding(
                            get: { sharedWith.contains(person.id) },
                            set: { if $0 { sharedWith.insert(person.id) } else { sharedWith.remove(person.id) } }))
                    }
                } header: {
                    Text("Share with")
                } footer: {
                    Text(sharedWith.isEmpty ? "Only you can see this list." : "They can see and edit it too.")
                }
            }
        }
        .navigationTitle("New list")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Create") {
                    app.createList(title.trimmingCharacters(in: .whitespaces), place: place, sharedWith: sharedWith.sorted())
                    dismiss()
                }
                .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}

// MARK: - Place reminders

/// Watches the nearest places of each kind DAX cares about (iOS lets an app watch about 20
/// places at once). On arrival it asks DAX, which decides whether a notification is worth it.
@MainActor
final class PlaceMonitor: NSObject, ObservableObject {
    static let enabledKey = "dax.places.enabled"
    private static let prefix = "place|"
    private static let maxRegions = 18

    @Published private(set) var enabled = UserDefaults.standard.bool(forKey: PlaceMonitor.enabledKey)
    @Published private(set) var watchedCount = 0
    @Published private(set) var lastError: String?

    /// Kinds of places DAX wants this phone to notice (from errands and lists), supplied by the app state.
    var wantedPlaces: () async -> Set<PlaceKind> = { [] }
    /// Asks DAX whether passing this place is worth a notification.
    var decide: (PlaceKind, String, Double?) async -> PlaceDecision? = { _, _, _ in nil }

    private let manager = CLLocationManager()
    private var lastSearch: (location: CLLocation, kinds: Set<PlaceKind>)?
    private var lastNotified: [String: Date] = [:]

    var status: String {
        if let lastError { return lastError }
        return watchedCount == 0 ? "DAX doesn't need any places right now." : "Watching \(watchedCount) nearby places for DAX."
    }

    override init() {
        super.init()
        manager.delegate = self
        watchedCount = manager.monitoredRegions.filter { $0.identifier.hasPrefix(Self.prefix) }.count
        if enabled { manager.startMonitoringSignificantLocationChanges() }
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if on {
            if manager.authorizationStatus != .authorizedAlways { manager.requestAlwaysAuthorization() }
            manager.startMonitoringSignificantLocationChanges()
            listsChanged()
        } else {
            manager.stopMonitoringSignificantLocationChanges()
            clearRegions()
        }
    }

    /// Call after lists change or DAX notes an errand, so new places are watched right away.
    func listsChanged() {
        guard enabled, let location = manager.location else { return }
        Task { await refresh(around: location, force: true) }
    }


    private func clearRegions() {
        for region in manager.monitoredRegions where region.identifier.hasPrefix(Self.prefix) {
            manager.stopMonitoring(for: region)
        }
        watchedCount = 0
    }

    private func refresh(around location: CLLocation, force: Bool = false) async {
        let kinds = await wantedPlaces()
        if !force, let last = lastSearch, last.kinds == kinds, last.location.distance(from: location) < 1500 { return }
        lastSearch = (location, kinds)
        guard !kinds.isEmpty else { clearRegions(); return }

        let perKind = max(3, Self.maxRegions / kinds.count)
        var regions: [CLCircularRegion] = []
        for kind in kinds.sorted(by: { $0.rawValue < $1.rawValue }) {
            let request = MKLocalPointsOfInterestRequest(center: location.coordinate, radius: 5000)
            request.pointOfInterestFilter = MKPointOfInterestFilter(including: [kind.category])
            guard let response = try? await MKLocalSearch(request: request).start() else { continue }
            let nearest = response.mapItems
                .map { item -> (String, CLLocationCoordinate2D, CLLocationDistance) in
                    let c = item.placemark.coordinate
                    return (item.name ?? kind.title, c, location.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude)))
                }
                .sorted { $0.2 < $1.2 }
                .prefix(perKind)
            for (index, place) in nearest.enumerated() {
                let region = CLCircularRegion(center: place.1, radius: 150,
                                              identifier: "\(Self.prefix)\(kind.rawValue)|\(index)|\(place.0)")
                region.notifyOnEntry = true
                region.notifyOnExit = false
                regions.append(region)
            }
        }
        clearRegions()
        for region in regions.prefix(Self.maxRegions) { manager.startMonitoring(for: region) }
        watchedCount = min(regions.count, Self.maxRegions)
        lastError = nil
    }

    /// The phone only reports where it is passing; DAX decides whether that's worth saying anything.
    private func arrived(at identifier: String) async {
        let parts = identifier.components(separatedBy: "|")
        guard parts.count >= 4, let kind = PlaceKind(rawValue: parts[1]) else { return }
        let placeName = parts[3...].joined(separator: "|")
        if let last = lastNotified[placeName], Date().timeIntervalSince(last) < 20 * 60 { return }   // don't ask twice in a row
        lastNotified[placeName] = Date()
        let speed = manager.location.map { $0.speed >= 0 ? $0.speed : nil } ?? nil
        guard let decision = await decide(kind, placeName, speed), decision.notify, !decision.title.isEmpty else { return }

        let content = UNMutableNotificationContent()
        content.title = decision.title
        content.body = decision.body
        content.subtitle = "DAX"
        content.sound = .default
        let request = UNNotificationRequest(identifier: "place-\(UUID().uuidString)", content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }
}

extension PlaceMonitor: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        Task { @MainActor in
            guard self.enabled else { return }
            await self.refresh(around: location)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        let identifier = region.identifier
        Task { @MainActor in
            guard self.enabled, identifier.hasPrefix(Self.prefix) else { return }
            await self.arrived(at: identifier)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, monitoringDidFailFor region: CLRegion?, withError error: Error) {
        Task { @MainActor in self.lastError = "Place monitoring failed: \(error.localizedDescription)" }
    }
}
