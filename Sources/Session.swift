import AppKit
import SwiftUI

struct Entry: Identifiable {
    let id = UUID()
    let role: String
    let message: String
}

@MainActor final class Session: ObservableObject {
    @Published var settings: Preferences
    var mode: ControlMode { settings.mode }
    @Published var draft = ""
    @Published var speech = ""
    @Published var listening = false
    @Published var status = ""
    @Published var answer = ""
    @Published var problem = ""
    @Published var working = false
    @Published var paused = false
    @Published var proposal: Action?
    @Published var entries: [Entry] = []
    @Published var showHistory = false
    @Published var hasMarks = false
    @Published var focus = 0
    @Published var shortcutWarning = ""
    @Published var needsSetup = false
    @Published var target = ""
    @Published var hint = true

    var openSettings: () -> Void = {}
    var openAccess: () -> Void = {}
    var hide: () -> Void = {}
    var releaseFocus: () -> Void = {}
    var draw: (Action,Observation,Bool) -> Void = { _,_,_ in }
    var clear: () -> Void = {}
    var movePanel: (Action,Observation) -> Void = { _,_ in }
    var settingsChanged: () -> Void = {}
    private var run: Task<Void,Never>?
    private var mic: Task<Void,Never>?
    private var speechCapture: Task<Void,Never>?
    private var speechFrame: (screen: Observation, pid: pid_t, when: TimeInterval)?
    private var generation = 0
    private var consent: CheckedContinuation<Bool,Never>?
    private let voice: VoiceSource
    private let desktop = Desktop()
    private var request = ""
    private var performed: [String] = []
    private var history: [String] = []
    private var carry: [String] = []
    private var previewVisible = false
    var busy: Bool { working || paused || listening }
    var hasTask: Bool { working || paused }
    var retryAvailable: Bool { !request.isEmpty && !hasTask && !problem.isEmpty }
    // Injection points for synthetic end-to-end checks. Production uses the native desktop and API.
    var testModel: ((String,String,Data?) async throws -> String)?
    var testFrame: (() async throws -> Observation)?
    var testInput: ((Action,Observation) async throws -> Void)?

