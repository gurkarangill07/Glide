import SwiftUI
import AppKit

extension Color {
    static let aqua = Color(red:0.54,green:0.84,blue:1)
    static let iris = Color(red:0.41,green:0.43,blue:0.98)
    static let cool = Color(red:0.71,green:0.74,blue:0.82)
    static let night = Color(red:0.085,green:0.09,blue:0.125)
    static let panel = Color(red:0.13,green:0.14,blue:0.19)
    static let mintDot = Color(red:0.38,green:0.91,blue:0.73)
}
struct BarHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value,nextValue()) }
}
struct DragArea: NSViewRepresentable {
    class Handle: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with:event) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds,cursor:.openHand) }
    }
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ nsView: Handle,context: Context) {}
}
struct Glyph: View {
    let icon: String
    let help: String
    var tint: Color = .cool
    var active = false
    var tap: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action:tap) {
            Image(systemName:icon).font(.system(size:13,weight:.medium))
                .foregroundStyle(hover ? .white : tint)
                .frame(width:26,height:26)
                .background(.white.opacity(hover || active ? 0.13 : 0),in:RoundedRectangle(cornerRadius:8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }.help(help).accessibilityLabel(help)
    }
}
struct SmallButton: View {
    let title: String
    var primary = false
    var icon = ""
    var tap: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action:tap) {
            HStack(spacing:5) {
                if !icon.isEmpty { Image(systemName:icon).font(.system(size:10,weight:.semibold)) }
                Text(title).lineLimit(1).font(.system(size:12,weight:.semibold))
            }.padding(.horizontal,11).frame(height:28)
                .background(primary ? Color.iris : Color.white.opacity(0.09),in:Capsule())
                .overlay(Capsule().fill(Color.white.opacity(hover ? 0.1 : 0)))
        }.buttonStyle(.plain).onHover { hover = $0 }
    }
}
struct FittedText: View {
    let value: String
    var limit: CGFloat = 132
    @State private var height: CGFloat = 20
    var body: some View {
        ScrollView {
            Text(value).font(.system(size:14)).lineSpacing(2).textSelection(.enabled)
                .frame(maxWidth:.infinity,alignment:.leading).fixedSize(horizontal:false,vertical:true)
                .background(GeometryReader { g in Color.clear.onAppear { height = g.size.height }
                    .onChange(of:g.size.height) { _,h in height = h } })
        }.frame(height:min(limit,ceil(height)+2)).scrollBounceBehavior(.basedOnSize)
    }
}

