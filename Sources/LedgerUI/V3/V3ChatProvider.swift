#if os(macOS)
import FinanceCore
import SwiftUI

struct V3ChatChoices: Codable {
    var engine: ChatEngine?
    var useBuiltIn = false
    var models: [String: String] = [:]
    var efforts: [String: ChatEffort] = [:]
}

extension V3State {
    private static let chatChoicesKey = "xiaxia.v3.chat.choices"

    func loadChatChoices() {
        guard model?.usesSampleData == false else {
            chatChoices = V3ChatChoices()
            connectedChatApps = []
            availableChatEngines = []
            return
        }
        let data = UserDefaults.standard.data(forKey: Self.chatChoicesKey)
        chatChoices = data.flatMap { try? JSONDecoder().decode(V3ChatChoices.self, from: $0) } ?? V3ChatChoices()
        refreshChatConnections()
    }

    func refreshChatConnections() {
        guard let model, !model.usesSampleData, let connector = model.aiConnector else { return }
        let apps = AIApp.allCases.filter { connector.isInstalled($0) && connector.isConnected($0) }
        let engines = ChatEngine.available().filter { apps.contains($0.app) }
        if apps != connectedChatApps { connectedChatApps = apps }
        if engines != availableChatEngines { availableChatEngines = engines }
    }

    private func saveChatChoices() {
        guard model?.usesSampleData == false, let data = try? JSONEncoder().encode(chatChoices) else { return }
        UserDefaults.standard.set(data, forKey: Self.chatChoicesKey)
    }

    /// 换 AI 不清对话：前面的话、等着补的那一笔、刚记的那一笔都留着。
    func chooseChatProvider(_ engine: ChatEngine?, builtIn: Bool = false) {
        chatChoices.engine = engine
        chatChoices.useBuiltIn = builtIn
        saveChatChoices()
    }

    func chooseChatModel(_ model: String?, for engine: ChatEngine) {
        chatChoices.models[engine.rawValue] = model
        saveChatChoices()
    }

    func chooseChatEffort(_ effort: ChatEffort?, for engine: ChatEngine) {
        chatChoices.efforts[engine.rawValue] = effort
        saveChatChoices()
    }

    var chatUsesBuiltIn: Bool { chatChoices.engine == nil && (chatChoices.useBuiltIn || !chatUsesOpenRouter) }
    var chatProviderName: String { chatChoices.engine?.app.name ?? (chatUsesBuiltIn ? "\(prefs.xiaName)内置" : "OpenRouter") }
    var selectedChatEngineAvailable: Bool {
        guard let engine = chatChoices.engine else { return true }
        return availableChatEngines.contains(engine)
    }

