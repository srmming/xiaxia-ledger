#if os(macOS)
import FinanceCore
import SwiftUI

// 设置里接正式账本的五页：AI 连接、管哪边、钱怎么进来、同步与币种、数据。
// 逻辑一律用旧界面已有的那一套（AIConnector / AISetup、打开生意模式、主币种、汇率、备份、删除数据），这里只是换成新样子。
// 试用数字（没接正式账本）时不走这里，还是原来那几页演示的样子。

extension V3State {
    /// 打开 / 关掉生意那一边（正式账本的「生意模式」）。生活那一边在正式账本里关不掉。
    @discardableResult
    func setBusiness(on: Bool) -> Bool {
        guard let model else { fail("这是试用数字"); return false }
        guard model.businessOn != on else { return true }
        do {
            let who = author
            try model.edit(quiet: true) { l in
                guard on else { return l.disableBusinessMode(author: who) }
                switch try l.enableBusinessMode(author: who) {
                case .enabled(let change): return change
                case .needsChoice: throw TrialError("账本里有好几个生意账本，先回旧界面选一个")
                }
            }
            refreshFromModel(); settleSide()
            say(on ? "好，两边都管" : "好，只管生活。生意的账还在")
            return true
        } catch let e as TrialError { fail(e.message) } catch { fail((error as? LocalizedError)?.errorDescription ?? "没改成，账本没动") }
        return false
    }

    /// 新界面第一次打开一本正式账本时做的一次性整理：每个目标各开一个自己的存钱罐，把已经存的钱挪进去（新界面的规矩是一个目标一个账户）。
    enum GoalMigration: Equatable { case notNeeded, done(Int), backupFailed, failed(String) }

    /// - 只在还有目标没有自己账户时才做；做完就没有这样的目标了，所以下次打开不会再做（跑第二次什么都不改）。
    /// - 做之前先把账本文件备份一份（账本旁边的「删除前备份」，和删除数据前的备份放一起，设置的「数据」页里能从它恢复）。没备份成就不做，账本不动。只在内存里的示例账本没有文件，不用备份。
    /// - 每一步都记进改动记录，带作者，能撤销（底下「撤销」一次全撤回去）。
    @discardableResult
    func migrateGoalAccountsIfNeeded(author who: String = "夏夏账本（升级到新界面）",
                                     backup: (URL) -> URL? = { try? LedgerBackup.make(of: $0, label: "目标各开一个账户之前") }) -> GoalMigration {
        guard let model, !model.ledger.goalsWithoutOwnAccount.isEmpty else { return .notNeeded }
        let n = model.ledger.goalsWithoutOwnAccount.count
        if let url = ledgerFileURL(model.store), FileManager.default.fileExists(atPath: url.path) {
            guard backup(url) != nil else {
                fail("没能先备份账本，目标的钱先不动。账本没改")
                return .backupFailed
            }
        }
        do {
            var records: [ChangeRecord] = []
            let day = bookToday
            try model.edit(quiet: true) { live in
                records = try live.giveEveryGoalItsOwnAccount(today: day, author: who)
                guard let last = records.last else { throw ManageError.nothingToChange }
                return last
            }
            refreshFromModel()
            noteRealUndo(records.map(\.id))
            sayDone("给 \(n) 个目标各开了一个存钱罐，已经存的钱挪进去了，总数没变。不想要点「撤销」")
            return .done(n)
        } catch {
            let why = (error as? LocalizedError)?.errorDescription ?? "没做成"
            fail("目标的钱没挪成：\(why)。账本没改")
            return .failed(why)
        }
    }

    /// 正式账本上要问的那一句「这家店那一笔，算不算某一类」。试用数字、没有可问的都是 nil。
    var placeQuestion: Ledger.PlaceQuestion? {
        guard let real, prefs.speak["拿不准的流水"] != false else { return nil }
        guard let q = real.placeQuestion(today: bookToday), book.entries.contains(where: { $0.id == q.transactionID }) else { return nil }
        return q
    }

