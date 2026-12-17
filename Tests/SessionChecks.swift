import Foundation

@MainActor private final class TestVoice: VoiceSource {
    var onPartial: (String) -> Void = { _ in }
    var onPhrase: (String) -> Void = { _ in }
    var onError: (String) -> Void = { _ in }
    var started = false
    func start() async { if !Task.isCancelled { started = true } }
    func stop() { started = false }
}

/// Scripted model and display. A nil response deliberately stays in flight across cancellation.
@MainActor private final class SessionProbe {
    let voice = TestVoice()
    var frames = 0
    var prompts: [String] = []
    var images: [Data?] = []
    var inputs: [Action] = []
    var marks: [Action] = []
    var pending: CheckedContinuation<String, Never>?
    var lateReplyReturned = false

    func make(_ mode: ControlMode, _ script: String?...) -> Session {
        let session = Session(settings:Preferences(),voiceSource:voice)
        session.settings.model.vision = true
        session.settings.pace = .fast
        session.settings.mode = mode
        session.testFrame = {
            self.frames += 1
            return Observation(jpeg: Data([UInt8(self.frames)]), text: "Synthetic OCR \(self.frames)",
                               displayID: 0, bounds: CGRect(x: 0, y: 0, width: 800, height: 600),
                               width: 800, height: 600)
        }
        session.testInput = { action, _ in self.inputs.append(action) }
        session.draw = { action, _, preview in if !preview { self.marks.append(action) } }
        session.testModel = { _, prompt, image in
            let index = self.prompts.count
            self.prompts.append(prompt)
            self.images.append(image)
            precondition(index < script.count, "Unexpected model invocation")
            if let response = script[index] { return response }
            let response = await withCheckedContinuation { self.pending = $0 }
            self.lateReplyReturned = true
            return response
        }
        return session
    }
}

