import Foundation
import SwiftUI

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

    // People & Access, Routines
    @Published var people: [DAXUser] = LocalStore.load([DAXUser].self, "people") ?? [DAXUser(firstName: "You", lastName: "", role: .owner)]
    @Published var routines: [Routine] = LocalStore.load([Routine].self, "routines") ?? DemoMode.defaultRoutines

    // Systems
    @Published var links: [QuickLink] = LocalStore.load([QuickLink].self, "links") ?? []
    @Published var ops: OpsResponse?

    // Navigation
    @Published var selectedTab = 0

    var unreadCount: Int { inbox.filter { !$0.read }.count + activeAlerts.count }

    let permissions = PermissionsManager()
    let watch = WatchBridge()
    private let contextProvider = ContextProvider()
    private var client: DAXAPIClient?

    init() {
        places.activeLists = { [weak self] in self?.lists ?? [] }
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
        conversations = LocalStore.load([Conversation].self, "conversations") ?? DemoMode.conversations
        chat = []
        if DemoMode.isScreenshotRun, let first = conversations.first {
            chat = first.messages
            currentConversationID = first.id
        }
        home = DemoMode.home
        inbox = LocalStore.load([InboxItem].self, "inbox") ?? DemoMode.inbox
        links = LocalStore.load([QuickLink].self, "links") ?? DemoMode.links
        cameras = DemoMode.cameras
        cameraEvents = DemoMode.cameraEvents
        lists = LocalStore.load([DAXList].self, "lists") ?? DemoMode.lists
        people = LocalStore.load([DAXUser].self, "people") ?? DemoMode.people
        routines = LocalStore.load([Routine].self, "routines") ?? DemoMode.routines
        ops = DemoMode.ops
        if DemoMode.isScreenshotRun { selectedTab = DemoMode.tab }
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
        config = nil
        client = nil
        summary = nil; nodes = []; guests = []; monitors = []; alerts = []; chat = []; home = nil
        conversations = LocalStore.load([Conversation].self, "conversations") ?? []
        currentConversationID = nil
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

        async let healthTask = client.health()
        async let summaryTask = client.summary()
        async let nodesTask = client.nodes()
        async let monitorsTask = client.monitors()
        async let alertsTask = client.alerts()
        async let homeTask = client.home()
        await pushDirtyLists(client)
        async let listsTask = client.lists()
        async let inboxTask = client.inbox()
        async let opsTask = client.ops()
        async let camerasTask = client.cameras()
        async let eventsTask = client.cameraEvents()

        var errors: [String] = []
        do { gatewayHealth = try await healthTask } catch { errors.append(error.localizedDescription) }
        do { summary = try await summaryTask } catch { errors.append(error.localizedDescription) }
        do {
            let n = try await nodesTask
            nodes = n.nodes.sorted { $0.name < $1.name }
            guests = n.guests.sorted { ($0.node, $0.vmid) < ($1.node, $1.vmid) }
        } catch { errors.append(error.localizedDescription) }
        do { monitors = try await monitorsTask.monitors.sorted(by: monitorOrder) } catch { errors.append(error.localizedDescription) }
        do { alerts = try await alertsTask.alerts.sorted { $0.createdAt > $1.createdAt } } catch { errors.append(error.localizedDescription) }

        do {
            home = try await homeTask
            homeError = nil
        } catch DAXAPIError.badStatus(404, _) {
            home = nil          // Home Assistant isn't configured on the gateway
            homeError = nil
        } catch {
            homeError = error.localizedDescription
        }

        if let items = try? await inboxTask.items { inbox = items }
        if let remote = try? await listsTask.lists {
            // Server wins, except for lists changed here that haven't reached it yet.
            let local = Dictionary(uniqueKeysWithValues: lists.map { ($0.id, $0) })
            lists = remote.filter { !deletedLists.contains($0.id) }.map { dirtyLists.contains($0.id) ? (local[$0.id] ?? $0) : $0 }
                + lists.filter { list in dirtyLists.contains(list.id) && !remote.contains { $0.id == list.id } }
            saveListsLocally()
        }
        if let feeds = try? await opsTask { ops = feeds }
        if let list = try? await camerasTask.cameras { cameras = list }
        if let list = try? await eventsTask.events { cameraEvents = list }
        if links.isEmpty { await loadLinksFromGateway() }

        connectionError = errors.first
        if errors.count < 5 { lastRefresh = Date() }
    }

    private func monitorOrder(_ a: Monitor, _ b: Monitor) -> Bool {
        // Problems first, then alphabetical.
        let rank: (String) -> Int = { $0 == "down" ? 0 : $0 == "pending" ? 1 : $0 == "maintenance" ? 2 : 3 }
        return (rank(a.status), a.name.lowercased()) < (rank(b.status), b.name.lowercased())
    }

    func acknowledge(_ alert: DAXAlert) async {
        if DemoMode.isOn {
            alerts = alerts.map {
                $0.id == alert.id
                    ? DAXAlert(id: $0.id, severity: $0.severity, title: $0.title, message: $0.message,
                               source: $0.source, createdAt: $0.createdAt, acknowledged: true)
                    : $0
            }
            return
        }
        guard let client else { return }
        do {
            try await client.acknowledge(alertID: alert.id)
            alerts = try await client.alerts().alerts.sorted { $0.createdAt > $1.createdAt }
        } catch {
            connectionError = error.localizedDescription
        }
    }

    // MARK: Home Assistant

    static let sensitiveActions: Set<String> = ["lock.unlock", "cover.open"]

    /// A direct tap on a device tile. Unlocking and opening ask for Face ID first.
    func perform(_ entity: HomeEntity, action: String, value: Double? = nil) async {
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
            var reply = DemoMode.reply(to: trimmed)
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

    func createList(_ title: String, place: PlaceKind?) {
        let list = DAXList(title: title, place: place)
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
        LocalStore.save(people, "people")
    }

    func removePerson(_ user: DAXUser) {
        guard user.role != .owner else { return }
        people.removeAll { $0.id == user.id }
        LocalStore.save(people, "people")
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
