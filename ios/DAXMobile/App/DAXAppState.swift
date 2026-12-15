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

    // Ask DAX
    @Published var chat: [ChatMessage] = []
    @Published var actionStatus: [String: ActionStatus] = [:]

    enum ActionStatus: Equatable { case working, done, cancelled, failed(String) }
    @Published var isSending = false
    @Published var chatError: String?

    let permissions = PermissionsManager()
    private let contextProvider = ContextProvider()
    private var client: DAXAPIClient?

    init() {
        if DemoMode.isOn {
            loadDemo()
        } else if let saved = DAXServerConfig.load() {
            apply(saved)
        }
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
        chat = DemoMode.chat
        home = DemoMode.home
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
        gatewayHealth = nil; lastRefresh = nil; connectionError = nil
    }

    private func apply(_ config: DAXServerConfig) {
        self.config = config
        self.client = DAXAPIClient(config: config)
    }

    // MARK: Lock

    func lock() { isUnlocked = false }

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

    func send(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if DemoMode.isOn, !trimmed.isEmpty {
            chat.append(ChatMessage(role: "user", content: trimmed))
            chat.append(DemoMode.reply(to: trimmed))
            return
        }
        guard let client, !trimmed.isEmpty, !isSending else { return }
        chatError = nil
        chat.append(ChatMessage(role: "user", content: trimmed))
        isSending = true
        defer { isSending = false }
        do {
            let context = await contextProvider.snapshot()
            // Keep the request small: the last 20 turns are plenty of history.
            let history = Array(chat.suffix(20))
            let response = try await client.chat(messages: history, context: context)
            chat.append(ChatMessage(role: "assistant", content: response.reply, toolsUsed: response.toolsUsed,
                                    pendingActions: response.pendingActions ?? []))
        } catch {
            chatError = error.localizedDescription
        }
    }

    func clearChat() {
        chat = []
        chatError = nil
    }
}