    /// 回答那一句。好：这一笔和同一家店的都归进去，并记进账本「以后这家店都算这一类」。不是：记进账本，以后不再问这家店。
    @discardableResult
    func answerPlaceQuestion(_ q: Ledger.PlaceQuestion, yes: Bool) -> Bool {
        if yes {
            let emoji = book.categories.first { $0.name == q.category }?.emoji ?? LedgerBridge.icon(for: q.category)
            return change("归好了，以后「\(q.place)」都按\(q.category)", kind: .categorize) { try $0.recategorize(entry: q.transactionID, emoji: emoji, name: q.category, always: true) }
        }
        guard let model else { fail("这是试用数字"); return false }
        do {
            let who = author
            let place = model.ledger.transactions.first { $0.id == q.transactionID }?.description ?? q.place
            let change = try model.edit(quiet: true) { l in try l.skipPlaceQuestion(place, author: who) }
            refreshFromModel()
            noteRealUndo([change.id])
            sayDone("好，「\(q.place)」先留着，以后不问这家了")
            return true
        } catch { fail((error as? LocalizedError)?.errorDescription ?? "没记上，账本没动") }
        return false
    }

    /// 生活这边从流水里认出来、还没问过的固定开销（正式账本自己的认法，和旧界面趋势页是同一份）。
    var fixedGuesses: [Outlook.FixedGuess] {
        guard let real else { return [] }
        return Outlook.fixedGuesses(real, side: .life, today: bookToday)
    }

    /// 回答「这笔算固定的吗」：算 → 加成一条每月自动记的固定开销；不算 → 记进「不算」的名单，以后不再问。都能撤销。
    @discardableResult
    func answerFixedGuess(_ g: Outlook.FixedGuess, fixed: Bool) -> Bool {
        guard let model else { fail("这是试用数字"); return false }
        do {
            let who = author
            let book = g.bookID ?? model.ledger.books.first { !$0.isBusiness }?.id
            let change = try model.edit(quiet: true) { l in
                fixed ? try l.addFixedCost(name: g.name, amount: g.amount, day: g.day, accountID: g.accountID, category: g.category, bookID: book, today: self.bookToday, author: who)
                      : l.markNotFixed(g.key, name: g.name, author: who)
            }
            refreshFromModel()
            noteRealUndo([change.id])
            sayDone(fixed ? "好，「\(g.name)」算固定开销，以后每月 \(g.day) 号自动记" : "好，「\(g.name)」不算固定开销，以后不再问")
            return true
        } catch { fail((error as? LocalizedError)?.errorDescription ?? "没记成，账本没动") }
        return false
    }

    /// 换主币种（总数都换成它）。
    func setBaseCurrency(_ code: String) {
        guard let model else { return }
        do {
            let who = author
            try model.edit(quiet: true) { try $0.setBaseCurrency(code, author: who) }
            refreshFromModel()
            say("主币种改成\(Currencies.info(code).name)了")
            Task { @MainActor [weak self] in await model.refreshRatesIfNeeded(force: true); self?.refreshFromModel() }
        } catch { fail((error as? LocalizedError)?.errorDescription ?? "没改成，账本没动") }
    }

    /// 删掉全部数据：文件账本先自动留一份备份（旧界面同一套）。
    func wipeEverything() {
        guard let model, !model.isTryingDemo else { return }
        do {
            let backup = try model.wipe(.everything)
            refreshFromModel()
            say(backup == nil ? "已删除全部数据。示例账本没有备份" : "已删除全部数据。删之前的备份留好了")
        } catch { fail((error as? LocalizedError)?.errorDescription ?? "没删成，账本没动") }
    }

    func restoreBackup(_ item: LedgerBackup.Item) {
        guard let model else { return }
        do {
            let backup = try model.restore(item)
            refreshFromModel()
            say(backup == nil ? "已恢复成那份备份" : "已恢复成那份备份。恢复之前的样子也留了一份")
        } catch { fail((error as? LocalizedError)?.errorDescription ?? "没恢复成，账本没动") }
    }
}

// MARK: - AI 连接

struct V3RealAIPage: View {
    @Environment(V3State.self) private var state
    /// 点过「连接」以后重新看一遍状态。
    @State private var tick = 0
    @State private var seen: [String: Date] = [:]
    @State private var activity: [AIApp: MCPClientActivity] = [:]

