import Foundation
import SwiftUI
import UIKit

/// Central app state shared by every screen.
@MainActor
final class DAXAppState: ObservableObject {
    // Session
    @Published var isUnlocked = false
    @Published private(set) var config: DAXServerConfig?

    // Infrastructure data
    @Published var summary: Summary?
    @Published var nodes: [ProxmoxNode] = []
    @Published var guests: [ProxmoxGuest] = []
    @Published var monitors: [Monitor] = []
    @Published var alerts: [DAXAlert] = []
    @Published var gatewayHealth: GatewayHealth?
    @Published var lastRefresh: Date?
    @Published var connectionError: String?
    @Published var isRefreshing = false
    /// Set when the gateway couldn't be reached and the screens show the last known state.
    @Published var offlineSince: Date?

    // Home Assistant
    @Published var home: HomeResponse?
    @Published var homeError: String?
    @Published var busyEntities: Set<String> = []

    // Ask DAX: `chat` is the open conversation; finished ones live in `conversations`.
    @Published var chat: [ChatMessage] = []
    @Published var conversations: [Conversation] = []
    private var currentConversationID: UUID?
    private var lastChatActivity = Date.distantPast
    @Published var actionStatus: [String: ActionStatus] = [:]

    enum ActionStatus: Equatable { case working, done, cancelled, failed(String) }
    @Published var isSending = false
    @Published var chatError: String?

    // Inbox
    @Published var inbox: [InboxItem] = []
    /// Sensitive items unlocked with Face ID; forgotten whenever the app locks.
    @Published var revealedSensitive: Set<String> = []

    // House: cameras
    @Published var cameras: [FrigateCamera] = []
    @Published var cameraEvents: [CameraEvent] = []

    // Lists DAX (or you) keep. Cached on the phone so place reminders work offline;
    // changes made while the server is unreachable are sent on the next refresh.
    @Published var lists: [DAXList] = LocalStore.load([DAXList].self, "lists") ?? []
    private var dirtyLists: Set<String> = Set(LocalStore.load([String].self, "lists-dirty") ?? [])
    private var deletedLists: Set<String> = Set(LocalStore.load([String].self, "lists-deleted") ?? [])
    let places = PlaceMonitor()

    // Who is signed in on this phone. The owner pairs with the gateway's master token;
    // everyone else joins with an invite and gets only what the owner allowed.
    @Published var me: DAXUser?
    @Published var isOwner = true
    @Published var managesPeople = false       // an admin the owner allowed to manage people
    @Published var canEmergencySignout = false // an admin the owner allowed to sign out the owner's devices

    /// The owner using the app (in demo: not previewing someone else).
    var actingAsOwner: Bool { DemoMode.isOn ? viewAs == nil : isOwner }

    var canManagePeople: Bool {
        if actingAsOwner { return true }
        guard let user = actingUser else { return false }
        return DemoMode.isOn ? (user.role == .admin && user.permissions[DAXUser.managePeople] == true) : managesPeople
    }
    @Published var withinSchedule = true
    /// Demo mode only: preview the app as another person would see it.
    @Published var viewAs: DAXUser? {
        didSet {
            guard DemoMode.isOn, oldValue?.id != viewAs?.id else { return }
            DemoMode.personID = viewAs?.id
            loadPersonDemoData()
        }
    }

    /// Each previewed person gets their own sample Inbox, lists and Ask DAX history.
    private func loadPersonDemoData() {
        let id = viewAs?.id ?? "owner"
        inbox = LocalStore.load([InboxItem].self, "inbox") ?? DemoMode.inbox(for: id)
        lists = LocalStore.load([DAXList].self, "lists") ?? DemoMode.lists(for: id)
        conversations = LocalStore.load([Conversation].self, "conversations") ?? DemoMode.conversations(for: id)
        chat = []
        currentConversationID = nil
        revealedSensitive = []
    }
    /// An invite link that was opened (daxmobile://join?server=…&code=…), waiting to be used.
    @Published var pendingJoin: JoinLink?

    // Activity, presence, sharing
    @Published var activity: [ActivityEvent] = []
    @Published var presence: [PresencePerson] = []
    @Published var directory: [DirectoryPerson] = []
    let homePresence = HomePresence()

    struct JoinLink: Equatable { let server: String; let code: String; var via: String? = nil }

    func handle(_ url: URL) {
        guard url.scheme == "daxmobile", url.host == "join",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let server = items.first(where: { $0.name == "server" })?.value,
              let code = items.first(where: { $0.name == "code" })?.value else { return }
        // Opening an invite on a phone that's already set up switches it to the invited person.
        if isPaired || DemoMode.isOn {
            DemoMode.setEnabled(false)
            unlink()
        }
        pendingJoin = JoinLink(server: server, code: code, via: items.first(where: { $0.name == "via" })?.value)
    }

    // People & Access, Routines
    @Published var people: [DAXUser] = LocalStore.load([DAXUser].self, "people-v2") ?? [DAXUser(id: "owner", firstName: "You", lastName: "", role: .owner)]
    @Published var routines: [Routine] = LocalStore.load([Routine].self, "routines") ?? DemoMode.defaultRoutines

    // Systems
    @Published var links: [QuickLink] = LocalStore.load([QuickLink].self, "links") ?? []
    @Published var ops: OpsResponse?

    // Navigation
    @Published var selectedTab = 0

    var unreadCount: Int {
        inbox.filter { !$0.read }.count + activeAlerts.count + lists.reduce(0) { $0 + $1.suggestions.count }
    }

    let permissions = PermissionsManager()
    let watch = WatchBridge()
    private let contextProvider = ContextProvider()
    private var client: DAXAPIClient?

