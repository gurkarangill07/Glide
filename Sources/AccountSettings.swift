import SwiftUI

struct AccountSettings: View {
    @Binding var config: ModelConfig
    @Binding var busy: Bool
    @Binding var note: String
    @Binding var failed: Bool
    @Binding var job: Task<Void,Never>?
    @ObservedObject var agent: Session
    @ObservedObject var accounts: PlanAccounts = .shared
    @State private var models: [PlanModel] = []
    @State private var welcome = false
    @AppStorage("glide.chatgpt.welcome") private var shownWelcome = false
    private var selected: PlanProfile? { accounts.profile(config.accountID) }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            if !accounts.profiles.isEmpty {
                HStack(spacing:12) {
                    Text("Account").fontWeight(.medium).frame(width:94,alignment:.leading)
                    Picker("",selection:Binding(get:{config.accountID ?? ""},set:{ id in
                        select(id.isEmpty ? nil : id)
                        if selected?.enabled == true { refresh() }
                    })) {
                        ForEach(accounts.profiles) { account in
                            Text(account.label).tag(account.id)
                        }
                        Text("Add account…").tag("")
                    }.labelsHidden().frame(maxWidth:.infinity)
                    if selected?.credentials != nil { Button("Sign out",action:signOut) }
                }.disabled(busy)
            }
            if selected?.enabled == true {
                HStack {
                    Image(systemName:"checkmark.circle.fill").foregroundStyle(Color.mintDot)
                    Text("Using your ChatGPT plan").fontWeight(.semibold)
                    Spacer()
                    usage
                }
                HStack(spacing:12) {
                    Text("Model").fontWeight(.medium).frame(width:94,alignment:.leading)
                    if models.isEmpty {
                        Text(config.displayName ?? "Fetching available models…").lineLimit(1).foregroundStyle(Color.cool)
                        Spacer()
                    } else {
                        Picker("",selection:Binding(get:{config.model},set:{ id in
                            if let model = models.first(where:{$0.id == id}) { choose(model) }
                        })) {
                            ForEach(models) { model in Text(model.name).tag(model.id) }
                        }.labelsHidden().frame(maxWidth:.infinity)
                    }
                    Button("Refresh",action:refresh)
                }.disabled(busy)
                caption("Plan limits or eligible credits apply. Glide stops when access runs out. Switch providers manually in these settings.")
                HStack {
                    Button("Reconnect") { signIn() }
                    Button("Add account") { select(nil); signIn() }
                }.disabled(busy)
            } else {
                VStack(alignment:.leading,spacing:10) {
                    Text("Use your ChatGPT plan").font(.system(size:18,weight:.semibold))
                    caption("Sign in through your browser and allow Glide to use your plan. Eligible Plus and Pro accounts can use their included allowance or available credits.")
                    if selected?.credentials != nil {
                        Text("Connected, but plan usage is disabled.").font(.caption).foregroundStyle(.orange)
                    }
                    HStack {
                        Button(action:signIn) {
                            Text(selected?.credentials != nil ? "Enable ChatGPT plan usage" : "Continue with ChatGPT")
                                .font(.system(size:13,weight:.semibold)).foregroundStyle(Color.black)
                                .padding(.horizontal,18).frame(height:36).background(.white,in:Capsule())
                        }.buttonStyle(.plain).disabled(busy)
                        Spacer()
                        usage
                    }
                }.padding(16).frame(maxWidth:.infinity,alignment:.leading)
                    .background(Color.white.opacity(0.055),in:RoundedRectangle(cornerRadius:15))
            }
        }
        .onAppear {
            do {
                try accounts.load()
                if selected == nil, let p = accounts.profiles.first { select(p.id) }
                if selected?.enabled == true && !busy { refresh() }
            } catch { report(error) }
        }
        .alert("You’re using your ChatGPT plan",isPresented:$welcome) {
            Button("Got it") { shownWelcome = true }
        } message: {
            Text("Eligible requests use your ChatGPT plan or available credits. Manage usage in ChatGPT settings. Choose a model and click Save to use this account in Glide.")
        }
    }
    private var usage: some View {
        Link("Manage usage",destination:PlanOAuth.manage).foregroundStyle(Color.aqua).font(.system(size:12,weight:.medium))
    }
    private func caption(_ value:String) -> some View {
        Text(value).font(.system(size:12)).foregroundStyle(Color.cool).lineSpacing(2).fixedSize(horizontal:false,vertical:true)
    }
    private func select(_ id:String?) {
        models = []
        config.accountID = id
        config.model = ""
        config.displayName = nil
        note = ""
    }
    private func choose(_ model:PlanModel) {
        config.model = model.id
        config.displayName = model.name
        note = ""
    }
    private func catalog() async throws {
        let options = try await PlanAPI(config:config).catalog()
        try Task.checkCancellation()
        models = options
        if let first = PlanModel.preferred(options,current:config.model) { choose(first) }
    }
    private func refresh() {
        start("Loading your models…") { try await catalog() }
    }
    private func start(_ activity:String, _ run:@escaping @MainActor () async throws -> Void) {
        job?.cancel()
        busy = true
        note = activity
        failed = false
        job = Task { @MainActor in
            do { try await run() }
            catch { if !Task.isCancelled { report(error) } }
            if !Task.isCancelled { busy = false }
        }
    }
    private func report(_ error:Error) {
        failed = true
        note = error.localizedDescription
    }
    private func signIn() {
        let current = selected
        start("Finish signing in through your browser…") {
            let p = try await accounts.connect(current?.id,enable:current?.credentials != nil && current?.enabled == false)
            try Task.checkCancellation()
            NSApp.activate()
            select(p.id)
            guard p.enabled else { throw PlanAccounts.disabled }
            if !shownWelcome { welcome = true }
            note = "Loading your models…"
            try await catalog()
            note = "Connected. Choose Save to use this plan."
        }
    }
    private func signOut() {
        guard let id = selected?.id else { return }
        agent.reset()
        start("Signing out…") {
            let confirmed = try await accounts.signOut(id)
            if agent.settings.model.provider == .chatGPT && agent.settings.model.accountID == id {
                var cleared = agent.settings
                cleared.model.model = ""
                cleared.model.displayName = nil
                agent.apply(cleared)
            }
            select(id)
            failed = !confirmed
            note = confirmed ? "Signed out on this Mac." : "Signed out locally. Check ChatGPT settings to confirm revocation."
        }
    }
}