    var body: some View {
        let model = state.model
        let connector = model?.aiConnector
        V3SetColumn {
            if state.showsMCPStatus { V3MCPStatusSection() }
            V3SetGroup(title: "聊天使用") {
                V3SetRow(title: state.chatProviderName, detail: state.selectedChatEngineAvailable ? "" : "连接不可用", line: false) {
                    Button("去聊天切换") { state.openChat() }.buttonStyle(.v3(.ghost, .small))
                }
            }
            V3SetGroup(title: "这台 Mac 上的 AI", note: "下方显示每个工具最近一次记录。某个会话报权限错误时，在那个会话确认工具权限并重连 xiaxia-ledger。") {
                if let connector {
                    ForEach(Array(AIApp.allCases.enumerated()), id: \.element) { i, app in
                        let installed = connector.isInstalled(app)
                        let configured = connector.isConnected(app)
                        let status = clientStatus(app, connector: connector)
                        let selected = state.chatChoices.engine?.app == app && state.selectedChatEngineAvailable
                        V3SetRow(title: app.name, sub: status.detail, detail: status.detail, line: i > 0) {
                            HStack(spacing: 8) {
                                if installed {
                                    if selected { V3Tag(text: "聊天使用", tone: .blue) }
                                    V3Tag(text: status.title, tone: status.level == .good ? .green : status.level == .problem ? .gold : .blue)
                                    Button(configured ? "重写配置" : "连接") { connect(app, connector) }
                                        .buttonStyle(.v3(configured ? .ghost : .primary, .small))
                                }
                            }
                        }
                    }
                } else {
                    V3SetRow(title: "找不到夏夏账本自带的记账工具", detail: "把夏夏账本放进「应用程序」再打开一次", line: false) { EmptyView() }
                }
            }
            .id(tick)
            V3SetGroup(title: "别的 AI", grow: true) {
                V3SetRow(title: "🔗 复制配置指令", sub: "复制一段话，粘给任何 AI，它会自己把夏夏账本配好", line: false) {
                    Button("复制") { state.copy(model?.aiSetupPrompt ?? V3State.configPrompt, say: "已复制，粘贴给你的 AI 就行") }.buttonStyle(.v3(.ghost, .small))
                }
                V3SetLink(title: "决策模型", sub: "夏夏自己拿主意、回答问题用的", value: state.hasOpenRouterKey ? "已填密钥" : "还没填") { state.openSettings(.decision) }
            }
        }
        .task(id: model?.ledgerFileURL) {
            guard model?.usesSampleData == false else {
                seen = [:]
                activity = [:]
                return
            }
            while !Task.isCancelled {
                state.refreshChatConnections()
                let lastSeen = AIConnections.load()
                if seen != lastSeen { seen = lastSeen }
                let latest = Dictionary(uniqueKeysWithValues: AIApp.allCases.compactMap { app in
                    MCPClientActivity.latest(for: app).map { (app, $0) }
                })
                if latest != activity { activity = latest }
                do { try await Task.sleep(for: .seconds(2)) }
                catch { return }
            }
        }
    }

    private func clientStatus(_ app: AIApp, connector: AIConnector) -> (title: String, detail: String, level: AIHealth.Level) {
        let configured = connector.health(app)
        switch configured.level {
        case .idle: return ("未配置", configured.title, .idle)
        case .problem: return ("配置有问题", configured.title, .problem)
        case .good, .waiting: break
        }
        guard let latest = activity[app] else {
            if let previous = AIConnections.lastSeen(for: app, in: seen) {
                let time = previous.formatted(date: .abbreviated, time: .shortened)
                return ("待验证", "检测到旧连接 · \(time) · 请在该工具试一次查账", .waiting)
            }
            return ("已配置", "等工具连接并调用账本", .waiting)
        }
        let time = latest.time.formatted(date: .abbreviated, time: .shortened)
        switch latest.outcome {
        case .handshake: return ("待验证", "握手 · \(time) · 等待首次调用", .waiting)
        case .succeeded: return ("最近成功", "账本调用成功 · \(time)", .good)
        case .failed: return ("调用失败", "账本调用失败 · \(time) · 在该会话查看错误", .problem)
        case .permissionDenied: return ("权限受限", "账本调用被拒绝 · \(time) · 在该会话确认权限后重连", .problem)
        }
    }

    private func connect(_ app: AIApp, _ connector: AIConnector) {
        do {
            try AISetup(connector: connector).connect(app)
            tick += 1
            state.refreshChatConnections()
            state.say("已配置 \(app.name)。\(app.afterConnect)。")
        } catch { state.fail((error as? LocalizedError)?.errorDescription ?? "没连上，它的设置没动") }
    }
}

// MARK: - 管哪边

struct V3RealSidesPage: View {
    @Environment(V3State.self) private var state
    var body: some View {
        let now = state.book.managedSides
        V3SetColumn {
            V3SetGroup(title: "管哪边", note: "生活和生意的钱分开算。先不管的那一边，账还在，只是先不显示。", grow: true) {
                ForEach(Array(ManagedSides.allCases.enumerated()), id: \.element) { i, m in
                    V3SetRow(title: m == .life ? "🏠 只管生活" : m == .biz ? "🏪 只管生意" : "🏠🏪 两边都管",
                             detail: m == .life ? state.book.lifeName : m == .biz ? (state.book.showBiz ? state.book.shopName : "开一家店、做副业的在这边") : "生活和生意都看", line: i > 0) {
                        if m == now { V3Tag(text: "现在是这个", tone: .green) }
                        else { Button("选这个") { state.setSides(life: m.showsLife, biz: m.showsBiz) }.buttonStyle(.v3(.ghost, .small)) }
                    }
                }
            }
        }
    }
}

