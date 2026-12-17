import Accelerate
import AVFoundation
import Speech

private nonisolated var voiceClock: TimeInterval { ProcessInfo.processInfo.systemUptime }

/// Recognition callbacks may arrive after cancellation or after a new command starts.
/// Advance the epoch *before* cancelling so an old final result cannot run twice.
struct VoiceTurn {
    enum Decision { case wait, submit, renew, lostInput }
    private(set) var epoch: UInt64 = 0
    private(set) var draft = ""
    private(set) var started: TimeInterval = 0
    private var lastRevision: TimeInterval = 0

    mutating func update(_ text: String, at time: TimeInterval) -> Bool {
        let fresh = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard fresh != draft else { return false }
        draft = fresh
        lastRevision = time
        return true
    }

    mutating func advance(at time: TimeInterval) {
        epoch &+= 1
        draft = ""
        started = time
        lastRevision = time
    }

    func decision(at time: TimeInterval, lastBuffer: TimeInterval, lastSound: TimeInterval) -> Decision {
        if time - max(started, lastBuffer) > 3 { return .lostInput }
        // Refresh an idle request before Apple's one-minute recognition limit.
        if draft.isEmpty { return time - started > 52 ? .renew : .wait }
        let stable = time - lastRevision
        // Loud background noise can keep the meter active after the user stops.
        if stable >= 0.8 && (time - lastSound >= 0.55 || stable >= 2) { return .submit }
        return .wait
    }
}

/// Keep the audio tap running between commands. The tap runs on an audio thread.
private final class VoiceInput: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var lastBuffer: TimeInterval = 0
    private var lastSound: TimeInterval = 0

    var timing: (buffer: TimeInterval, sound: TimeInterval) {
        lock.withLock { (lastBuffer, lastSound) }
    }

    func connect(_ next: SFSpeechAudioBufferRecognitionRequest?) {
        let previous = lock.withLock {
            let old = request
            request = next
            if next == nil { lastSound = 0; lastBuffer = 0 }
            return old
        }
        previous?.endAudio()
    }

    func install(on node: AVAudioInputNode) {
        node.installTap(onBus: 0, bufferSize: 2048, format: nil) { [weak self] buffer, _ in
            guard let self, buffer.frameLength > 0 else { return }
            var rms: Float = 0
            if let channel = buffer.floatChannelData?[0] {
                vDSP_rmsqv(channel, vDSP_Stride(buffer.stride), &rms, vDSP_Length(buffer.frameLength))
            }
            let now = voiceClock
            self.lock.withLock {
                self.lastBuffer = now
                if rms > 0.012 { self.lastSound = now }
                self.request?.append(buffer)
            }
        }
    }
}

@MainActor protocol VoiceSource: AnyObject {
    var onPartial: (String) -> Void { get set }
    var onPhrase: (String) -> Void { get set }
    var onError: (String) -> Void { get set }
    func start() async
    func stop()
}

@MainActor
final class Voice: VoiceSource {
    var onPartial: (String) -> Void = { _ in }
    var onPhrase: (String) -> Void = { _ in }
    var onError: (String) -> Void = { _ in }

    private let input = VoiceInput()
    private var turn = VoiceTurn()
    private var recognizer: SFSpeechRecognizer?
    private var recognition: SFSpeechRecognitionTask?
    private var engine: AVAudioEngine?
    private var monitor: Task<Void, Never>?
    private var retry: Task<Void, Never>?

    func start() async {
        guard !Task.isCancelled else { return }
        stop()
        let epoch = turn.epoch
        var speech = SFSpeechRecognizer.authorizationStatus()
        if speech == .notDetermined {
            speech = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { @Sendable status in
                    continuation.resume(returning: status)
                }
            }
        }
        guard epoch == turn.epoch, !Task.isCancelled else { return }
        guard speech == .authorized else {
            return fail("Allow Glide in System Settings → Privacy & Security → Speech Recognition.")
        }

        let audio = AVCaptureDevice.authorizationStatus(for:.audio)
        let microphone = audio == .notDetermined ? await AVCaptureDevice.requestAccess(for:.audio) : audio == .authorized
        guard epoch == turn.epoch, !Task.isCancelled else { return }
        guard microphone else {
            return fail("Allow Glide in System Settings → Privacy & Security → Microphone.")
        }
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else {
            return fail("Speech recognition is unavailable. Check your Mac’s Dictation settings or type instead.")
        }
        let engine = AVAudioEngine()
        let node = engine.inputNode
        for format in [node.inputFormat(forBus: 0), node.outputFormat(forBus: 0)] {
            guard format.sampleRate > 0, format.channelCount > 0 else {
                return fail("Choose an available microphone in System Settings → Sound → Input.")
            }
        }
        self.recognizer = recognizer
        self.engine = engine
        input.install(on: node)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            return fail("Couldn’t start the microphone. \(error.localizedDescription)")
        }
        beginTurn()
        monitor = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                self?.poll()
            }
        }
    }

    func stop() {
        turn.advance(at: voiceClock)
        monitor?.cancel()
        monitor = nil
        retry?.cancel()
        retry = nil
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
        input.connect(nil)
        recognition?.cancel()
        recognition = nil
        recognizer = nil
    }

    private func fail(_ message: String) {
        stop()
        onError(message)
    }

    private func beginTurn(retrying: Bool = false) {
        guard let recognizer else { return }
        turn.advance(at: voiceClock)
        let epoch = turn.epoch
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.taskHint = .dictation
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        input.connect(request)
        recognition?.cancel()
        recognition = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal == true
            DispatchQueue.main.async {
                guard let self, self.turn.epoch == epoch else { return }
                if let error {
                    self.handleError(error as NSError, retrying: retrying)
                } else if let text {
                    let changed = self.turn.update(text, at: voiceClock)
                    if final { self.submit() }
                    else if changed { self.onPartial(self.turn.draft) }
                }
            }
        }
    }

    private func poll() {
        guard let engine else { return }
        guard engine.isRunning else { return fail("Microphone disconnected. Select an input and try again.") }
        guard recognizer?.isAvailable == true else { return fail("Speech recognition became unavailable.") }
        let timing = input.timing
        switch turn.decision(at: voiceClock, lastBuffer: timing.buffer, lastSound: timing.sound) {
        case .wait: break
        case .submit: submit()
        case .renew: beginTurn()
        case .lostInput: fail("The microphone stopped providing audio. Check Sound → Input.")
        }
    }

    private func submit() {
        let phrase = turn.draft
        beginTurn()
        if phrase.isEmpty { onPartial("") }
        else { onPhrase(phrase) }
    }

    private func handleError(_ error: NSError, retrying: Bool) {
        switch (error.domain, error.code) {
        case ("kAFAssistantErrorDomain", 1110) where turn.draft.isEmpty && voiceClock - turn.started >= 1:
            beginTurn()  // Normal timeout when the microphone is quiet.
        case ("kAFAssistantErrorDomain", 1100) where !retrying && turn.draft.isEmpty:
            // An earlier recognizer may still be shutting down.
            turn.advance(at: voiceClock)
            let epoch = turn.epoch
            retry = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard let self, self.turn.epoch == epoch else { return }
                self.beginTurn(retrying: true)
            }
        case ("kLSRErrorDomain", 102), ("kLSRErrorDomain", 201):
            fail("Enable Dictation and download your language in System Settings → Keyboard.")
        default:
            fail("Speech recognition stopped. \(error.localizedDescription)")
        }
    }
}