struct Bar: View {
    @ObservedObject var agent: Session
    var heightChanged: (CGFloat) -> Void
    @FocusState private var editing: Bool
    @State private var microphoneHover = false
    private var config: ModelConfig { agent.settings.model }
    var body: some View {
        VStack(spacing:10) {
            header
            if agent.showHistory { history }
            if agent.busy || !agent.problem.isEmpty || !agent.answer.isEmpty {
                result
            }
            inputBar
            if !agent.shortcutWarning.isEmpty {
                Button(agent.shortcutWarning,action:agent.openSettings)
                    .buttonStyle(.plain).foregroundStyle(.orange).font(.caption)
            } else if config.provider == .chatGPT && config.model.isEmpty && !agent.busy && agent.problem.isEmpty {
                HStack {
                    Image(systemName:"person.crop.circle").foregroundStyle(Color.aqua)
                    Text("Use your ChatGPT plan").font(.system(size:13,weight:.medium))
                    Spacer()
                    SmallButton(title:"Connect account",primary:true,tap:agent.openSettings)
                }.padding(.horizontal,5)
            } else if agent.hint && !agent.busy && agent.problem.isEmpty {
                HStack(spacing:6) {
                    Image(systemName:"keyboard").foregroundStyle(Color.aqua)
                    Text(agent.settings.shortcut.rawValue).foregroundStyle(Color.aqua)
                    Text("Start / stop voice").foregroundStyle(Color.cool)
                    Spacer()
                    if agent.mode == .auto { Text("Auto runs without approval").foregroundStyle(Color.orange) }
                    Glyph(icon:"xmark",help:"Dismiss tip") { agent.hint = false }
                }.font(.system(size:12,weight:.medium)).padding(.leading,5)
            }
        }
        .padding(12).frame(width:510).fixedSize(horizontal:true,vertical:true)
        .background {
            ZStack {
                Color.night
                RadialGradient(colors:[Color.iris.opacity(0.22),.clear],center:.topLeading,startRadius:2,endRadius:260)
                LinearGradient(colors:[.white.opacity(0.045),.clear],startPoint:.top,endPoint:.bottom)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius:23,style:.continuous))
        .overlay(RoundedRectangle(cornerRadius:23,style:.continuous).strokeBorder(.white.opacity(0.16),lineWidth:1))
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .tint(Color.aqua)
        .background(GeometryReader { g in Color.clear.preference(key:BarHeight.self,value:g.size.height) })
        .onPreferenceChange(BarHeight.self) { h in DispatchQueue.main.async { heightChanged(h) } }
        .onChange(of:agent.focus) { _,_ in editing = true }
        .onChange(of:agent.busy) { _,new in if new { editing = false } }
    }
    private var header: some View {
        HStack(spacing:4) {
            HStack(spacing:7) {
                Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:28,height:28)
                Text("Glide").font(.system(size:15,weight:.semibold))
            }.overlay(DragArea()).help("Drag to move Glide")
            Image(systemName:"cloud.fill").font(.system(size:11)).foregroundStyle(Color.aqua).padding(.leading,6)
            Button(action:agent.openSettings) {
                Text(config.label)
                    .font(.system(size:12,weight:.medium)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(Color.cool)
            }.buttonStyle(.plain).help(config.provider.title + " • " + config.baseURL)
            DragArea().frame(minWidth:10,maxWidth:.infinity).frame(height:23)
            if agent.hasMarks { Glyph(icon:"eraser",help:"Clear annotations",tint:.aqua) { agent.clearMarks() } }
            if !agent.entries.isEmpty || !agent.problem.isEmpty {
                Glyph(icon:"square.and.pencil",help:"Start a new session") { agent.reset() }
            }
            Glyph(icon:"clock.arrow.circlepath",help:"Session activity",active:agent.showHistory) { agent.showHistory.toggle() }
            Glyph(icon:"gearshape",help:"Settings",tap:agent.openSettings)
            Glyph(icon:"xmark",help:"Stop and hide Glide",tap:agent.hide)
        }.padding(.horizontal,2)
    }
    private var inputBar: some View {
        HStack(spacing:9) {
            Menu {
                ForEach(ControlMode.allCases,id:\.self) { mode in
                    Button { agent.changeMode(mode); agent.settings.save() } label: {
                        Label(mode.rawValue + "  ·  " + mode.detail,systemImage:agent.mode == mode ? "checkmark" : mode.symbol)
                    }
                }
            } label: {
                HStack(spacing:5) {
                    Image(systemName:agent.mode.symbol)
                    Text(agent.mode.rawValue).fontWeight(.medium)
                    Image(systemName:"chevron.down").font(.system(size:8,weight:.bold))
                }.font(.system(size:12)).foregroundStyle(agent.mode == .act || agent.mode == .auto ? Color.orange : Color.aqua)
                    .padding(.horizontal,9).frame(height:29).background(Color.white.opacity(0.065),in:Capsule())
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(agent.mode.detail)
            TextField("",text:$agent.draft,prompt:Text(agent.hasTask ? "Change direction…" : agent.mode == .ask ? "Ask without sharing your screen…" : "What should I do?").foregroundColor(.cool.opacity(0.85)))
                .font(.system(size:15)).textFieldStyle(.plain).focused($editing)
                .accessibilityLabel("Instruction").onSubmit { editing = false; agent.submitDraft() }
            Button { agent.toggleMic() } label: {
                Image(systemName:agent.listening ? "waveform" : "mic.fill")
                    .symbolEffect(.variableColor.iterative, isActive:agent.listening)
                    .font(.system(size:16,weight:.medium)).frame(width:30,height:32)
                    .foregroundStyle(agent.listening ? Color.aqua : microphoneHover ? .white : Color.cool)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).onHover { microphoneHover = $0 }
                .accessibilityLabel(agent.listening ? "Mute microphone" : "Start listening")
                .help("Toggle voice  ⌘D")
            if agent.busy {
                Button { agent.stop() } label: {
                    Image(systemName:"stop.fill").font(.system(size:12))
                        .foregroundStyle(.white).frame(width:32,height:32)
                        .background(Color.red.opacity(0.85),in:Circle())
                }.buttonStyle(.plain).help("Stop  Esc twice").accessibilityLabel("Stop")
            }
            if !agent.busy || !agent.draft.clean.isEmpty {
                Button { editing = false; agent.submitDraft() } label: {
                    Image(systemName:"arrow.up").font(.system(size:17,weight:.bold))
                        .foregroundStyle(.white).frame(width:32,height:32)
                        .background(LinearGradient(colors:[Color(red:0.42,green:0.67,blue:1),.iris],startPoint:.topLeading,endPoint:.bottomTrailing),in:Circle())
                }.buttonStyle(.plain).disabled(agent.draft.clean.isEmpty).help("Send  ↩").accessibilityLabel("Send")
            }
        }.padding(8).background(Color.black.opacity(0.26),in:RoundedRectangle(cornerRadius:15))
            .overlay(RoundedRectangle(cornerRadius:15).strokeBorder(editing ? Color.aqua.opacity(0.46) : .white.opacity(0.09)))
    }
    private var result: some View {
        VStack(alignment:.leading,spacing:9) {
            if agent.listening {
                HStack(spacing:7) {
                    Circle().fill(Color.aqua).frame(width:7,height:7)
                    Text(agent.speech.isEmpty ? "Listening…" : agent.speech).lineLimit(3).foregroundStyle(Color.aqua)
                    Spacer()
                    if agent.shortcutWarning.isEmpty {
                        Text("\(agent.settings.shortcut.rawValue) to stop")
                            .font(.system(size:12,weight:.medium)).foregroundStyle(Color.cool).fixedSize()
                    }
                }
            }
            if !agent.status.isEmpty {
                HStack(spacing:9) {
                    if agent.proposal != nil { Image(systemName:"hand.raised.fill").foregroundStyle(.orange) }
                    else if agent.working { ProgressView().controlSize(.small) }
                    Text(agent.status).font(.system(size:13,weight:.medium)).lineLimit(2)
                    Spacer()
                    if agent.paused { SmallButton(title:"Resume",primary:true,icon:"play.fill",tap:agent.resume) }
                    else if agent.working && agent.proposal == nil {
                        Glyph(icon:"pause.fill",help:"Pause task",tap:agent.pause)
                    }
                }
            }
            if let a = agent.proposal {
                FittedText(value:a.description)
                HStack {
                    Text(a.label ?? "Check the target before continuing.").font(.system(size:12)).foregroundStyle(Color.cool).lineLimit(2)
                    Spacer()
                    SmallButton(title:"Cancel",tap:agent.stop)
                    SmallButton(title:"Allow once",primary:true,icon:"checkmark",tap:agent.approve)
                }
            }
            if !agent.problem.isEmpty {
                FittedText(value:agent.problem).foregroundStyle(Color(red:1,green:0.8,blue:0.62))
                HStack {
                    if config.provider == .chatGPT && agent.problem.contains("usage") {
                        Link("Manage usage",destination:PlanOAuth.manage).foregroundStyle(Color.aqua)
                    }
                    if agent.retryAvailable { SmallButton(title:"Retry",icon:"arrow.clockwise",tap:agent.retry) }
                    if agent.needsSetup { SmallButton(title:"Settings",primary:true,icon:"gearshape",tap:(agent.problem.contains("Accessibility") || agent.problem.contains("Recording") || agent.problem.contains("Privacy")) ? agent.openAccess : agent.openSettings) }
                    Spacer()
                }
            } else if !agent.answer.isEmpty {
                HStack(alignment:.top,spacing:5) {
                    FittedText(value:agent.answer,limit:170)
                    Glyph(icon:"doc.on.doc",help:"Copy answer") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(agent.answer,forType:.string)
                    }
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,10).padding(.vertical,4)
    }
    private var history: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment:.leading,spacing:10) {
                    if agent.entries.isEmpty { Text("Your session activity will appear here.").foregroundStyle(Color.cool) }
                    ForEach(agent.entries) { entry in
                        HStack(alignment:.top,spacing:10) {
                            Text(entry.role).foregroundStyle(entry.role == "You" ? Color.aqua : Color.cool)
                                .font(.system(size:11,weight:.semibold)).frame(width:58,alignment:.leading)
                            Text(entry.message).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                        }.id(entry.id)
                    }
                }.font(.system(size:13)).frame(maxWidth:.infinity,alignment:.leading).padding(12)
            }.frame(height:agent.entries.isEmpty ? 44 : 155)
                .background(.black.opacity(0.15),in:RoundedRectangle(cornerRadius:12))
                .onAppear { if let last = agent.entries.last { reader.scrollTo(last.id,anchor:.bottom) } }
                .onChange(of:agent.entries.last?.id) { _,id in if let id { reader.scrollTo(id,anchor:.bottom) } }
        }
    }
}