// MARK: - 钱怎么进来

struct V3RealMoneyPage: View {
    @Environment(V3State.self) private var state
    var body: some View {
        let ledger = state.model?.ledger
        V3SetColumn {
            V3SetGroup(title: "在这里") {
                V3SetRow(title: "📄 银行流水（CSV）", detail: "拖进窗口交给夏夏，先数给你看，点了才导", line: false) {
                    Button("导入流水") { state.handToXia() }.buttonStyle(.v3(.primary, .small))
                }
                V3SetRow(title: "✍️ 记一笔", detail: "说一句或者自己填") { Button("记一笔") { state.showAdd = true }.buttonStyle(.v3(.ghost, .small)) }
                V3SetRow(title: "🔁 每月自动记的", detail: "\(ledger?.recurring.filter { !$0.paused }.count ?? 0) 条在记") { EmptyView() }
                V3SetRow(title: "📱 手机上记的", detail: (ledger?.pendingCaptures.count ?? 0) > 0 ? "还有 \(ledger?.pendingCaptures.count ?? 0) 条没入账" : "都入账了") { EmptyView() }
            }
            V3SetGroup(title: "交给你连着的 AI", note: "照片、PDF、Excel、别的记账软件导出的文件，这里读不了，AI 读得了：复制这段话发给它，再把文件给它。", grow: true) {
                ForEach(Array(ImportGuideCard.sources.enumerated()), id: \.element.id) { i, s in
                    V3SetRow(title: s.name, detail: s.formats, line: i > 0) {
                        Button("复制给 AI") { state.copy(s.prompt, say: "已复制，粘贴给你的 AI，再把文件给它") }.buttonStyle(.v3(.ghost, .small))
                    }
                }
            }
        }
    }
}

// MARK: - 同步与币种

struct V3RealSyncPage: View {
    @Environment(V3State.self) private var state
    @Environment(\.openURL) private var openURL
    @State private var pickingCurrency = false
    @State private var fetching = false

    var body: some View {
        if let model = state.model {
            let base = model.ledger.baseCurrency
            V3SetColumn {
                V3SetGroup(title: "账本") {
                    V3SetRow(title: "状态", line: false) {
                        Text(model.loadError == nil ? "● 账本已读到" : "● 账本没读成").font(V3.font(13, .bold)).foregroundStyle(model.loadError == nil ? V3.green : V3.red)
                    }
                    V3SetRow(title: "账本放在", detail: ledgerLocation(model.store)) { EmptyView() }
                    V3SetRow(title: "重新读取账本", detail: "另一台设备刚改过、这边没变时点一下") {
                        Button("重新读取") { model.refreshIfChanged(); state.refreshFromModel(); state.say("读好了，是最新的") }.buttonStyle(.v3(.ghost, .small))
                    }
                }
                V3SetGroup(title: "币种", note: "取汇率只下载欧洲央行的公开数据，不上传你的任何东西。") {
                    V3SetRow(title: "主币种", detail: "总览、小结里的总数都换成它", line: false) {
                        Button("\(Currencies.info(base).name) \(Currencies.info(base).symbol)  ›") { withAnimation(.snappy(duration: 0.15)) { pickingCurrency.toggle() } }
                            .buttonStyle(.v3(.ghost, .small))
                    }
                    if pickingCurrency {
                        // 换一个：点了就换（能撤销），随后去取一次汇率
                        FlowLayout(spacing: 6) {
                            ForEach(Currencies.all.filter { $0.code != base }, id: \.code) { c in
                                Button("\(c.name) \(c.symbol)") { pickingCurrency = false; state.setBaseCurrency(c.code) }.buttonStyle(.v3(.ghost, .small))
                            }
                        }
                        .padding(.vertical, 8)
                    }
                    V3SetRow(title: "汇率", detail: model.ratesStatus) {
                        Button(fetching ? "在取…" : "更新汇率") {
                            fetching = true
                            Task { @MainActor in
                                await model.refreshRatesIfNeeded(force: true)
                                state.refreshFromModel(); fetching = false
                            }
                        }
                        .buttonStyle(.v3(.ghost, .small)).disabled(fetching || model.ledger.foreignCurrencies.isEmpty)
                    }
                }
                V3SetGroup(title: "更新", grow: true) {
                    let available = AppUpdateSupport.state.available
                    let detail = available.map { "\(AppUpdateSupport.versionText) · \(tr("有新版本 \($0)"))" } ?? AppUpdateSupport.versionText
                    V3SetRow(title: "现在的版本", detail: detail, line: false) {
                        if AppUpdateSupport.isAvailable {
                            Button(available == nil ? tr("检查更新") : tr("现在更新")) { AppUpdateSupport.requestCheck() }
                                .buttonStyle(.v3(.ghost, .small))
                        }
                    }
                    V3SetLink(title: "更新日志", sub: "每一版改了什么（官网）") { openURL(Changelog.webURL) }
                }
            }
        }
    }
}