    init() {
        places.wantedPlaces = { [weak self] in await self?.placesDAXWants() ?? [] }
        places.decide = { [weak self] kind, name, speed in await self?.askDAXAboutPlace(kind, name: name, speed: speed) }
        homePresence.report = { [weak self] home in self?.reportPresence(home: home) }
        // Routines saved by older versions keep their text; refresh the wording of the ones the app owns.
        if let fresh = DemoMode.defaultRoutines.first(where: { $0.id == "places" }),
           let i = routines.firstIndex(where: { $0.id == "places" }) {
            routines[i].name = fresh.name; routines[i].detail = fresh.detail; routines[i].trigger = fresh.trigger
        }
        if DemoMode.isOn {
            loadDemo()
        } else {
            conversations = LocalStore.load([Conversation].self, "conversations") ?? []
            if let saved = DAXServerConfig.load() { apply(saved) }
        }
        // Also answers the Watch when iOS wakes the app in the background for it.
        watch.start(self)
    }

    private func loadDemo() {
        config = DemoMode.screen == "pairing" ? nil : DemoMode.config
        // Screenshot runs skip Face ID; real use of demo mode still locks.
        isUnlocked = DemoMode.isScreenshotRun ? DemoMode.screen != "lock" : isUnlocked
        gatewayHealth = DemoMode.health
        summary = DemoMode.summary
        nodes = DemoMode.nodes
        guests = DemoMode.guests
        monitors = DemoMode.monitors
        alerts = DemoMode.alerts
        conversations = LocalStore.load([Conversation].self, "conversations") ?? DemoMode.conversations(for: "owner")
        chat = []
        if DemoMode.isScreenshotRun, let first = conversations.first {
            chat = first.messages
            currentConversationID = first.id
        }
        home = DemoMode.home
        inbox = LocalStore.load([InboxItem].self, "inbox") ?? DemoMode.inbox(for: "owner")
        links = LocalStore.load([QuickLink].self, "links") ?? DemoMode.links
        cameras = DemoMode.cameras
        cameraEvents = DemoMode.cameraEvents
        lists = LocalStore.load([DAXList].self, "lists") ?? DemoMode.lists(for: "owner")
        people = LocalStore.load([DAXUser].self, "people-v2") ?? DemoMode.people
        routines = LocalStore.load([Routine].self, "routines") ?? DemoMode.routines
        ops = DemoMode.ops
        presence = DemoMode.presence
        activity = DemoMode.activity
        backupStatus = DemoMode.backupStatus
        if UserDefaults.standard.bool(forKey: "DAXOffline") { offlineSince = Date().addingTimeInterval(-3 * 3600 - 600) }
        if DemoMode.isScreenshotRun {
            selectedTab = DemoMode.tab
            if let id = UserDefaults.standard.string(forKey: "DAXViewAs") {
                viewAs = people.first { $0.id == id }
                if let first = conversations.first, DemoMode.screen == nil { chat = first.messages; currentConversationID = first.id }
            }
        }
        lastRefresh = Date()
    }

    var isPaired: Bool { config != nil }

    var activeAlerts: [DAXAlert] { alerts.filter { !$0.acknowledged } }

    // MARK: Pairing

    /// Tests the gateway before saving, so a typo never gets stored.
    func pair(address: String, token: String) async throws {
        guard let url = DAXServerConfig.normalizedURL(from: address) else {
            throw DAXAPIError.invalidAddress
        }
        let candidate = DAXServerConfig(baseURL: url, token: token.trimmingCharacters(in: .whitespacesAndNewlines))
        let health = try await DAXAPIClient(config: candidate).health()
        candidate.save()
        apply(candidate)
        gatewayHealth = health
        await refresh()
    }

    /// "Explore with sample data" on the pairing screen.
    func enterDemo() {
        DemoMode.setEnabled(true)
        actionStatus = [:]
        loadDemo()
    }

    /// Settings › Leave demo mode: back to the pairing screen.
    func exitDemo() {
        DemoMode.setEnabled(false)
        unlink()
    }

    func unlink() {
        DAXServerConfig.clear()
        OfflineCache.wipe()
        offlineSince = nil
        config = nil
        client = nil
        summary = nil; nodes = []; guests = []; monitors = []; alerts = []; chat = []; home = nil
        conversations = LocalStore.load([Conversation].self, "conversations") ?? []
        currentConversationID = nil
        me = nil
        isOwner = true
        gatewayHealth = nil; lastRefresh = nil; connectionError = nil
    }

    private func apply(_ config: DAXServerConfig) {
        self.config = config
        self.client = DAXAPIClient(config: config)
    }

    // MARK: Lock

    func lock() {
        isUnlocked = false
        revealedSensitive = []
    }

    func unlock() async -> Bool {
        switch await BiometricAuth.authenticate() {
        case .success:
            isUnlocked = true
            return true
        case .failure:
            return false
        }
    }

    // MARK: Data

