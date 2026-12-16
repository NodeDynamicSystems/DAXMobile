import Foundation
import AVFoundation
import Speech

/// Hands-free voice conversation: listen → transcribe → send to DAX → speak the reply → listen again.
/// Speech recognition runs on the iPhone when the device supports it; nothing goes to Apple's servers
/// in that case. Every turn is added to the Ask DAX conversation, so History keeps the transcript.
@MainActor
final class VoiceController: NSObject, ObservableObject {
    enum Phase: Equatable { case idle, listening, thinking, speaking }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var transcript = ""
    @Published private(set) var level: Double = 0
    @Published var errorMessage: String?
    @Published var muted = false

    /// Called with what you said; returns DAX's reply (or nil on failure).
    var respond: ((String) async -> String?)?

    private let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let audioEngine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let synthesizer = AVSpeechSynthesizer()
    private var silenceTimer: Task<Void, Never>?
    private var active = false

    /// How long a pause ends your turn.
    private let silenceSeconds: Double = 1.4

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    // MARK: Session

    func start() async {
        errorMessage = nil
        guard await ensurePermissions() else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .voiceChat,
                                    options: [.defaultToSpeaker, .allowBluetoothHFP, .duckOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            errorMessage = "Couldn't start audio: \(error.localizedDescription)"
            return
        }
        active = true
        startListening()
    }

    func stop() {
        active = false
        silenceTimer?.cancel()
        stopListening()
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        phase = .idle
        level = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Tap while DAX is talking to cut in; tap while listening to send now.
    func tapRing() {
        switch phase {
        case .speaking:
            synthesizer.stopSpeaking(at: .immediate)
        case .listening:
            if !transcript.isEmpty { Task { await finishUtterance() } }
        default:
            break
        }
    }

    // MARK: Listening

    private func startListening() {
        guard active, !muted else { phase = .idle; return }
        guard let recognizer, recognizer.isAvailable else {
            errorMessage = "Speech recognition isn't available right now."
            return
        }
        stopListening()
        transcript = ""

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        request.addsPunctuation = true
        self.request = request

        let input = audioEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            request.append(buffer)
            let level = Self.rms(buffer)
            Task { @MainActor in self?.level = level }
        }

        do {
            audioEngine.prepare()
            try audioEngine.start()
        } catch {
            errorMessage = "Couldn't use the microphone: \(error.localizedDescription)"
            return
        }

        phase = .listening
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            Task { @MainActor in
                guard let self, self.phase == .listening else { return }
                if let text, !text.isEmpty {
                    self.transcript = text
                    self.armSilenceTimer()
                }
                if isFinal || error != nil, !self.transcript.isEmpty {
                    await self.finishUtterance()
                }
            }
        }
    }

    private func stopListening() {
        if audioEngine.isRunning { audioEngine.stop() }
        audioEngine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
    }

    private func armSilenceTimer() {
        silenceTimer?.cancel()
        silenceTimer = Task { [weak self, silenceSeconds] in
            try? await Task.sleep(nanoseconds: UInt64(silenceSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.finishUtterance()
        }
    }

    private func finishUtterance() async {
        guard phase == .listening else { return }
        silenceTimer?.cancel()
        let said = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        stopListening()
        level = 0
        guard !said.isEmpty else { startListening(); return }

        phase = .thinking
        let reply = await respond?(said)
        guard active else { return }
        if let reply, !reply.isEmpty {
            speak(reply)
        } else {
            startListening()
        }
    }

    // MARK: Speaking

    private func speak(_ text: String) {
        phase = .speaking
        let utterance = AVSpeechUtterance(string: Self.spokenText(text))
        utterance.voice = Self.bestVoice()
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.05
        synthesizer.speak(utterance)
    }

    /// The nicest installed voice for the phone's language (Premium > Enhanced > default).
    /// Better voices can be downloaded in Settings › Accessibility › Spoken Content › Voices.
    private static func bestVoice() -> AVSpeechSynthesisVoice? {
        let language = AVSpeechSynthesisVoice.currentLanguageCode()
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == language }
        return voices.first { $0.quality == .premium }
            ?? voices.first { $0.quality == .enhanced }
            ?? AVSpeechSynthesisVoice(language: language)
    }

    /// Markdown reads badly aloud.
    private static func spokenText(_ text: String) -> String {
        text.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "\n- ", with: "\n")
            .replacingOccurrences(of: "#", with: "")
    }

    private nonisolated static func rms(_ buffer: AVAudioPCMBuffer) -> Double {
        guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<Int(buffer.frameLength) { sum += data[i] * data[i] }
        let rms = sqrt(sum / Float(buffer.frameLength))
        return Double(min(1, rms * 12))
    }

    // MARK: Permissions

    private func ensurePermissions() async -> Bool {
        let speech: SFSpeechRecognizerAuthorizationStatus
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            speech = await withCheckedContinuation { cont in
                SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0) }
            }
        } else {
            speech = SFSpeechRecognizer.authorizationStatus()
        }
        guard speech == .authorized else {
            errorMessage = "Allow Speech Recognition for DAXMobile in Settings to talk to DAX."
            return false
        }
        var mic = AVAudioApplication.shared.recordPermission
        if mic == .undetermined {
            _ = await AVAudioApplication.requestRecordPermission()
            mic = AVAudioApplication.shared.recordPermission
        }
        guard mic == .granted else {
            errorMessage = "Allow the Microphone for DAXMobile in Settings to talk to DAX."
            return false
        }
        return true
    }
}

extension VoiceController: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard self.active else { return }
            self.startListening()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard self.active else { return }
            self.startListening()
        }
    }
}