// MARK: - 数据

struct V3RealDataPage: View {
    @Environment(V3State.self) private var state
    @State private var pendingWipe: WipeConfirmation?
    @State private var typed = ""
    @State private var restoring: URL?

    var body: some View {
        ScrollView { content }
    }

    @ViewBuilder private var content: some View {
        if let model = state.model {
            let count = model.ledger.wipeCount(.everything)
            let backups = model.backups
            let wipeDetail = count.isEmpty ? "现在已经是空的了" : count.text
            V3SetColumn {
                V3SetGroup(title: "演示数据", note: "演示数据都是编的，随便点、随便改，不会进你自己的账本。") {
                    V3SetRow(title: model.isTryingDemo ? "正在看演示数据" : "看看有数据时的样子", detail: model.isTryingDemo ? "你自己的账本没动，好好地放着" : "", line: false) {
                        Button(model.isTryingDemo ? "退出演示" : "看看") {
                            pendingWipe = nil; restoring = nil
                            if model.isTryingDemo { model.exitDemo() } else { model.enterDemo() }
                            state.refreshFromModel()
                        }
                        .buttonStyle(.v3(.ghost, .small))
                    }
                }
                V3SetGroup(title: "删除数据") {
                    V3SetRow(title: "删掉全部数据", detail: model.canWipeData ? wipeDetail : model.wipeBackupNotice, line: false) {
                        if pendingWipe == nil {
                            Button("删除…") {
                                typed = ""
                                pendingWipe = WipeConfirmation(scope: .everything, name: "全部数据", ledger: model.ledger)
                            }
                            .buttonStyle(.v3(.danger, .small)).disabled(count.isEmpty || model.isTryingDemo || !model.canWipeData)
                        }
                    }
                    if let pendingWipe {
                        // 和旧界面一样问两遍：先说清会删什么，再让人打「删除」两个字
                        VStack(alignment: .leading, spacing: 8) {
                            Text("会删掉：\(pendingWipe.count.text)。\(model.wipeBackupNotice)真的要删，在这里打「删除」两个字。")
                                .font(V3.font(13, .semibold)).foregroundStyle(V3.ink).fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 8) {
                                TextField("删除", text: $typed).textFieldStyle(.roundedBorder).frame(width: 120)
                                Button("确认删除") {
                                    self.pendingWipe = nil
                                    guard pendingWipe.stillValid(in: model.ledger) else {
                                        state.fail("没有删：账本刚刚有变化，请重新看一眼再删")
                                        return
                                    }
                                    state.wipeEverything()
                                }
                                .buttonStyle(.v3(.danger, .small)).disabled(typed != "删除")
                                Button("不删了") { self.pendingWipe = nil }.buttonStyle(.v3(.ghost, .small))
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
                if model.ledgerFileURL != nil {
                    V3SetGroup(title: "从备份恢复", note: "删除或恢复前会备份现有账本文件，最多留 10 份。", grow: true) {
                        if backups.isEmpty {
                            V3SetRow(title: "还没有备份", line: false) { EmptyView() }
                        }
                        ForEach(Array(backups.enumerated()), id: \.element.url) { i, b in
                            V3SetRow(title: b.url.deletingPathExtension().lastPathComponent, detail: b.date.formatted(date: .abbreviated, time: .shortened), line: i > 0) {
                                if restoring == b.url {
                                    HStack(spacing: 6) {
                                        Button("确认恢复") { restoring = nil; state.restoreBackup(b) }.buttonStyle(.v3(.primary, .small))
                                        Button("算了") { restoring = nil }.buttonStyle(.v3(.ghost, .small))
                                    }
                                } else {
                                    Button("恢复") { restoring = b.url }.buttonStyle(.v3(.ghost, .small))
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
#endif