    func refresh() async {
        if DemoMode.isOn { lastRefresh = Date(); return }
        guard let client, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        var errors: [String] = []
        OfflineCache.beginRefresh()
        defer {
            offlineSince = OfflineCache.takeServedSince()
            if offlineSince != nil { connectionError = nil }      // the banner explains it
        }
        // Who am I? Everything else depends on this person's permissions.
        do {
            let identity = try await client.me()
            // The master key is only for pairing: swap it for this phone's own key, which can be signed out.
            if identity.usingMasterKey == true, let config,
               let token = try? await client.ownerDevice(name: UIDevice.current.name).token {
                let swapped = DAXServerConfig(baseURL: config.baseURL, token: token)
                swapped.save()
                apply(swapped)
                isRefreshing = false
                return await refresh()
            }
            me = identity.user
            isOwner = identity.isOwner
            managesPeople = identity.canManagePeople ?? identity.isOwner
            canEmergencySignout = identity.canEmergencySignout ?? false
            withinSchedule = identity.withinSchedule
        } catch DAXAPIError.unauthorized {
            connectionError = "This phone was signed out by the owner. Pair again with a new invite."
            return
        } catch {
            errors.append(error.localizedDescription)
        }

        async let healthTask = client.health()
        await pushDirtyLists(client)
        async let inboxTask = client.inbox()

        do { gatewayHealth = try await healthTask } catch { errors.append(error.localizedDescription) }
        if let items = try? await inboxTask.items { inbox = items }

        if can("app.systems") {
            async let summaryTask = client.summary()
            async let nodesTask = client.nodes()
            async let monitorsTask = client.monitors()
            async let alertsTask = client.alerts()
            async let opsTask = client.ops()
            do { summary = try await summaryTask } catch { errors.append(error.localizedDescription) }
            do {
                let n = try await nodesTask
                nodes = n.nodes.sorted { $0.name < $1.name }
                guests = n.guests.sorted { ($0.node, $0.vmid) < ($1.node, $1.vmid) }
            } catch { errors.append(error.localizedDescription) }
            do { monitors = try await monitorsTask.monitors.sorted(by: monitorOrder) } catch { errors.append(error.localizedDescription) }
            do { alerts = try await alertsTask.alerts.sorted { $0.createdAt > $1.createdAt } } catch { errors.append(error.localizedDescription) }
            if let feeds = try? await opsTask { ops = feeds }
            if links.isEmpty { await loadLinksFromGateway() }
        } else {
            summary = nil; nodes = []; guests = []; monitors = []; alerts = []; ops = nil
        }

        if canUseHouse {
            do {
                home = try await client.home()
                homeError = nil
            } catch DAXAPIError.badStatus(404, _) {
                home = nil          // Home Assistant isn't configured on the gateway
                homeError = nil
            } catch {
                homeError = error.localizedDescription
            }
        } else {
            home = nil
        }

        if can("app.cameras") {
            async let camerasTask = client.cameras()
            async let eventsTask = client.cameraEvents()
            if let list = try? await camerasTask.cameras { cameras = list }
            if let list = try? await eventsTask.events { cameraEvents = list }
        } else {
            cameras = []; cameraEvents = []
        }

        if can("app.lists"), let remote = try? await client.lists().lists {
            // Server wins, except for lists changed here that haven't reached it yet.
            let local = Dictionary(uniqueKeysWithValues: lists.map { ($0.id, $0) })
            lists = remote.filter { !deletedLists.contains($0.id) }.map { dirtyLists.contains($0.id) ? (local[$0.id] ?? $0) : $0 }
                + lists.filter { list in dirtyLists.contains(list.id) && !remote.contains { $0.id == list.id } }
            saveListsLocally()
        }

        if canManagePeople, let remote = try? await client.users().users { people = remote }
        if can("app.lists"), let remote = try? await client.directory().people { directory = remote }
        if canSeePresence, let remote = try? await client.presence().people { presence = remote }

        connectionError = errors.first
        if errors.count < 5 { lastRefresh = Date() }
    }

    private func monitorOrder(_ a: Monitor, _ b: Monitor) -> Bool {
        // Problems first, then alphabetical.
        let rank: (String) -> Int = { $0 == "down" ? 0 : $0 == "pending" ? 1 : $0 == "maintenance" ? 2 : 3 }
        return (rank(a.status), a.name.lowercased()) < (rank(b.status), b.name.lowercased())
    }

    func acknowledge(_ alert: DAXAlert) async { await setAcknowledged(alert, true) }

    /// Acknowledge, or reopen an alert you acknowledged earlier.
    func setAcknowledged(_ alert: DAXAlert, _ acknowledged: Bool) async {
        alerts = alerts.map {
            $0.id == alert.id
                ? DAXAlert(id: $0.id, severity: $0.severity, title: $0.title, message: $0.message,
                           source: $0.source, createdAt: $0.createdAt, acknowledged: acknowledged)
                : $0
        }
        guard !DemoMode.isOn, let client else { return }
        do {
            try await client.setAcknowledged(alertID: alert.id, acknowledged)
            alerts = try await client.alerts().alerts.sorted { $0.createdAt > $1.createdAt }
        } catch {
            connectionError = error.localizedDescription
        }
    }

    // MARK: Home Assistant

    static let sensitiveActions: Set<String> = ["lock.unlock", "cover.open"]

    /// A direct tap on a device tile. Unlocking and opening ask for Face ID first.
    func perform(_ entity: HomeEntity, action: String, value: Double? = nil) async {
        if offlineSince != nil {
            homeError = "DAX isn't reachable right now, so \(entity.name) wasn't changed."
            return
        }
        if Self.sensitiveActions.contains("\(entity.domain).\(action)") {
            guard case .success = await BiometricAuth.authenticate(reason: "\(action.capitalized) \(entity.name)") else { return }
        }
        busyEntities.insert(entity.entityId)
        defer { busyEntities.remove(entity.entityId) }

        if DemoMode.isOn {
            applyLocally(entity, action: action, value: value)
            return
        }
        guard let client else { return }
        do {
            let response = try await client.homeAction(entityId: entity.entityId, action: action, value: value)
            if let updated = response.entity { replace(updated) }
        } catch {
            homeError = error.localizedDescription
        }
    }

    func confirm(_ pending: PendingAction) async {
        if pending.requiresBiometrics {
            guard case .success = await BiometricAuth.authenticate(reason: pending.description) else { return }
        }
        actionStatus[pending.id] = .working
        if DemoMode.isOn {
            if let entity = home?.entities.first(where: { $0.entityId == pending.entityId }) {
                applyLocally(entity, action: pending.action, value: pending.value)
            }
            actionStatus[pending.id] = .done
            return
        }
        guard let client else { return }
        do {
            let response = try await client.confirm(pending)
            if let updated = response.entity { replace(updated) }
            actionStatus[pending.id] = .done
        } catch {
            actionStatus[pending.id] = .failed(error.localizedDescription)
        }
    }

    func cancel(_ pending: PendingAction) async {
        actionStatus[pending.id] = .cancelled
        if !DemoMode.isOn { try? await client?.cancel(pending) }
    }

