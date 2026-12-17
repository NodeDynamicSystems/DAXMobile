import Foundation
import WatchConnectivity
import AVFoundation

/// The Watch side: receives snapshots from the iPhone and sends it requests.
@MainActor
final class WatchStore: NSObject, ObservableObject {
    @Published var snapshot: WatchSnapshot
    @Published var phoneReachable = false
    @Published var lastReply: WatchReply?
    @Published var asking = false
    @Published var pendingStatus: [String: String] = [:]
    @Published var error: String?

    private let synthesizer = AVSpeechSynthesizer()
    private let screenshotRun = ProcessInfo.processInfo.arguments.contains("-DAXDemo")

    override init() {
        let cached = UserDefaults.standard.data(forKey: "snapshot").flatMap {
            WatchCoding.decode(WatchSnapshot.self, from: [WatchCoding.key: $0])
        }
        snapshot = cached ?? .sample
        super.init()
        if screenshotRun {
            snapshot = .sample
            lastReply = WatchReply(text: "Two changes are waiting for you to confirm.",
                                   pending: [WatchPending(id: "p1", description: "Turn off Kitchen Lights", requiresBiometrics: false),
                                             WatchPending(id: "p2", description: "Close Garage Door", requiresBiometrics: false)])
        }
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
    }

    var usingSample: Bool { snapshot.demo }

    // MARK: Requests

    private func request(_ request: WatchRequest) async -> [String: Any]? {
        // Right after the app opens the connection is still starting; give it a moment.
        for _ in 0..<15 where WCSession.default.activationState != .activated || !WCSession.default.isReachable {
            try? await Task.sleep(for: .milliseconds(200))
        }
        guard WCSession.default.activationState == .activated, WCSession.default.isReachable else {
            let age = snapshot.generatedAt.formatted(date: .omitted, time: .shortened)
            error = "Your iPhone isn't connected right now, so this is its last update (\(age)). It refreshes by itself when it reconnects."
            return nil
        }
        error = nil
        let message = WatchCoding.encode(request)
        return await withCheckedContinuation { cont in
            WCSession.default.sendMessage(message, replyHandler: { reply in
                cont.resume(returning: reply)
            }, errorHandler: { [weak self] err in
                Task { @MainActor in self?.error = err.localizedDescription }
                cont.resume(returning: nil)
            })
        }
    }

    private func apply(_ reply: [String: Any]?) {
        if let reply, let snap = WatchCoding.decode(WatchSnapshot.self, from: reply) { store(snap) }
    }

    private func store(_ snap: WatchSnapshot) {
        snapshot = snap
        if let data = WatchCoding.encode(snap)[WatchCoding.key] as? Data {
            UserDefaults.standard.set(data, forKey: "snapshot")
        }
    }

    func refresh() async { apply(await request(.snapshot)) }

    func ask(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        asking = true
        defer { asking = false }
        guard let reply = await request(.ask(trimmed)), let answer = WatchCoding.decode(WatchReply.self, from: reply) else { return }
        lastReply = answer
        speak(answer.text)
    }

    func toggle(_ item: WatchListItem, in list: WatchList) async {
        // Show the tick straight away; the iPhone confirms with a fresh snapshot.
        if let l = snapshot.lists.firstIndex(where: { $0.id == list.id }),
           let i = snapshot.lists[l].items.firstIndex(where: { $0.id == item.id }) {
            snapshot.lists[l].items[i].done.toggle()
        }
        apply(await request(.toggleListItem(listID: list.id, itemID: item.id)))
    }

    func toggle(_ device: WatchDevice) async {
        apply(await request(.toggleDevice(entityId: device.entityId)))
    }

    func confirm(_ pending: WatchPending) async {
        pendingStatus[pending.id] = "Working…"
        let reply = await request(.confirm(pendingID: pending.id))
        pendingStatus[pending.id] = reply == nil ? "Failed" : "Done"
        apply(reply)
    }

    func cancel(_ pending: WatchPending) async {
        pendingStatus[pending.id] = "Cancelled"
        apply(await request(.cancel(pendingID: pending.id)))
    }

    func acknowledge(_ alert: WatchAlert) async {
        apply(await request(.acknowledge(alertID: alert.id)))
    }

    // MARK: Speech

    private func speak(_ text: String) {
        let plain = text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "\n- ", with: "\n")
        let utterance = AVSpeechUtterance(string: plain)
        utterance.voice = AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
        synthesizer.speak(utterance)
    }

    func stopSpeaking() { synthesizer.stopSpeaking(at: .immediate) }
}

extension WatchStore: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let context = session.receivedApplicationContext
        let reachable = session.isReachable
        Task { @MainActor in
            self.phoneReachable = reachable
            if !self.screenshotRun, let snap = WatchCoding.decode(WatchSnapshot.self, from: context) { self.store(snap) }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        Task { @MainActor in
            if !self.screenshotRun, let snap = WatchCoding.decode(WatchSnapshot.self, from: applicationContext) { self.store(snap) }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in
            self.phoneReachable = reachable
            if reachable { self.error = nil; await self.refresh() }
        }
    }
}