    init(settings: Preferences = .load(), voiceSource: VoiceSource? = nil) {
        self.settings = settings
        voice = voiceSource ?? Voice()
        voice.onError = { [weak self] message in
            self?.mute()
            self?.problem = message
            self?.needsSetup = true
        }
        voice.onPartial = { [weak self] text in
            guard let self, self.listening else { return }
            self.speech = text
            if Self.stopPhrase(text) { self.stop(); return }
            if self.working && !text.isEmpty { self.pause() }
            self.prepareSpeechFrame(text)
        }
        voice.onPhrase = { [weak self] text in
            guard let self, self.listening else { return }
            self.speech = ""
            self.speechCapture?.cancel()
            self.speechCapture = nil
            if Self.stopPhrase(text) { self.stop() }
            else if ["resume","continue"].contains(text.lowercased().clean) && self.paused { self.resume() }
            else { self.submit(text) }
        }
    }
    // Start local visual processing as a spoken phrase settles. No model call or
    // computer action happens until a complete phrase arrives.
    private func prepareSpeechFrame(_ text: String) {
        speechCapture?.cancel()
        speechFrame = nil
        guard mode != .ask, !text.isEmpty,
              CGPreflightScreenCaptureAccess(), testModel == nil else { return }
        speechCapture = Task { [weak self] in
            do {
                try await Task.sleep(for:.milliseconds(280))
                guard let self, self.listening,
                      let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
                let model = self.settings.model
                let start = ProcessInfo.processInfo.systemUptime
                let frame = try await self.desktop.observe(ocr:!model.vision)
                try Task.checkCancellation()
                self.speechFrame = (frame,pid,start)
                try await Task.sleep(for:.seconds(1))
                self.speechFrame = nil
            } catch { /* An interrupted draft uses a fresh observation at submit time. */ }
        }
    }
    static func stopPhrase(_ text: String) -> Bool {
        ["stop","stop glide","cancel","never mind","stop listening"].contains(text.lowercased().trimmingCharacters(in:.whitespacesAndNewlines.union(.punctuationCharacters)))
    }
    func toggleSession() {
        // The same press cancels typed tasks, paused tasks and pending approvals too.
        if busy { stop(); return }
        showHistory = false
        hint = false
        answer = ""
        releaseFocus()
        toggleMic()
    }
    func toggleMic() {
        if listening { mute(); return }
        problem = ""
        listening = true
        mic = Task { await voice.start() }
    }
    func mute() {
        speechCapture?.cancel()
        speechCapture = nil
        speechFrame = nil
        mic?.cancel()
        mic = nil
        voice.stop()
        listening = false
        speech = ""
    }
    func clearMarks() {
        clear()
        hasMarks = false
        previewVisible = false
    }
    func record(_ role: String, _ message: String) {
        entries.append(Entry(role:role,message:message))
        if entries.count > 60 { entries.removeFirst() }
    }
    func cancelRun() {
        generation &+= 1
        run?.cancel()
        run = nil
        let waiter = consent
        consent = nil
        if proposal != nil || previewVisible { clearMarks() }
        proposal = nil
        working = false
        status = ""
        waiter?.resume(returning:false)
    }
    func pause() {
        guard working else { return }
        cancelRun()
        paused = true
        status = "Paused • You have control"
    }
    func resume() {
        guard paused else { return }
        paused = false
        runTurn()
    }
    func stop() {
        let active = busy
        cancelRun()
        mute()
        paused = false
        clearMarks()
        if active {
            answer = "Stopped."
            if !request.isEmpty { record("Glide", "Stopped.") }
        }
    }
    func reset() {
        stop()
        answer = ""; problem = ""; status = ""; draft = ""; request = ""
        showHistory = false
        entries = []; history = []; performed = []; carry = []
        target = ""; needsSetup = false
    }
    func apply(_ preferences: Preferences) {
        if preferences.model != settings.model { reset() }
        settings = preferences
        settings.save()
        settingsChanged()
    }
    func changeMode(_ newMode: ControlMode) {
        if newMode == mode { return }
        let input = draft
        if newMode == .ask || mode == .ask { reset() }
        else { stop(); answer = ""; problem = "" }
        settings.mode = newMode
        draft = input
    }
    func submitDraft() {
        let value = draft.clean
        if value.isEmpty { return }
        draft = ""
        submit(value)
    }
    func submit(_ value: String) {
        let input = value.clean
        guard !input.isEmpty else { return }
        if Self.stopPhrase(input) && busy { stop(); return }
        if hasTask || (!performed.isEmpty && !problem.isEmpty) {
            history.append("Interrupted request: " + request)
            if !performed.isEmpty { history.append("Performed: " + performed.joined(separator:", ").clipped(500)) }
        }
        cancelRun()
        paused = false
        showHistory = false
        hint = false
        needsSetup = false
        answer = ""; problem = ""; request = input; performed = []
        history = Array(history.suffix(6))
        carry = history
        record("You",input)
        runTurn()
    }
    func retry() {
        guard retryAvailable else { return }
        problem = ""; needsSetup = false
        runTurn()
    }
    func approve() {
        guard let waiter = consent, proposal != nil else { return }
        consent = nil
        proposal = nil
        clearMarks()
        status = "Applying step…"
        releaseFocus()
        waiter.resume(returning:true)
    }
    private func runTurn() {
        generation &+= 1
        let token = generation
        working = true
        target = ""
        status = "Getting ready…"
        releaseFocus()
        run = Task {
            do {
                try Task.checkCancellation()
                try await performTurn()
            } catch {
                guard generation == token, !Task.isCancelled else { return }
                if previewVisible { clearMarks() }
                problem = error.localizedDescription
                needsSetup = true
                record("Stopped",problem)
                mute()
            }
            guard generation == token else { return }
            working = false
            status = ""
            run = nil
        }
    }