    private func replace(_ entity: HomeEntity) {
        guard let current = home else { return }
        let entities = current.entities.map { $0.entityId == entity.entityId ? entity : $0 }
        home = HomeResponse(areas: current.areas, entities: entities)
    }

    private func applyLocally(_ entity: HomeEntity, action: String, value: Double?) {
        var e = entity
        switch action {
        case "turn_on": e.state = entity.domain == "climate" ? "heat" : "on"
            if let value { e.brightnessPct = Int(value) }
        case "turn_off": e.state = "off"
        case "toggle": e.state = entity.isOn ? "off" : "on"
        case "lock": e.state = "locked"
        case "unlock": e.state = "unlocked"
        case "open": e.state = "open"
        case "close": e.state = "closed"
        case "set_temperature": e.targetTemperature = value
        default: break
        }
        replace(e)
    }

    // MARK: Ask DAX

    /// Sends a message and returns DAX's reply text (used by voice mode to speak it).
    @discardableResult
    func send(_ text: String, viaVoice: Bool = false) async -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSending else { return nil }
        chatError = nil
        lastChatActivity = Date()
        chat.append(ChatMessage(role: "user", content: trimmed, viaVoice: viaVoice))
        saveConversation()

        if DemoMode.isOn {
            isSending = true
            try? await Task.sleep(nanoseconds: 700_000_000)
            isSending = false
            var reply = DemoMode.reply(to: trimmed, person: viewAs?.id ?? "owner")
            let lower = trimmed.lowercased()
            if let addRange = lower.range(of: "add "), lower.distance(from: lower.startIndex, to: addRange.lowerBound) <= 7,
               let toRange = lower.range(of: " to ", options: .backwards), toRange.lowerBound > addRange.upperBound {
                let what = String(lower[addRange.upperBound..<toRange.lowerBound])
                let listName = String(lower[toRange.upperBound...])
                    .replacingOccurrences(of: "my ", with: "").replacingOccurrences(of: "the ", with: "")
                    .replacingOccurrences(of: " list", with: "").trimmingCharacters(in: CharacterSet(charactersIn: " .!"))
                reply = ChatMessage(role: "assistant", content: demoAddToList(what, listTitle: listName), toolsUsed: ["add_list_items"])
            }
            reply.viaVoice = viaVoice
            chat.append(reply)
            saveConversation()
            return reply.content
        }