@MainActor func sessionChecks() async throws {
    // Synchronize on state changes instead of assuming any specific scheduling speed.
    func until(line: Int = #line, _ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !ready() {
            guard ContinuousClock.now < deadline else { throw GlideError("Session check timed out at line \(line)") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
    let click = #"{"kind":"click","x":0,"y":1000}"#
    let done = #"{"kind":"done","text":"Complete"}"#
    let mark = #"{"kind":"circle","x":125,"y":90,"text":"Here"}"#
    let invalid = #"{"kind":"click","x":1001,"y":0}"#
    let action = try Action.decode(click, mode: .review)
    precondition(action.x == 0 && action.y == 1000)
    precondition(!action.reviewNeeded(.act, app: "Notes", request: "Select a row"))
    precondition(action.reviewNeeded(.act, app: "Terminal", request: "Select a row"))
    precondition(action.reviewNeeded(.act, app: "Notes", request: "Delete the note"))
    for risky in [Action(kind: "key", keys: ["return"]), Action(kind: "type", text: "Hi\n"),
                  Action(kind: "click", label: "Send"), Action(kind:"click",label:"Post"), Action(kind:"key",keys:[" return "]), Action(kind: "click", sensitive: true)] {
        precondition(risky.reviewNeeded(.act, app: "Notes", request: "Proceed"))
    }
    for bad in [invalid, "", "{", click + done, #"{"kind":"unknown"}"#,
                #"{"kind":"point","x":-1,"y":4}"#, #"{"kind":"drag","x":8,"y":9,"x2":0}"#,
                #"{"kind":"scroll","x":3,"y":1,"amount":0}"#, #"{"kind":"open","text":"../Other"}"#] {
        precondition((try? Action.decode(bad, mode: .review)) == nil)
    }
    precondition(Action.shortcut("press cmd+f", mode: .act)?.keys == ["cmd", "f"])
    precondition(Action.shortcut("press cmd+f", mode: .guide) == nil)
    precondition(Action.shortcut("open Calculator", mode: .ask) == nil)
    precondition(Session.stopPhrase("Stop Glide!") && !Session.stopPhrase("Stop by the cafe"))

    do {
        var latch = ShortcutLatch()
        let presses = [true,true,true,false,false,true,false].map { latch.update(pressed:$0) }
        precondition(presses == [true,false,false,false,false,true,false])
        for (shortcut,keys) in [(Shortcut.globe,["control","space"]),(.option,["option","space"]),
                               (.multi,["alt","ctrl","space"]),(.letter,["ctrl","option","g"])] {
            let strokes = try DesktopInput.keySequence(keys)
            precondition(Shortcut.allCases.filter { $0.matches(strokes) } == [shortcut])
        }
        let probe = SessionProbe()
        let s = probe.make(.auto, click, #"{"kind":"key","keys":["return"],"sensitive":true}"#, done, nil)
        precondition(Preferences().mode == .auto && !s.busy)
        s.toggleSession()
        try await until { probe.voice.started }
        probe.voice.onPartial("Choose")
        probe.voice.onPhrase("Choose the item and press return")
        try await until { !s.working }
        precondition(s.listening && probe.voice.started && s.proposal == nil && s.answer == "Complete")
        precondition(probe.inputs.map(\.kind) == ["click","key"])
        probe.voice.onPhrase("Choose the next item")
        try await until { probe.pending != nil }
        s.toggleSession()
        precondition(!s.busy && !probe.voice.started && s.speech.isEmpty && s.proposal == nil)
        probe.voice.onPhrase("Late speech")
        probe.pending!.resume(returning:click)
        try await until { probe.lateReplyReturned }
        precondition(!s.busy && probe.inputs.count == 2 && probe.prompts.count == 4)
        s.toggleSession()
        s.toggleSession()
        await Task.yield()
        precondition(!s.busy && !probe.voice.started)
        s.toggleSession()
        try await until { probe.voice.started }
        probe.voice.onPartial("Stop Glide")
        precondition(!s.busy && !probe.voice.started)
    }
    do {
        let probe = SessionProbe()
        let s = probe.make(.auto)
        s.submit("Press ctrl+option+space")
        try await until { !s.working }
        precondition(s.problem.contains("reserved") && probe.inputs.isEmpty)
        s.submit("Press cmd+f")
        try await until { !s.working }
        precondition(probe.inputs.map(\.kind) == ["key"] && s.proposal == nil)
    }
    do {
        let probe = SessionProbe()
        let s = probe.make(.review,click)
        s.submit("Select this")
        try await until { s.proposal != nil }
        s.toggleSession()
        s.approve()
        precondition(!s.busy && !probe.voice.started && s.proposal == nil && probe.inputs.isEmpty)
    }
    do {
        let probe = SessionProbe()
        let s = probe.make(.review, click, done)
        s.draft = "Select the item"
        s.submitDraft()
        try await until { s.proposal == action }
        precondition(s.draft.isEmpty && probe.inputs.isEmpty && probe.frames == 1)
        s.approve()
        s.approve()
        try await until { !s.working }
        precondition(probe.inputs == [action] && s.answer == "Complete" && s.problem.isEmpty)
        precondition(probe.images == [Data([1]), Data([2])] && probe.prompts.last!.contains(action.record))
    }
    do {
        let probe = SessionProbe()
        let s = probe.make(.act, click)
        s.submit("Send this message")
        try await until { s.proposal == action }
        s.stop()
        s.approve()
        precondition(probe.inputs.isEmpty && s.proposal == nil && !s.busy)
    }
    do {
        let probe = SessionProbe()
        let write = #"{"kind":"type","text":"Draft title"}"#
        let s = probe.make(.act, write, write)
        s.submit("Fill in the title")
        try await until { !s.working }
        precondition(probe.inputs.map(\.text) == ["Draft title"] && probe.frames == 2)
        precondition(!s.problem.isEmpty && s.answer.isEmpty)
    }
    do {
        let probe = SessionProbe()
        let s = probe.make(.act, click, #"{"kind":"click","x":800,"y":755}"#)
        s.submit("Click the button once and tell me what happened")
        try await until { !s.working }
        precondition(probe.inputs.count == 1 && s.problem.contains("blocked"))
    }
    for replace in [false, true] {
        let probe = SessionProbe()
        let s = probe.make(.review, nil, done)
        s.submit("Original instruction")
        try await until { probe.pending != nil }
        if replace {
            s.submit("Changed instruction")
            try await until { s.answer == "Complete" }
            precondition(probe.prompts.last!.contains("Changed instruction"))
        } else { s.stop() }
        probe.pending!.resume(returning: click)
        try await until { probe.lateReplyReturned }
        precondition(s.answer == (replace ? "Complete" : "Stopped."))
        precondition(s.proposal == nil && !s.busy && probe.inputs.isEmpty && s.problem.isEmpty)
    }
    do {
        let probe = SessionProbe()
        let s = probe.make(.review, click, #"{"kind":"click","x":25,"y":50}"#, done)
        s.submit("Choose the item")
        try await until { s.proposal != nil }
        s.pause()
        s.approve()
        precondition(s.paused && !s.working && s.proposal == nil)
        s.resume()
        try await until { s.proposal?.x == 25 }
        precondition(probe.frames == 2 && probe.inputs.isEmpty)
        s.approve()
        try await until { !s.working }
        precondition(probe.inputs.map(\.x) == [25] && s.answer == "Complete")
    }
    do {
        let probe = SessionProbe()
        let s = probe.make(.guide, click, mark, mark, done)
        s.settings.model.vision = false
        s.submit("Indicate the icon")
        try await until { !s.working }
        precondition(s.retryAvailable && probe.inputs.isEmpty && probe.marks.isEmpty)
        s.retry()
        try await until { !s.working }
        precondition(s.hasMarks && probe.marks.map(\.kind) == ["circle"])
        precondition(probe.prompts.last!.contains("Synthetic OCR 2") && probe.images.allSatisfy { $0 == nil })
        s.submit("clear annotations")
        try await until { !s.working }
        precondition(!s.hasMarks && probe.frames == 2)
        s.changeMode(.ask)
        s.settings.model.vision = true
        s.submit("Answer the question")
        try await until { !s.working }
        precondition(s.retryAvailable && probe.marks.count == 1)
        s.retry()
        try await until { !s.working }
        precondition(s.answer == "Complete" && probe.frames == 2 && probe.images.allSatisfy { $0 == nil })
        precondition(!probe.prompts.last!.contains("Synthetic OCR") && !probe.prompts.last!.contains("Indicate"))
    }
    for malformed in ["{", invalid] {
        let probe = SessionProbe()
        let s = probe.make(.act, malformed)
        s.submit("Choose an item")
        try await until { !s.working }
        precondition(s.retryAvailable && s.proposal == nil && probe.inputs.isEmpty)
    }
}