    private func finish(_ message: String) {
        answer = message
        record("Glide",message)
        history += ["User: " + request.clipped(500), "Glide: " + message.clipped(600)]
        history = Array(history.suffix(8))
    }
    private func performTurn() async throws {
        let config = settings.model
        var prepared = speechFrame
        speechFrame = nil
        var client: ModelClient?
        var direct = Action.shortcut(request, mode:mode)
        if direct?.kind == "open", AppLocator.find(direct?.text ?? "") == nil { direct = nil }
        if direct?.kind == "clear" { clearMarks(); finish("Annotations cleared."); return }
        if direct == nil && testModel == nil {
            try config.validate()
            status = "Connecting to \(config.provider.title)…"
            let key: String
            if config.provider == .chatGPT {
                _ = try await PlanAccounts.shared.access(config.accountID)
                guard !config.model.isEmpty else { throw GlideError("Choose a ChatGPT model in Settings.") }
                key = ""
            } else {
                key = try Credentials.read(config)
                if key.isEmpty && config.provider.requiresKey {
                    throw GlideError("Enter your \(config.provider.title) key in Model settings.")
                }
            }
            if mode != .ask && testFrame == nil && !CGPreflightScreenCaptureAccess() {
                throw GlideError("Allow Screen Recording in Settings to work with your display. Ask mode works without it.")
            }
            try Task.checkCancellation()
            client = ModelClient(config:config,key:key)
        }
        var lastAction: Action?
        var taskDisplay: CGDirectDisplayID?
        var sameCount = 0
        while performed.count < 16 {
            try Task.checkCancellation()
            let app = testModel == nil && mode != .ask ? NSWorkspace.shared.frontmostApplication : nil
            let appName = app?.localizedName ?? "the active app"
            let observedPID = app?.processIdentifier
            var frame: Observation?
            let next: Action
            if let literal = direct {
                next = literal
                if literal.isInput {
                    let id = CGMainDisplayID()
                    let bounds = CGDisplayBounds(id)
                    frame = Observation(jpeg:Data(),text:"",displayID:id,bounds:bounds,width:Int(bounds.width),height:Int(bounds.height))
                }
            } else {
                if mode != .ask {
                    status = "Reading the screen…"
                    if let testFrame { frame = try await testFrame() }
                    else if let snapshot = prepared, snapshot.pid == observedPID,
                            snapshot.screen.displayID == NSScreen.pointerScreen?.displayID,
                            ProcessInfo.processInfo.systemUptime - snapshot.when < 1 {
                        frame = snapshot.screen
                    } else { frame = try await desktop.observe(ocr:!config.vision,displayID:taskDisplay) }
                    taskDisplay = frame?.displayID
                    prepared = nil
                }
                try Task.checkCancellation()
                status = performed.isEmpty ? "Thinking with \(config.label)…" : "Checking step \(performed.count)…"
                let system = Planner.system(mode)
                let prompt = Planner.prompt(request:request,app:mode == .ask ? "" : appName, history:carry,
                                            actions:performed,ocr:frame?.text ?? "",preferences:settings.instructions)
                let image = config.vision ? frame?.jpeg : nil
                let reply: String
                if let testModel { reply = try await testModel(system,prompt,image) }
                else if let client { reply = try await client.complete(system:system,prompt:prompt,jpeg:image) }
                else { throw GlideError("Model unavailable.") }
                try Task.checkCancellation()
                next = try Action.decode(reply,mode:mode)
            }
            if next.kind == "done" { finish(next.description); return }
            if next.kind == "clear" { clearMarks(); finish("Annotations cleared."); return }
            if next.isMark, let frame {
                draw(next,frame,false)
                hasMarks = true
                finish(next.description)
                return
            }
            if next.kind == "click", performed.contains(where:{ $0.hasPrefix("Click at ") }),
               request.range(of:#"\b(once|one time|only one click)\b"#,options:[.regularExpression,.caseInsensitive]) != nil {
                throw GlideError("A click already ran. I blocked a second one because you asked for a single click.")
            }
            if let lastAction, next.kind == lastAction.kind && next.description == lastAction.description {
                sameCount += 1
                if (["type","open"].contains(next.kind) && sameCount >= 1) || sameCount >= 3 {
                    throw GlideError("The model repeated the same step. I stopped to avoid a duplicate. Check the app before continuing.")
                }
            } else { sameCount = 0 }
            lastAction = next
            if next.isInput && testInput == nil && !AXIsProcessTrusted() {
                throw GlideError("Allow Accessibility for Glide in Settings before it can click or type.")
            }
            if next.kind == "key" {
                let keys = try DesktopInput.keySequence(next.keys ?? [])
                guard !settings.shortcut.matches(keys) else {
                    throw GlideError("That shortcut is reserved for turning Glide on and off.")
                }
            }
            if next.kind == "open", AppLocator.find(next.text ?? "") == nil {
                throw GlideError("I couldn’t find \(next.text ?? "that app") in Applications.")
            }
            if next.changesMac { clearMarks() }
            if next.isInput, let frame, Action.pointer.contains(next.kind) {
                movePanel(next,frame)
                previewVisible = true
                draw(next,frame,true)
            }
            if next.reviewNeeded(mode,app:appName,request:request) {
                target = next.kind == "open" ? "Applications" : appName
                status = "Review in \(target)"
                proposal = next
                let approved = await withCheckedContinuation { consent = $0 }
                guard approved else { throw CancellationError() }
                try Task.checkCancellation()
            }
            status = next.record
            releaseFocus()
            try await Task.sleep(for:.milliseconds(settings.pace == .fast ? 55 : 140))
            try Task.checkCancellation()
            if next.isInput, let frame {
                if testInput == nil && (observedPID == nil || observedPID != NSWorkspace.shared.frontmostApplication?.processIdentifier) {
                    throw GlideError("The active app changed. I stopped before sending input.")
                }
                if let testInput { try await testInput(next,frame) }
                else { try await desktop.perform(next,in:frame) }
            } else if next.kind == "open", let url = AppLocator.find(next.text ?? "") {
                _ = try await NSWorkspace.shared.openApplication(at:url,configuration:.init())
            } else if next.kind == "wait" {
                try await Task.sleep(for:.milliseconds(520))
            } else { throw GlideError("No destination was available.") }
            try Task.checkCancellation()
            clearMarks()
            performed.append(next.record)
            record("Step \(performed.count)",next.record)
            if direct != nil {
                finish(next.kind == "open" ? "Opened \(next.text ?? "the app")." : "Sent to \(appName).")
                return
            }
            try await Task.sleep(for:.milliseconds(settings.pace.delay))
        }
        throw GlideError("Reached the 16-step limit. Check the result and give another instruction.")
    }
}