        guard let client else { return nil }
        isSending = true
        defer { isSending = false }
        do {
            let context = await contextProvider.snapshot()
            // Keep the request small: the last 20 turns are plenty of history.
            let history = Array(chat.suffix(20))
            let response = try await client.chat(messages: history, context: context)
            chat.append(ChatMessage(role: "assistant", content: response.reply, toolsUsed: response.toolsUsed,
                                    pendingActions: response.pendingActions ?? [], viaVoice: viaVoice))
            saveConversation()
            lastChatActivity = Date()
            if response.toolsUsed.contains(where: { $0.contains("errand") || $0.contains("list") }) { places.listsChanged() }
            return response.reply
        } catch {
            chatError = error.localizedDescription
            return nil
        }
    }

    // MARK: Cameras

    func cameraSnapshot(_ camera: String, height: Int) async -> Data? {
        try? await client?.data("/api/cameras/\(camera)/latest.jpg?h=\(height)")
    }

    func eventSnapshot(_ id: String) async -> Data? {
        try? await client?.data("/api/cameras/events/\(id)/thumbnail.jpg")
    }

    // MARK: Lists

    private func saveListsLocally() {
        LocalStore.save(lists, "lists")
        LocalStore.save(Array(dirtyLists), "lists-dirty")
        LocalStore.save(Array(deletedLists), "lists-deleted")
        places.listsChanged()
    }

    /// Apply a change to one list, save it, and send it to the gateway.
    private func mutateList(_ id: String, _ change: (inout DAXList) -> Void) {
        guard let i = lists.firstIndex(where: { $0.id == id }) else { return }
        change(&lists[i])
        lists[i].updatedAt = Date()
        dirtyLists.insert(id)
        saveListsLocally()
        let list = lists[i]
        if !DemoMode.isOn, let client {
            Task {
                if (try? await client.saveList(list)) != nil {
                    dirtyLists.remove(list.id)
                    saveListsLocally()
                }
            }
        }
    }

    private func pushDirtyLists(_ client: DAXAPIClient) async {
        for id in deletedLists {
            if (try? await client.deleteList(id: id)) != nil { deletedLists.remove(id) }
        }
        for list in lists where dirtyLists.contains(list.id) {
            if (try? await client.saveList(list)) != nil { dirtyLists.remove(list.id) }
        }
        saveListsLocally()
    }

    // MARK: Sharing lists

    /// The person using the app right now (or being previewed).
    var currentPersonID: String { viewAs?.id ?? me?.id ?? "owner" }

    func ownsList(_ list: DAXList) -> Bool { (list.ownerId ?? currentPersonID) == currentPersonID }

    var shareablePeople: [DirectoryPerson] {
        let everyone = DemoMode.isOn || directory.isEmpty
            ? people.map { DirectoryPerson(id: $0.id, firstName: $0.firstName, lastName: $0.lastName) }
            : directory
        return everyone.filter { $0.id != currentPersonID }
    }

    func personName(_ id: String?) -> String {
        guard let id else { return "someone" }
        let name = directory.first { $0.id == id }?.firstName ?? people.first { $0.id == id }?.firstName
        guard let name, !name.isEmpty, name != "You" else { return id == "owner" ? "the owner" : "someone" }
        return name
    }

    func setShared(_ shared: Bool, with personID: String, list: DAXList) {
        mutateList(list.id) { list in
            var set = Set(list.sharedWith ?? [])
            if shared { set.insert(personID) } else { set.remove(personID) }
            list.sharedWith = set.sorted()
        }
    }

    // MARK: Places (DAX decides)

    private var listPlaces: Set<PlaceKind> { Set(lists.compactMap { $0.remaining.isEmpty ? nil : $0.place }) }

    func placesDAXWants() async -> Set<PlaceKind> {
        if !DemoMode.isOn, let client, let remote = try? await client.placesToWatch().places {
            return Set(remote.compactMap(PlaceKind.init(rawValue:)))
        }
        return listPlaces
    }

    func askDAXAboutPlace(_ kind: PlaceKind, name: String, speed: Double?) async -> PlaceDecision? {
        if !DemoMode.isOn, let client {
            return try? await client.passing(place: kind.rawValue, name: name, speed: speed)
        }
        // Demo: what DAX might say.
        let needed = lists.filter { $0.place == kind && !$0.remaining.isEmpty }
        guard !needed.isEmpty else { return nil }
        let items = needed.flatMap { $0.remaining.map(\.text) }
        return PlaceDecision(notify: true, title: "\(name) is right here",
                             body: "You still need \(items.prefix(4).joined(separator: ", ")). Want to stop?")
    }

    // MARK: Activity & presence

    var canSeePresence: Bool { can("app.presence") }

    func loadActivity() async {
        if DemoMode.isOn {
            let id = viewAs?.id
            activity = DemoMode.activity.filter { id == nil || $0.userId == id }
            return
        }
        if let client, let events = try? await client.activity().events { activity = events }
    }

    func reportPresence(home: Bool) {
        guard !DemoMode.isOn, let client else { return }
        Task { try? await client.reportPresence(home: home) }
    }

    /// Start, shut down, reboot or force-stop a VM or container, after Face ID.
    func power(_ guest: ProxmoxGuest, action: String) async -> String {
        let verb = ["start": "Starting", "shutdown": "Shutting down", "reboot": "Rebooting", "stop": "Stopping"][action] ?? action
        guard case .success = await BiometricAuth.authenticate(reason: "\(verb) \(guest.name)") else {
            return "Not confirmed, nothing was changed."
        }
        if DemoMode.isOn {
            if let i = guests.firstIndex(where: { $0.id == guest.id }) {
                guests[i].status = (action == "start" || action == "reboot") ? "running" : "stopped"
            }
            return "\(verb) \(guest.name). (Demo: nothing was sent.)"
        }
        guard let client else { return "Not connected." }
        do {
            try await client.power(node: guest.node, kind: guest.type, vmid: guest.vmid, action: action)
            Task { try? await Task.sleep(for: .seconds(4)); await refresh() }
            return "\(verb) \(guest.name). It can take a minute."
        } catch DAXAPIError.forbidden {
            return "You don't have permission to do that."
        } catch {
            return "Proxmox didn't accept that: \(error.localizedDescription)"
        }
    }

    func createList(_ title: String, place: PlaceKind?, sharedWith: [String] = []) {
        var list = DAXList(title: title, place: place)
        list.ownerId = currentPersonID
        list.sharedWith = sharedWith.isEmpty ? nil : sharedWith
        lists.insert(list, at: 0)
        mutateList(list.id) { _ in }
    }

    func deleteList(_ list: DAXList) {
        lists.removeAll { $0.id == list.id }
        dirtyLists.remove(list.id)
        if !DemoMode.isOn { deletedLists.insert(list.id) }
        saveListsLocally()
        if !DemoMode.isOn, let client {
            Task {
                if (try? await client.deleteList(id: list.id)) != nil {
                    deletedLists.remove(list.id)
                    saveListsLocally()
                }
            }
        }
    }

    func addItem(_ text: String, to list: DAXList) {
        mutateList(list.id) { $0.items.insert(ListItem(text: text), at: 0) }
    }

    func toggle(_ item: ListItem, in list: DAXList) {
        mutateList(list.id) { l in
            if let i = l.items.firstIndex(where: { $0.id == item.id }) { l.items[i].done.toggle() }
        }
    }

    func removeItems(_ ids: [String], from list: DAXList) {
        mutateList(list.id) { $0.items.removeAll { ids.contains($0.id) } }
    }

    func clearCompleted(in list: DAXList) {
        mutateList(list.id) { $0.items.removeAll { $0.done && !$0.suggested } }
    }

    func resolveSuggestion(_ item: ListItem, in list: DAXList, accept: Bool) {
        mutateList(list.id) { l in
            guard let i = l.items.firstIndex(where: { $0.id == item.id }) else { return }
            if accept { l.items[i].suggested = false } else { l.items.remove(at: i) }
        }
    }

    func setPlace(_ place: PlaceKind?, for list: DAXList) {
        mutateList(list.id) { $0.place = place }
    }

    /// Demo only: what DAX would do on the server when you ask it to add something.
    func demoAddToList(_ text: String, listTitle: String?) -> String {
        let target = lists.first { l in listTitle.map { l.title.localizedCaseInsensitiveContains($0) } ?? false }
            ?? lists.first { $0.place == .grocery } ?? lists.first
        guard let target else {
            createList("To do", place: nil)
            return demoAddToList(text, listTitle: "To do")
        }
        let items = text.components(separatedBy: CharacterSet(charactersIn: ",&"))
            .flatMap { $0.components(separatedBy: " and ") }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        mutateList(target.id) { l in
            for name in items.reversed() { l.items.insert(ListItem(text: name.prefix(1).uppercased() + name.dropFirst(), addedBy: "DAX"), at: 0) }
        }
        return "Added \(items.joined(separator: ", ")) to **\(target.title)**."
    }

    // MARK: People & Access

    static let accessGroupOrder = ["App", "Cameras", "Doors & locks", "Rooms", "Servers"]

    var accessResources: [AccessResource] {
        var list: [AccessResource] = [
            AccessResource(id: "app.house", name: "House devices", group: "App", icon: "house.fill"),
            AccessResource(id: "app.cameras", name: "Cameras tab", group: "App", icon: "video.fill"),
            AccessResource(id: "app.lists", name: "Lists", group: "App", icon: "checklist"),
            AccessResource(id: "app.askdax", name: "Ask DAX", group: "App", icon: "bubble.left.and.text.bubble.right.fill"),
            AccessResource(id: "app.inbox", name: "Inbox", group: "App", icon: "tray.fill"),
            AccessResource(id: "app.systems", name: "Systems and servers", group: "App", icon: "server.rack"),
            AccessResource(id: "app.presence", name: "Who's home", group: "App", icon: "house.and.flag.fill"),
        ]
        list += cameras.map { AccessResource(id: "camera.\($0.name)", name: $0.displayName, group: "Cameras", icon: "video") }
        if let entities = home?.entities {
            list += entities.filter { $0.domain == "lock" || $0.domain == "cover" }.map {
                AccessResource(id: "entity.\($0.entityId)", name: $0.name, group: "Doors & locks",
                               icon: $0.domain == "lock" ? "lock.fill" : "door.garage.closed")
            }
        }
        list += (home?.areas ?? []).map { AccessResource(id: "area.\($0.id)", name: $0.name, group: "Rooms", icon: "square.split.bottomrightquarter") }
        list += nodes.map { AccessResource(id: "node.\($0.name)", name: $0.name, group: "Servers", icon: "cpu") }
        return list
    }

    var accessGroups: [String] {
        let present = Set(accessResources.map(\.group))
        return Self.accessGroupOrder.filter { present.contains($0) }
    }

    func presetPermissions(for role: DAXUser.Role) -> [String: Bool] {
        var result: [String: Bool] = [:]
        for r in accessResources {
            switch role {
            case .owner, .admin: result[r.id] = true
            case .member: result[r.id] = r.group != "Servers" && r.id != "app.systems"
            case .guest, .custom: result[r.id] = false
            }
        }
        return result
    }

    func savePerson(_ user: DAXUser) {
        if let i = people.firstIndex(where: { $0.id == user.id }) { people[i] = user } else { people.append(user) }
        LocalStore.save(people, "people-v2")
        if !DemoMode.isOn, let client {
            Task {
                do { _ = try await client.saveUser(user) } catch { connectionError = "Couldn't save \(user.firstName): \(error.localizedDescription)" }
            }
        }
    }

    /// Removing someone ends their access now; the gateway keeps their data for 180 days.
    func removePerson(_ user: DAXUser) {
        guard user.role != .owner else { return }
        if let i = people.firstIndex(where: { $0.id == user.id }) {
            people[i].active = false
            people[i].deletion = DAXUser.DeletionRequest(requestedAt: Date(), purgeAfter: Date().addingTimeInterval(180 * 86_400))
        }
        LocalStore.save(people, "people-v2")
        if !DemoMode.isOn, let client {
            Task {
                try? await client.deleteUser(id: user.id)
                if let remote = try? await client.users().users { people = remote }
            }
        }
    }

    func setDeletionHold(_ hold: Bool, reason: String, for user: DAXUser) async {
        let reason = reason.trimmingCharacters(in: .whitespaces)
        if !DemoMode.isOn, let client,
           let saved = try? await client.setDeletionHold(userID: user.id, hold: hold, reason: reason.isEmpty ? nil : reason) {
            replacePerson(saved)
        } else if DemoMode.isOn, let i = people.firstIndex(where: { $0.id == user.id }) {
            people[i].deletion?.hold = hold
            people[i].deletion?.holdReason = hold && !reason.isEmpty ? reason : nil
            LocalStore.save(people, "people-v2")
        }
    }

    func cancelDeletion(for user: DAXUser) async {
        if !DemoMode.isOn, let client, let saved = try? await client.cancelDeletion(userID: user.id) {
            replacePerson(saved)
        } else if DemoMode.isOn, let i = people.firstIndex(where: { $0.id == user.id }) {
            people[i].deletion = nil
            LocalStore.save(people, "people-v2")
        }
    }

    private func replacePerson(_ user: DAXUser) {
        if let i = people.firstIndex(where: { $0.id == user.id }) { people[i] = user } else { people.append(user) }
        LocalStore.save(people, "people-v2")
    }

    /// "Delete my data": ends this person's access now; the owner's server deletes the data after 180 days.
    func requestMyDeletion() async -> String? {
        guard case .success = await BiometricAuth.authenticate(reason: "Delete your DAX data") else { return "Not confirmed." }
        if DemoMode.isOn { return "In demo mode nothing is sent. For real, you'd be signed out now." }
        guard let client else { return "Not connected." }
        do {
            try await client.requestDeletion()
            unlink()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: Sentry

    @Published var sentry: SentryOverview?
    @Published var sentryDevices: [SentryDeviceDecision] = []
    @Published var sentryError: String?

    var canSeeSentry: Bool {
        if actingAsOwner { return true }
        return actingUser?.role == .admin
    }

    var gatewayAddress: String { config?.baseURL.absoluteString ?? "https://YOUR-GATEWAY" }

    func loadSentry() async {
        if DemoMode.isOn { if sentry == nil { sentry = DemoMode.sentry }; return }
        if let client, let overview = try? await client.sentry() { sentry = overview }
    }

    func loadSentryDevices() async {
        if DemoMode.isOn { if sentryDevices.isEmpty { sentryDevices = DemoMode.sentryDevices }; return }
        if let client, let list = try? await client.sentryDevices().devices { sentryDevices = list }
    }

    func decideSentryDevice(machineID: String, deviceID: String, kind: String, description: String?,
                            decision: String, note: String) async -> Bool {
        let note = note.trimmingCharacters(in: .whitespaces)
        guard case .success = await BiometricAuth.authenticate(
            reason: decision == "allow" ? "Approve this device" : "Deny this device") else { return false }
        alerts.removeAll { $0.sentry?.deviceId == deviceID && (machineID == "*" || $0.sentry?.machineId == machineID) }
        if DemoMode.isOn {
            let name = machineID == "*" ? "All machines" : sentry?.machines.first { $0.id == machineID }?.name
            sentryDevices.removeAll { $0.machineId == machineID && $0.deviceId == deviceID }
            sentryDevices.insert(SentryDeviceDecision(machineId: machineID, deviceId: deviceID, kind: kind, description: description,
                                                      decision: decision, note: note.isEmpty ? nil : note, decidedAt: Date(), machine: name), at: 0)
            if decision == "allow", let overview = sentry {
                sentry = SentryOverview(machines: overview.machines,
                                        unknown: overview.unknown.filter { $0.deviceId != deviceID }, events: overview.events)
            }
            return true
        }
        guard let client else { return false }
        do {
            try await client.decideSentry(machineID: machineID, deviceID: deviceID, kind: kind, decision: decision,
                                          description: description, note: note.isEmpty ? nil : note)
            await loadSentry(); await loadSentryDevices()
            await refresh()
            return true
        } catch {
            sentryError = error.localizedDescription
            return false
        }
    }

    func forgetSentryDevice(_ device: SentryDeviceDecision) async {
        if DemoMode.isOn { sentryDevices.removeAll { $0.id == device.id }; return }
        guard let client else { return }
        try? await client.forgetSentry(machineID: device.machineId, deviceID: device.deviceId)
        await loadSentryDevices()
    }

    func setSentry(_ machine: SentryMachine, learning: Bool? = nil, enforce: Bool? = nil) async {
        if !DemoMode.isOn, let client {
            if let learning { try? await client.setSentry(id: machine.id, setting: "learn", on: learning) }
            if let enforce { try? await client.setSentry(id: machine.id, setting: "enforce", on: enforce) }
            await loadSentry()
            return
        }
        guard let overview = sentry, let i = overview.machines.firstIndex(where: { $0.id == machine.id }) else { return }
        var machines = overview.machines
        if let learning { machines[i].learning = learning }
        if let enforce { machines[i].enforce = enforce }
        sentry = SentryOverview(machines: machines, unknown: overview.unknown, events: overview.events)
    }

    func removeSentryMachine(_ machine: SentryMachine) async -> Bool {
        guard case .success = await BiometricAuth.authenticate(reason: "Remove \(machine.name) from Sentry") else { return false }
        if !DemoMode.isOn, let client {
            guard (try? await client.removeSentry(id: machine.id)) != nil else { return false }
            await loadSentry()
            return true
        }
        if let overview = sentry {
            sentry = SentryOverview(machines: overview.machines.filter { $0.id != machine.id },
                                    unknown: overview.unknown, events: overview.events)
        }
        return true
    }

    func enrollSentryMachine(_ name: String) async throws -> SentryEnrollResponse {
        if DemoMode.isOn {
            let machine = SentryMachine(id: UUID().uuidString, name: name, platform: nil, createdAt: Date(), lastSeen: nil,
                                        learning: true, trustedCount: 0, enforce: false, online: false)
            if let overview = sentry {
                sentry = SentryOverview(machines: overview.machines + [machine], unknown: overview.unknown, events: overview.events)
            }
            return SentryEnrollResponse(machine: machine, key: "sentry_DEMO-not-a-real-key")
        }
        guard let client else { throw DAXAPIError.invalidResponse }
        let result = try await client.enrollSentry(name: name)
        await loadSentry()
        return result
    }

    // MARK: Signed-in devices

    @Published var devices: [SignedInDevice] = []

    func loadDevices() async {
        if DemoMode.isOn {
            let all = DemoMode.devices
            devices = canManagePeople ? all : all.filter { $0.userId == currentPersonID }
            return
        }
        if let client, let list = try? await client.devices().devices { devices = list }
    }

    func signOut(_ device: SignedInDevice) async -> String? {
        guard case .success = await BiometricAuth.authenticate(reason: "Sign out \(device.name)") else { return "Not confirmed." }
        if DemoMode.isOn {
            devices.removeAll { $0.id == device.id }
            return nil
        }
        guard let client else { return "Not connected." }
        do {
            try await client.signOutDevice(id: device.id)
            if device.thisDevice { unlink(); return nil }
            await loadDevices()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: Backups

    @Published var backupStatus: BackupStatus?

    func loadBackups() async {
        if DemoMode.isOn { return }
        if let client, let status = try? await client.backups() { backupStatus = status }
    }

    func backupNow() async -> String {
        if DemoMode.isOn { return "Demo: no backup was taken." }
        guard let client else { return "Not connected." }
        do {
            let item = try await client.backupNow()
            await loadBackups()
            return "Backed up (\(formatBytes(Double(item.size))))."
        } catch {
            return "Backup failed: \(error.localizedDescription)"
        }
    }

    /// A one-time invite for someone, as a link the Camera app or a tap opens:
    /// daxmobile://join?server=<gateway>&code=<code>
    func makeInvite(for user: DAXUser) async throws -> (code: String, link: URL, expires: Date) {
        let code: String
        let expires: Date
        if DemoMode.isOn {
            code = "DEMO7K2QXP"
            expires = Date().addingTimeInterval(48 * 3600)
        } else {
            guard let client else { throw DAXAPIError.invalidResponse }
            _ = try await client.saveUser(user)          // make sure the person exists on the gateway
            let invite = try await client.invite(userID: user.id)
            code = invite.code
            expires = invite.expiresAt
        }
        var parts = URLComponents()
        parts.scheme = "daxmobile"
        parts.host = "join"
        parts.queryItems = [URLQueryItem(name: "server", value: config?.baseURL.absoluteString ?? DemoMode.config.baseURL.absoluteString),
                            URLQueryItem(name: "code", value: code),
                            URLQueryItem(name: "via", value: ConnectionMethod.current.rawValue)]
        return (code, parts.url!, expires)
    }

    func signOutEverywhere(_ user: DAXUser) async {
        guard !DemoMode.isOn, let client else { return }
        try? await client.signOutEverywhere(userID: user.id)
        await refresh()
    }

    // MARK: Permissions in the app (the gateway enforces them too)

    /// The person whose permissions the app follows: in demo, whoever you're previewing.
    var actingUser: DAXUser? { DemoMode.isOn ? viewAs : me }

    func can(_ resource: String) -> Bool {
        guard let user = actingUser else { return true }      // owner with the master token
        if user.role == .owner || user.role == .admin { return true }
        return user.permissions[resource] ?? false
    }

    func canSee(_ entity: HomeEntity) -> Bool {
        guard let user = actingUser, user.role != .owner, user.role != .admin else { return true }
        // Doors, locks and the garage have their own switch, so a guest can get just the front door.
        if entity.domain == "lock" || entity.domain == "cover" { return can("entity.\(entity.entityId)") }
        guard can("app.house") else { return false }
        guard let area = entity.area else { return false }
        let areaID = home?.areas.first { $0.name == area }?.id ?? area
        return can("area.\(areaID)")
    }

    func canSee(_ camera: FrigateCamera) -> Bool { can("app.cameras") && can("camera.\(camera.name)") }

    /// Home Assistant data as the acting person may see it.
    var visibleHome: HomeResponse? {
        guard let home else { return nil }
        guard actingUser != nil else { return home }
        let entities = home.entities.filter(canSee)
        let used = Set(entities.compactMap(\.area))
        return HomeResponse(areas: home.areas.filter { used.contains($0.name) }, entities: entities)
    }

    var visibleCameras: [FrigateCamera] { cameras.filter(canSee) }

    /// House devices, or at least one door/lock someone was given on its own.
    var canUseHouse: Bool {
        if can("app.house") { return true }
        guard let user = actingUser else { return true }
        return user.permissions.contains { $0.key.hasPrefix("entity.") && $0.value }
    }

    /// Join a gateway with an invite code (family and friends).
    func join(address: String, code: String) async throws {
        guard let url = DAXServerConfig.normalizedURL(from: address) else { throw DAXAPIError.invalidAddress }
        let deviceName = await MainActor.run { UIDevice.current.name }
        let result = try await DAXAPIClient.redeem(baseURL: url, code: code, deviceName: deviceName)
        let config = DAXServerConfig(baseURL: url, token: result.token)
        config.save()
        apply(config)
        me = result.user
        isOwner = false
        await refresh()
    }

    // MARK: Routines

    func setRoutine(_ routine: Routine, enabled: Bool) {
        guard let i = routines.firstIndex(where: { $0.id == routine.id }) else { return }
        routines[i].enabled = enabled
        if routine.id == "places" { places.setEnabled(enabled) }
        LocalStore.save(routines, "routines")
    }

    func setPlaceReminders(_ on: Bool) {
        if let routine = routines.first(where: { $0.id == "places" }) {
            setRoutine(routine, enabled: on)
        } else {
            places.setEnabled(on)
        }
    }

    // MARK: Links

    func saveLinks() { LocalStore.save(links, "links") }

    func upsert(_ link: QuickLink) {
        if let index = links.firstIndex(where: { $0.id == link.id }) { links[index] = link } else { links.append(link) }
        saveLinks()
    }

    /// Links can live in a private file on the gateway instead of being typed on the phone.
    func loadLinksFromGateway() async {
        guard let client, let remote = try? await client.links().links, !remote.isEmpty else { return }
        let known = Set(links.map(\.url))
        links += remote.filter { !known.contains($0.url) }
        saveLinks()
    }

    // MARK: Inbox

    func setRead(_ item: InboxItem, _ read: Bool) async {
        guard let index = inbox.firstIndex(where: { $0.id == item.id }) else { return }
        inbox[index].read = read
        if DemoMode.isOn { LocalStore.save(inbox, "inbox"); return }
        try? await client?.setInboxRead(id: item.id, read: read)
    }

    func markAllRead() async {
        for item in inbox where !item.read { await setRead(item, true) }
    }

    func deleteInbox(_ item: InboxItem) async {
        inbox.removeAll { $0.id == item.id }
        if DemoMode.isOn { LocalStore.save(inbox, "inbox"); return }
        try? await client?.deleteInbox(id: item.id)
    }

    /// "Discuss with DAX": open a fresh conversation about an inbox item.
    func discuss(_ item: InboxItem) {
        startNewConversation()
        selectedTab = 2
        let prompt = "About \"\(item.title)\" from my inbox: what should I know or do next?"
        Task { await send(prompt) }
    }

    // MARK: Conversations

    /// Ask DAX opens blank unless you were talking to DAX in the last 5 minutes.
    func beginAskDAXSession() {
        if !chat.isEmpty, Date().timeIntervalSince(lastChatActivity) > 300, !DemoMode.isScreenshotRun {
            startNewConversation()
        }
    }

    func startNewConversation() {
        saveConversation()
        chat = []
        chatError = nil
        currentConversationID = nil
    }

    func open(_ conversation: Conversation) {
        saveConversation()
        chat = conversation.messages
        currentConversationID = conversation.id
        chatError = nil
        lastChatActivity = Date()
    }

    func delete(_ conversation: Conversation) {
        conversations.removeAll { $0.id == conversation.id }
        if currentConversationID == conversation.id {
            chat = []
            currentConversationID = nil
        }
        LocalStore.save(conversations, "conversations")
    }

    func deleteAllConversations() {
        conversations = []
        chat = []
        currentConversationID = nil
        LocalStore.save(conversations, "conversations")
    }

    private func saveConversation() {
        guard !chat.isEmpty else { return }
        if let id = currentConversationID, let index = conversations.firstIndex(where: { $0.id == id }) {
            conversations[index].messages = chat
            conversations[index].updatedAt = Date()
            let updated = conversations.remove(at: index)
            conversations.insert(updated, at: 0)
        } else {
            let conversation = Conversation(messages: chat)
            currentConversationID = conversation.id
            conversations.insert(conversation, at: 0)
        }
        LocalStore.save(conversations, "conversations")
    }
}
