import Foundation
import Combine
import WatchConnectivity

/// The iPhone side of the Apple Watch app. The Watch can't join Tailscale, so it sends
/// requests here and the iPhone talks to DAX. Actions that need Face ID on the phone
/// (unlocking a door, opening the garage) are refused from the Watch.
@MainActor
final class WatchBridge: NSObject {
    private weak var app: DAXAppState?
    private var session: WCSession? { WCSession.isSupported() ? WCSession.default : nil }
    private var pending: [String: PendingAction] = [:]
    private var lastSent: WatchSnapshot?
    private var changes: AnyCancellable?

    func start(_ app: DAXAppState) {
        guard self.app == nil, let session else { return }
        self.app = app
        session.delegate = self
        session.activate()
        // Keep the Watch up to date whenever anything in the app changes (at most once a second).
        changes = app.objectWillChange
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.push() }
    }

    func push() {
        guard let session, session.activationState == .activated, session.isPaired, session.isWatchAppInstalled,
              let snapshot = makeSnapshot() else { return }
        var comparable = snapshot
        comparable.generatedAt = lastSent?.generatedAt ?? snapshot.generatedAt
        guard comparable != lastSent else { return }
        try? session.updateApplicationContext(WatchCoding.encode(snapshot))
        lastSent = snapshot
    }

    private func makeSnapshot() -> WatchSnapshot? {
        guard let app else { return nil }
        let devices = (app.home?.entities ?? [])
            .filter { ["light", "switch", "fan", "lock", "cover", "scene"].contains($0.domain) }
            .sorted { rank($0.domain) < rank($1.domain) }
            .prefix(12)
            .map { WatchDevice(entityId: $0.entityId, name: $0.name, domain: $0.domain, isOn: $0.isOn, state: $0.state) }
        return WatchSnapshot(
            demo: DemoMode.isOn,
            paired: app.isPaired,
            servicesUp: app.monitors.filter { $0.status == "up" }.count,
            servicesTotal: app.monitors.count,
            nodesOnline: app.nodes.filter(\.isOnline).count,
            nodesTotal: app.nodes.count,
            insideTemperature: app.home?.entities.first { $0.domain == "climate" }?.currentTemperature,
            upsBattery: app.ops?.ups?.first?.battery,
            unread: app.unreadCount,
            alerts: app.activeAlerts.prefix(10).map {
                WatchAlert(id: $0.id, title: $0.title, severity: $0.severity, date: $0.createdAt)
            },
            lists: app.lists.sorted { $0.updatedAt > $1.updatedAt }.prefix(10).map { list in
                WatchList(id: list.id, title: list.title, icon: list.icon,
                          items: list.items.filter { !$0.suggested }.map { WatchListItem(id: $0.id, text: $0.text, done: $0.done) })
            },
            devices: Array(devices))
    }

    private func rank(_ domain: String) -> Int {
        ["light": 0, "switch": 1, "fan": 1, "lock": 2, "cover": 3, "scene": 4][domain] ?? 5
    }

    // MARK: Requests from the Watch

    private func handle(_ request: WatchRequest) async -> [String: Any] {
        guard let app else { return [:] }
        switch request {
        case .snapshot:
            break
        case .ask(let text):
            let answer = await app.send(text, viaVoice: true) ?? app.chatError ?? "I couldn't reach DAX."
            let proposed = app.chat.last?.pendingActions ?? []
            for action in proposed { pending[action.id] = action }
            let reply = WatchReply(text: answer, pending: proposed.map {
                WatchPending(id: $0.id, description: $0.description, requiresBiometrics: $0.requiresBiometrics)
            })
            return WatchCoding.encode(reply)
        case .toggleListItem(let listID, let itemID):
            if let list = app.lists.first(where: { $0.id == listID }),
               let item = list.items.first(where: { $0.id == itemID }) {
                app.toggle(item, in: list)
            }
        case .toggleDevice(let entityId):
            guard let entity = app.home?.entities.first(where: { $0.entityId == entityId }) else { break }
            switch entity.domain {
            case "lock":
                if entity.state != "locked" { await app.perform(entity, action: "lock") }   // unlocking needs the iPhone
            case "cover":
                if entity.isOn { await app.perform(entity, action: "close") }              // opening needs the iPhone
            case "scene":
                await app.perform(entity, action: "activate")
            default:
                await app.perform(entity, action: "toggle")
            }
        case .confirm(let id):
            if let action = pending.removeValue(forKey: id), !action.requiresBiometrics {
                await app.confirm(action)
            }
        case .cancel(let id):
            if let action = pending.removeValue(forKey: id) { await app.cancel(action) }
        case .acknowledge(let id):
            if let alert = app.alerts.first(where: { $0.id == id }) { await app.acknowledge(alert) }
        }
        return WatchCoding.encode(makeSnapshot() ?? WatchSnapshot())
    }
}

extension WatchBridge: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Task { @MainActor in self.push() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()   // e.g. after switching to a different Watch
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        guard let request = WatchCoding.decode(WatchRequest.self, from: message) else { replyHandler([:]); return }
        Task { @MainActor in
            replyHandler(await self.handle(request))
        }
    }
}
