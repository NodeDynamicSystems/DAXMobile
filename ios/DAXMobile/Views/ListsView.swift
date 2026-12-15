import SwiftUI
import CoreLocation
import MapKit
import UserNotifications

// MARK: - Model

struct ShoppingItem: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var addedBy: String = "You"
    var reason: String? = nil       // e.g. "Fridge camera: almost empty"
    var addedAt = Date()
    var done = false
    var suggested = false           // DAX suggestions wait for your approval
}

// MARK: - View

struct ShoppingListView: View {
    @EnvironmentObject var app: DAXAppState
    @ObservedObject var grocery: GroceryMonitor
    @State private var newItem = ""
    @FocusState private var adding: Bool

    private var suggestions: [ShoppingItem] { app.shopping.filter { $0.suggested } }
    private var toBuy: [ShoppingItem] { app.shopping.filter { !$0.suggested && !$0.done } }
    private var done: [ShoppingItem] { app.shopping.filter { !$0.suggested && $0.done } }

    var body: some View {
        List {
            Section {
                HStack {
                    Image(systemName: "plus.circle.fill").foregroundStyle(DAXTheme.accent)
                    TextField("Add an item", text: $newItem)
                        .focused($adding)
                        .submitLabel(.done)
                        .onSubmit(add)
                }
            }

            if !suggestions.isEmpty {
                Section {
                    ForEach(suggestions) { item in
                        HStack(spacing: 12) {
                            Image(systemName: "sparkles").foregroundStyle(DAXTheme.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                if let reason = item.reason {
                                    Text(reason).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button { app.approveSuggestion(item, accept: false) } label: {
                                Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Dismiss")
                            Button { app.approveSuggestion(item, accept: true) } label: {
                                Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Add to list")
                        }
                    }
                } header: {
                    Text("Suggested by DAX")
                } footer: {
                    Text("DAX suggests items it notices running low. Nothing is added until you approve it.")
                }
            }

            Section(toBuy.isEmpty ? "Nothing to buy" : "To buy · \(toBuy.count)") {
                ForEach(toBuy) { item in row(item) }
                    .onDelete { delete($0, from: toBuy) }
            }

            if !done.isEmpty {
                Section {
                    ForEach(done) { item in row(item) }
                        .onDelete { delete($0, from: done) }
                } header: {
                    HStack {
                        Text("In the cart")
                        Spacer()
                        Button("Clear") { app.clearDoneShopping() }.font(.caption)
                    }
                }
            }

            Section {
                Toggle(isOn: Binding(get: { grocery.enabled }, set: { app.setGroceryReminders($0) })) {
                    Label("Remind me near grocery stores", systemImage: "cart.badge.clock")
                }
                if grocery.enabled {
                    Text(grocery.status).font(.caption).foregroundStyle(.secondary)
                }
            } footer: {
                Text("When your list isn't empty, DAXMobile alerts you as you pass a grocery store. This runs on your iPhone, so it works even when your server is offline.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(DAXTheme.background.ignoresSafeArea())
    }

    private func row(_ item: ShoppingItem) -> some View {
        Button {
            app.toggleShopping(item)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(item.done ? .green : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).strikethrough(item.done).foregroundStyle(item.done ? .secondary : .primary)
                    if item.addedBy != "You" {
                        Text("Added by \(item.addedBy)").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func add() {
        let name = newItem.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        app.addShopping(name)
        newItem = ""
        adding = true
    }

    private func delete(_ offsets: IndexSet, from items: [ShoppingItem]) {
        let ids = offsets.map { items[$0].id }
        app.removeShopping(ids)
    }
}

// MARK: - Grocery store reminders

/// Watches the grocery stores nearest to you (iOS allows an app about 20 watched places)
/// and notifies you on arrival when your shopping list has items. Runs entirely on the phone.
@MainActor
final class GroceryMonitor: NSObject, ObservableObject {
    static let enabledKey = "dax.grocery.enabled"
    private static let regionPrefix = "grocery|"

    @Published private(set) var enabled = UserDefaults.standard.bool(forKey: GroceryMonitor.enabledKey)
    @Published private(set) var watchedCount = 0
    @Published private(set) var lastError: String?

    /// Items still to buy, supplied by the app state.
    var pendingItems: () -> [String] = { [] }

    private let manager = CLLocationManager()
    private var lastSearchLocation: CLLocation?
    private var lastNotified: [String: Date] = [:]

    var status: String {
        if let lastError { return lastError }
        return watchedCount == 0 ? "Looking for nearby stores…" : "Watching \(watchedCount) nearby grocery stores."
    }

    override init() {
        super.init()
        manager.delegate = self
        watchedCount = manager.monitoredRegions.filter { $0.identifier.hasPrefix(Self.regionPrefix) }.count
        if enabled { manager.startMonitoringSignificantLocationChanges() }
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if on {
            if manager.authorizationStatus != .authorizedAlways { manager.requestAlwaysAuthorization() }
            manager.startMonitoringSignificantLocationChanges()
            if let location = manager.location { Task { await refreshStores(around: location) } }
        } else {
            manager.stopMonitoringSignificantLocationChanges()
            for region in manager.monitoredRegions where region.identifier.hasPrefix(Self.regionPrefix) {
                manager.stopMonitoring(for: region)
            }
            watchedCount = 0
        }
    }

    private func refreshStores(around location: CLLocation) async {
        if let last = lastSearchLocation, last.distance(from: location) < 1500 { return }
        lastSearchLocation = location

        let request = MKLocalPointsOfInterestRequest(center: location.coordinate, radius: 5000)
        request.pointOfInterestFilter = MKPointOfInterestFilter(including: [.foodMarket])
        do {
            let response = try await MKLocalSearch(request: request).start()
            let nearest = response.mapItems
                .compactMap { item -> (String, CLLocationCoordinate2D, CLLocationDistance)? in
                    let coordinate = item.placemark.coordinate
                    let distance = location.distance(from: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude))
                    return (item.name ?? "Grocery store", coordinate, distance)
                }
                .sorted { $0.2 < $1.2 }
                .prefix(18)

            for region in manager.monitoredRegions where region.identifier.hasPrefix(Self.regionPrefix) {
                manager.stopMonitoring(for: region)
            }
            for (index, store) in nearest.enumerated() {
                let region = CLCircularRegion(center: store.1, radius: 150,
                                              identifier: "\(Self.regionPrefix)\(index)|\(store.0)")
                region.notifyOnEntry = true
                region.notifyOnExit = false
                manager.startMonitoring(for: region)
            }
            watchedCount = nearest.count
            lastError = nil
        } catch {
            lastError = "Couldn't look up nearby stores: \(error.localizedDescription)"
        }
    }

    private func arrived(at identifier: String) {
        let items = pendingItems()
        guard !items.isEmpty else { return }
        let store = identifier.components(separatedBy: "|").last ?? "a grocery store"
        if let last = lastNotified[store], Date().timeIntervalSince(last) < 4 * 3600 { return }
        lastNotified[store] = Date()

        let content = UNMutableNotificationContent()
        content.title = "You're near \(store)"
        let preview = items.prefix(4).joined(separator: ", ")
        content.body = "\(items.count) item\(items.count == 1 ? "" : "s") on your list: \(preview)\(items.count > 4 ? "…" : "")"
        content.sound = .default
        content.interruptionLevel = .active
        let request = UNNotificationRequest(identifier: "grocery-\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}

extension GroceryMonitor: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        Task { @MainActor in
            guard self.enabled else { return }
            await self.refreshStores(around: location)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        let identifier = region.identifier
        Task { @MainActor in
            guard self.enabled, identifier.hasPrefix(Self.regionPrefix) else { return }
            self.arrived(at: identifier)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, monitoringDidFailFor region: CLRegion?, withError error: Error) {
        Task { @MainActor in self.lastError = "Store monitoring failed: \(error.localizedDescription)" }
    }
}
