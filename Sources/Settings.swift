import SwiftUI
import AppKit
import AVFoundation
import Speech

struct SettingsView: View {
    @ObservedObject var agent: Session
    @State private var values: Preferences
    @State private var section: Int
    @State private var key = ""
    @State private var keyChanged = false
    @State private var choices: [String] = []
    @State private var note = ""
    @State private var failed = false
    @State private var testing = false
    @State private var job: Task<Void,Never>?
    @State private var screen = false
    @State private var control = false
    @State private var microphone = false
    @State private var speech = false
    let close: () -> Void
    init(agent:Session, access:Bool, close:@escaping () -> Void) {
        self.agent = agent
        _values = State(initialValue:agent.settings)
        _section = State(initialValue:access ? 1 : 0)
        self.close = close
    }

    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            HStack(spacing:12) {
                Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:48,height:48)
                VStack(alignment:.leading,spacing:3) {
                    Text("Glide").font(.system(size:21,weight:.semibold))
                    Text("Your Mac assistant").foregroundStyle(Color.cool)
                }
                Spacer()
                Label("Cloud only",systemImage:"cloud")
                    .font(.system(size:12,weight:.medium)).foregroundStyle(Color.aqua)
            }
            Picker("",selection:$section) {
                Text("Model").tag(0)
                Text("Access").tag(1)
                Text("Controls").tag(2)
            }.pickerStyle(.segmented).labelsHidden().disabled(testing)
            Group {
                switch section {
                case 0: model
                case 1: access
                default: controls
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            HStack(spacing:10) {
                if testing { ProgressView().controlSize(.small) }
                Text(note).font(.system(size:12)).foregroundStyle(failed ? Color.orange : Color.mintDot)
                    .lineLimit(3).fixedSize(horizontal:false,vertical:true)
                Spacer()
                Button(testing ? "Stop" : "Cancel") {
                    if testing {
                        job?.cancel()
                        testing = false
                        note = ""
                    } else { close() }
                }.keyboardShortcut(.cancelAction)
                Button("Save",action:save).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(testing)
            }.controlSize(.large)
        }.padding(24).frame(width:540,height:595)
            .background(LinearGradient(colors:[Color.panel,.night],startPoint:.topLeading,endPoint:.bottomTrailing))
            .foregroundStyle(.white).tint(.iris).preferredColorScheme(.dark)
            .onDisappear { job?.cancel() }
            .onAppear { permissions() }
            .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in permissions() }
    }
    private func line<V: View>(_ title:String, @ViewBuilder content: () -> V) -> some View {
        HStack(spacing:12) {
            Text(title).fontWeight(.medium).frame(width:94,alignment:.leading)
            content().frame(maxWidth:.infinity,alignment:.leading)
        }.frame(minHeight:30)
    }
    private func caption(_ text:String) -> some View {
        Text(text).font(.system(size:12)).lineSpacing(2).foregroundStyle(Color.cool).fixedSize(horizontal:false,vertical:true)
    }
    private func forgetDraftKey() {
        key = ""; keyChanged = false; choices = []; note = ""
        job?.cancel(); testing = false
    }
    private var model: some View {
        VStack(alignment:.leading,spacing:12) {
            line("Provider") {
                Picker("",selection:Binding(get:{ values.model.provider },set:{ provider in
                    values.choose(provider)
                    forgetDraftKey()
                })) {
                    ForEach(Provider.allCases,id:\.self) { p in Text(p.title).tag(p) }
                }.labelsHidden()
            }
            .disabled(testing)
            if values.model.provider == .chatGPT {
                AccountSettings(config:$values.model,busy:$testing,note:$note,failed:$failed,job:$job,agent:agent)
            } else {
                apiFields.disabled(testing)
            }
            line("Screen input") {
                Picker("",selection:$values.model.vision) {
                    Text("Vision").tag(true)
                    Text("OCR text").tag(false)
                }.pickerStyle(.segmented).labelsHidden()
            }
            caption(values.model.vision ? "Screen tasks send an image of the display under the pointer to your provider. Ask mode sends only text." : "Apple Vision reads text locally. Screen tasks share the extracted text and positions with your provider. Ask mode sends only your conversation.")
            if values.model.provider != .chatGPT || !values.model.model.isEmpty {
                HStack {
                    Button("Test model") { probe(list:false) }.disabled(testing)
                    caption("Uses a sample prompt without your screen.")
                }
            }
        }.textFieldStyle(.roundedBorder)
    }
    private var apiFields: some View {
        VStack(alignment:.leading,spacing:10) {
            if values.model.provider == .compatible {
                line("Base URL") {
                    TextField("https://…/v1",text:Binding(get:{ values.model.baseURL },set:{ value in
                        if values.model.baseURL != value { values.model.baseURL = value; forgetDraftKey() }
                    }))
                }
            }
            line(values.model.provider.requiresKey ? "API key" : "Key (optional)") {
                HStack {
                    SecureField(keyChanged ? "Key will be cleared" : "Keep saved key or enter a new one",text:Binding(get:{ key },set:{ key = $0; keyChanged = true }))
                    Button("Clear") { key = ""; keyChanged = true }
                        .help("Remove the saved key for this provider and URL when you save")
                }
            }
            line("Model ID") {
                HStack(spacing:5) {
                    TextField("Type a model ID",text:$values.model.model)
                    if !choices.isEmpty {
                        Menu {
                            ForEach(choices,id:\.self) { name in Button(name) { values.model.model = name; note = "" } }
                        } label: { Text("Choose") }.fixedSize()
                    }
                    Button("Find") { probe(list:true) }.disabled(testing)
                }
            }
            if values.model.provider == .gemini {
                HStack(spacing:16) {
                    Link("Get an AI Studio key",destination:URL(string:"https://aistudio.google.com/apikey")!)
                    Link("Check plan credits",destination:URL(string:"https://aistudio.google.com/docs/google-ai-plans")!)
                }.foregroundStyle(Color.aqua)
                caption("Choose a Free Tier project if eligible. This uses Gemini API quota separately from the Gemini app. Google may use free-tier content to improve products. Keep sensitive screens private.")
            } else if values.model.provider == .anthropic {
                Link("Claude Console",destination:URL(string:"https://platform.claude.com/")!).foregroundStyle(Color.aqua)
                caption("Claude Free doesn’t cover API requests. This option uses separately billed Claude API credits.")
            } else if values.model.provider == .openAI {
                caption("This option uses your OpenAI API balance. Choose ChatGPT plan above to use your subscription instead.")
            } else {
                caption("Enter an HTTPS service you trust. Requests use this provider’s account and billing.")
            }
        }
    }

    private var access: some View {
        VStack(alignment:.leading,spacing:15) {
            caption("Grant only what you need. Ask mode and simple app launches work without desktop access.")
            accessRow("display","Screen Recording","See the display where the task starts.",screen) {
                if !CGRequestScreenCaptureAccess() { openPrivacy("ScreenCapture") }
                permissions()
            }
            accessRow("cursorarrow.click.2","Accessibility","Click, type and detect double Escape.",control) {
                let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                if !AXIsProcessTrustedWithOptions([prompt:true] as CFDictionary) { openPrivacy("Accessibility") }
                permissions()
            }
            accessRow("mic","Microphone","Capture audio in voice mode.",microphone) {
                if AVCaptureDevice.authorizationStatus(for:.audio) == .notDetermined {
                    AVCaptureDevice.requestAccess(for:.audio) { _ in DispatchQueue.main.async { permissions() } }
                } else { openPrivacy("Microphone") }
            }
            accessRow("waveform","Speech Recognition","Turn spoken phrases into text.",speech) {
                if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
                    SFSpeechRecognizer.requestAuthorization { _ in DispatchQueue.main.async { permissions() } }
                } else { openPrivacy("SpeechRecognition") }
            }
            caption("After changing permissions you may need to quit and reopen Glide. Speech stays on this Mac when on-device recognition is supported. Otherwise Apple may process audio.")
            Button("Refresh access",action:permissions)
        }
    }

    private func accessRow(_ icon:String,_ name:String,_ detail:String,_ allowed:Bool,_ request:@escaping ()->Void) -> some View {
        HStack(spacing:13) {
            Image(systemName:icon).font(.system(size:18)).frame(width:24).foregroundStyle(Color.aqua)
            VStack(alignment:.leading,spacing:3) { Text(name).fontWeight(.semibold); caption(detail) }
            Spacer()
            if allowed {
                Label("Allowed",systemImage:"checkmark.circle.fill").foregroundStyle(Color.mintDot)
            } else { Button("Allow",action:request) }
        }.frame(minHeight:39)
    }
    private func permissions() {
        screen = CGPreflightScreenCaptureAccess()
        control = AXIsProcessTrusted()
        microphone = AVCaptureDevice.authorizationStatus(for:.audio) == .authorized
        speech = SFSpeechRecognizer.authorizationStatus() == .authorized
    }
    private func openPrivacy(_ service:String) {
        if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_\(service)") { NSWorkspace.shared.open(url) }
    }

    private var controls: some View {
        VStack(alignment:.leading,spacing:13) {
            line("Start / stop") {
                Picker("",selection:$values.shortcut) {
                    ForEach(Shortcut.allCases,id:\.self) { s in Text(s.rawValue).tag(s) }
                }.labelsHidden()
            }
            if !agent.shortcutWarning.isEmpty { Text(agent.shortcutWarning).font(.caption).foregroundStyle(.orange) }
            line("Action pace") {
                Picker("",selection:$values.pace) {
                    ForEach(Pace.allCases,id:\.self) { p in Text(p.rawValue).tag(p) }
                }.pickerStyle(.segmented).labelsHidden()
            }
            caption("Press once to listen. Press again to stop the task and microphone. Moving your pointer keeps Glide running. Press Escape twice for an emergency stop.")
            Text("Custom instructions").fontWeight(.semibold)
            TextEditor(text:$values.instructions).font(.system(size:13))
                .scrollContentBackground(.hidden).padding(8).frame(height:78)
                .background(.black.opacity(0.25),in:RoundedRectangle(cornerRadius:9))
                .onChange(of:values.instructions) { _,v in if v.count > 800 { values.instructions = String(v.prefix(800)) } }
            caption("Sent to the selected model with each request. For example, “Use Safari for web searches.”")
            caption("Auto runs steps without asking. Stay nearby and check the target before speaking. Choose Review to approve each step. Glide remembers your choice.")
        }
    }
    private func save() {
        do {
            values.model.model = values.model.model.clean
            values.model.baseURL = values.model.baseURL.clean
            try values.model.validate()
            if values.model.provider == .chatGPT {
                if !values.model.model.isEmpty && PlanAccounts.shared.profile(values.model.accountID)?.enabled != true { throw PlanAccounts.missing }
            } else {
                guard !values.model.model.isEmpty else { throw GlideError("Choose a model or enter a model ID.") }
                if values.model.provider.requiresKey && !keyChanged {
                    let secret = try keyChanged ? key.clean : Credentials.read(values.model)
                    guard !secret.isEmpty else { throw GlideError("Enter an API key or choose ChatGPT plan.") }
                }
            }
            if keyChanged { try Credentials.write(key,config:values.model) }
            agent.apply(values)
            close()
        } catch {
            failed = true; note = error.localizedDescription; section = 0
        }
    }
    private func probe(list: Bool) {
        job?.cancel()
        let prefs = values
        let typedKey = keyChanged ? key : nil
        testing = true; failed = false; note = list ? "Finding models…" : "Testing model…"
        job = Task { @MainActor in
            do {
                try prefs.model.validate()
                let secret = try prefs.model.provider == .chatGPT ? "" : (typedKey ?? Credentials.read(prefs.model))
                let client = ModelClient(config:prefs.model,key:secret)
                if list {
                    let result = try await client.models()
                    try Task.checkCancellation()
                    choices = result
                    note = result.isEmpty ? "No models found." : "Found \(result.count) models. Select Choose."
                } else {
                    let start = ProcessInfo.processInfo.systemUptime
                    let raw = try await client.complete(system:Planner.system(.ask),prompt:"Reply with OK in the text field.",jpeg:nil)
                    _ = try Action.decode(raw,mode:.ask)
                    try Task.checkCancellation()
                    let elapsed = ProcessInfo.processInfo.systemUptime - start
                    note = "Model replied in " + String(format:"%.2f",elapsed) + " s."
                }
            } catch {
                if Task.isCancelled { return }
                failed = true; note = error.localizedDescription
            }
            testing = false
        }
    }
}