    /// 交给命令行 AI：带上等着补的那一笔。它要是通过 MCP 写了账，每一条改动回一张能撤销的卡。
    func answerWithCLI(_ question: String, engine: ChatEngine, history: [ChatMessage], sentAt: Date? = nil,
                       executable: String? = nil, fin: String? = BundledFin.path, workingDirectory: URL? = nil) async -> [ChatMessage] {
        let provider = engine.app.name
        guard let model, let pin = ChatLedgerPin(store: model.store),
              engine == .hermes || fin != nil, selectedChatEngineAvailable else {
            return [.init(mine: false, text: tr("打开「管理 AI 连接」检查 \(provider)，或者换个 AI 再发送。"), provider: provider, isError: true)]
        }
        let selectedModel = chatChoices.models[engine.rawValue] ?? (engine == .codex ? engine.defaultModel() : nil)
        let effort = chatChoices.efforts[engine.rawValue].flatMap { engine.efforts(model: selectedModel).contains($0) ? $0 : nil }
            ?? engine.configuredEffort()
        let reference = sentAt ?? chatNow
        let entrySide = chatEntrySide
        if engine == .hermes { model.refreshIfChanged(); refreshFromModel() }
        let priorChanges = Set(model.ledger.changes.map(\.id))
        let accountPrompt = ChatEntryFlow.cliAccountPrompt(question, book: book, side: entrySide, sentAt: reference, now: reference)
        if let accountPrompt, let draft = accountPrompt.pending?.draft, draft.accountIssue != nil {
            let now = chatNow
            useChatDay(now)
            if let step = ChatEntryFlow.cliAccountPrompt(question, book: book, side: entrySide, sentAt: reference, now: now),
               let reply = applyChatStep(step, now: now, language: draft.language) { return [reply] }
        }
        var prompt = ChatRunner.prompt(
            question: question, voice: model.ledger.profile.persona.instruction, aim: model.ledger.profile.aim,
            where: "\(side == .biz ? "生意" : "生活") · \(page.title)",
            history: history.filter { !$0.isError && !$0.text.isEmpty }.map { ($0.mine, $0.text) },
            memory: MemoryBrief(ledger: model.ledger).promptText, name: model.xiaName,
            callUser: model.ledger.profile.userCallName, now: AssistantContext.nowLine(reference), pendingEntry: chatPending?.summary, entrySide: chatEntrySide
        )
        if accountPrompt != nil {
            prompt += "\n\n如果这是一笔待入账的收支且只缺账户，问账户后在回复末尾单独加 \(ChatRunner.accountPromptMarker)。其它回答不加。"
        }
        let runID = UUID()
        let response = await ChatRunner.ask(engine, prompt: prompt, executable: executable, fin: fin,
                                            model: selectedModel, effort: effort,
                                            ledgerPath: pin.path, legacyLedgerPath: pin.legacyPath,
                                            userMessages: [question], runID: runID, workingDirectory: workingDirectory)
        model.refreshIfChanged()
        refreshFromModel()
        let cards = acceptCLIWrites(engine: engine, runID: runID, ledger: model.ledger, question: question, before: priorChanges)
        let runAuthor = ChatRunner.runAuthor(engine, runID: runID)
        let addedEntry = model.ledger.changes.contains {
            $0.author == runAuthor && $0.kind == .add && !$0.transactionIDs.isEmpty && !$0.undone
        }
        let now = chatNow
        useChatDay(now)
        if !addedEntry, let blocked = response.blockedDuplicate,
           let step = ChatEntryFlow.cliDuplicatePrompt(blocked, question: question, ledger: model.ledger,
                                                        book: book, side: entrySide, today: LocalDate(now)),
           let draft = step.pending?.draft, var card = applyChatStep(step, now: now, language: draft.language) {
            let day = QuickDate.label(daysAgo: draft.daysAgo, today: now, language: draft.language)
            let side = L10n.string(draft.phrase.shop ? "生意" : "生活", in: draft.language)
            let detail = "\(day) · \(side) · \(draft.phrase.name) \(draft.phrase.amount.formatted) · \(draft.account ?? "")"
            card.text += "\n" + detail
            return [card] + cards
        }
        let body = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let askedAccount = body.hasSuffix(ChatRunner.accountPromptMarker)
        let text = askedAccount
            ? String(body.dropLast(ChatRunner.accountPromptMarker.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            : response.text
        var reply = ChatMessage(mine: false, text: text, provider: provider, isError: response.isError)
        if !addedEntry, engine != .hermes || cards.isEmpty, !response.isError, askedAccount, accountPrompt != nil,
           let step = ChatEntryFlow.cliAccountPrompt(question, book: book, side: entrySide, sentAt: reference, now: now),
           let card = applyChatStep(step, now: now, language: step.pending?.draft.language ?? .zhHans) {
            if case .ask(let draft, _, _) = step, draft.accountIssue == nil, !text.isEmpty {
                reply.confirm = card.confirm
                reply.language = card.language
            } else {
                return [card] + cards
            }
        }
        return [reply] + cards
    }
}

struct V3ChatProviderBar: View {
    @Environment(V3State.self) private var state
    @State private var picking = false
    @State private var search = ""
    @State private var models: [ChatModel] = []
    @State private var defaultModel: String?
    @State private var efforts: [ChatEffort] = []
    @State private var defaultEffort: ChatEffort?

    private var engine: ChatEngine? { state.chatChoices.engine }
    private var selectedModel: String? { engine.flatMap { state.chatChoices.models[$0.rawValue] } }
    private var selectedEffort: ChatEffort? {
        engine.flatMap { state.chatChoices.efforts[$0.rawValue] }.flatMap { efforts.contains($0) ? $0 : nil }
    }

    private var modelLabel: String? {
        if let selectedModel { return models.first { $0.id == selectedModel }?.name ?? selectedModel }
        if let defaultModel { return models.first { $0.id == defaultModel }?.name ?? defaultModel }
        if engine != nil { return "CLI 默认" }
        return state.chatUsesBuiltIn ? nil : state.decisionPrefs.chatModel
    }

    private var effortLabel: String {
        if let selectedEffort { return "推理 · " + selectedEffort.title }
        if let defaultEffort { return "默认推理 · " + defaultEffort.title }
        return "默认推理"
    }

    var body: some View {
        HStack(spacing: 10) {
            Button {
                state.refreshChatConnections()
                refreshModels()
                search = ""
                picking.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: engine == nil ? "sparkles" : "terminal")
                    Text(state.chatProviderName).fixedSize()
                    if let modelLabel {
                        Text("·").accessibilityHidden(true)
                        Text(modelLabel).lineLimit(1).truncationMode(.middle)
                    }
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold))
                }
            }
            .buttonStyle(.v3(.ghost, .small))
            .accessibilityLabel("聊天 AI 和模型")
            .accessibilityValue([state.chatProviderName, modelLabel].compactMap { $0 }.joined(separator: "，"))
            .help("选择聊天使用的 AI 和模型")
            .popover(isPresented: $picking, arrowEdge: .top) { picker }
            if let engine, !efforts.isEmpty, state.selectedChatEngineAvailable {
                Menu {
                    Button {
                        state.chooseChatEffort(nil, for: engine)
                    } label: { option("跟随 CLI 默认", selected: selectedEffort == nil) }
                    ForEach(efforts, id: \.self) { effort in
                        Button {
                            state.chooseChatEffort(effort, for: engine)
                        } label: { option(effort.title, selected: selectedEffort == effort) }
                    }
                } label: {
                    Label(effortLabel, systemImage: "brain")
                        .font(V3.font(12, .bold)).foregroundStyle(V3.ink)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("推理强度")
                .accessibilityValue(effortLabel)
            }
            if !state.selectedChatEngineAvailable {
                Label("连接不可用", systemImage: "exclamationmark.circle")
                    .font(V3.font(12, .semibold)).foregroundStyle(V3.ink2).fixedSize()
            }
            Spacer(minLength: 0)
        }
        .disabled(state.chatWaitingOn != nil)
        .onAppear { refreshModels() }
        .onChange(of: state.chatChoices.engine) { _, _ in refreshModels() }
        .onChange(of: selectedModel) { _, _ in refreshModels() }
    }

    private var picker: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("聊天用哪个 AI").font(V3.font(16, .heavy)).foregroundStyle(V3.ink)
            ForEach(state.availableChatEngines, id: \.self) { item in
                Button {
                    state.chooseChatProvider(item)
                    search = ""
                } label: { optionRow(item.app.name, icon: "terminal", selected: engine == item) }
                .buttonStyle(.plain)
            }
            if state.chatUsesOpenRouter {
                Button {
                    state.chooseChatProvider(nil)
                    picking = false
                } label: { optionRow("OpenRouter", icon: "network", selected: engine == nil && !state.chatUsesBuiltIn) }
                .buttonStyle(.plain)
            }
            Button {
                state.chooseChatProvider(nil, builtIn: true)
                picking = false
            } label: { optionRow("\(state.prefs.xiaName)内置", icon: "sparkles", selected: state.chatUsesBuiltIn) }
            .buttonStyle(.plain)
            if let engine, state.selectedChatEngineAvailable, !models.isEmpty {
                Divider()
                Text("\(engine.app.name) 模型").font(V3.font(13, .heavy)).foregroundStyle(V3.ink)
                TextField("搜索模型", text: $search).textFieldStyle(.roundedBorder)
                Button {
                    state.chooseChatModel(nil, for: engine)
                    picking = false
                } label: { optionRow("跟随 CLI 默认", selected: selectedModel == nil) }
                .buttonStyle(.plain)
                let visible = models.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.id.localizedCaseInsensitiveContains(search) }
                if visible.isEmpty {
                    Text("没有匹配的模型").font(V3.font(12, .semibold)).foregroundStyle(V3.ink2)
                } else {
                    ScrollView {
                        VStack(spacing: 3) {
                            ForEach(visible) { model in
                                Button {
                                    state.chooseChatModel(model.id, for: engine)
                                    picking = false
                                } label: { optionRow(model.name, selected: model.id == selectedModel) }
                                .buttonStyle(.plain)
                                .help(model.note)
                            }
                        }
                    }
                    .frame(height: min(CGFloat(visible.count) * 30, 156))
                }
            }
            Divider()
            Button("管理 AI 连接") {
                picking = false
                state.go(.settings)
                state.openSettings(.ai)
            }
            .buttonStyle(.v3(.ghost, .small))
        }
        .padding(14)
        .frame(width: 310)
        .background(V3.bg)
    }

    private func option(_ name: String, selected: Bool) -> some View {
        HStack {
            Text(name)
            if selected { Image(systemName: "checkmark") }
        }
    }

    private func optionRow(_ name: String, icon: String? = nil, selected: Bool) -> some View {
        HStack(spacing: 8) {
            if let icon { Image(systemName: icon).frame(width: 16) }
            Text(name).lineLimit(1)
            Spacer()
            if selected { Image(systemName: "checkmark") }
        }
        .font(V3.font(13, .semibold)).foregroundStyle(V3.ink)
        .padding(.horizontal, 8).frame(height: 26)
        .background(selected ? V3.soft : .clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func refreshModels() {
        models = engine?.models(includeCatalog: true) ?? []
        defaultModel = engine?.defaultModel()
        let supported = engine?.efforts(model: selectedModel) ?? []
        efforts = supported
        defaultEffort = engine?.configuredEffort().flatMap { supported.contains($0) ? $0 : nil }
    }
}
#endif
