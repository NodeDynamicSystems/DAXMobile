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

    // Ask DAX
    @Published var chat: [ChatMessage] = []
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
        isUnlocked = DemoMode.screen != "lock"
        gatewayHealth = DemoMode.health
        summary = DemoMode.summary
        nodes = DemoMode.nodes
        guests = DemoMode.guests
        monitors = DemoMode.monitors
        alerts = DemoMode.alerts
        chat = DemoMode.chat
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

    func unlink() {
        DAXServerConfig.clear()
        config = nil
        client = nil
        summary = nil; nodes = []; guests = []; monitors = []; alerts = []; chat = []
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
            chat.append(ChatMessage(role: "assistant", content: response.reply, toolsUsed: response.toolsUsed))
        } catch {
            chatError = error.localizedDescription
        }
    }

    func clearChat() {
        chat = []
        chatError = nil
    }
}
