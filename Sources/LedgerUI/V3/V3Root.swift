#if os(macOS)
import AppKit
import FinanceCore
import SwiftUI

/// 界面 v3 开发版的开关：启动参数带 `-XiaxiaV3 1`。只用编的示例数字，不打开任何账本文件。
/// `-XiaxiaV3Page overview / goals / wealth / ob1…ob5` 直接打开某一页（截图用）。
public enum V3Launch {
    public static var enabled: Bool {
        // 「夏夏账本 v3 试用.app」：包里写了 XiaxiaV3，双击就是 v3，不用带参数。
        if Bundle.main.object(forInfoDictionaryKey: "XiaxiaV3") as? Bool == true { return true }
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-XiaxiaV3") else { return false }
        return i + 1 >= args.count || args[i + 1] != "0"
    }
    /// 0.3.0 起默认使用新界面。切换界面由 XiaxiaScene 的共享状态处理。
    public static let newLookKey = LedgerInterface.preferenceKey
    public static var newLook: Bool { newLook(args: ProcessInfo.processInfo.arguments, defaults: .standard) }
    /// 先看启动参数，再看偏好里存的，都没有就是新界面。
    public static func newLook(args: [String], defaults: UserDefaults) -> Bool {
        LedgerInterface.launchChoice(args) ?? LedgerInterface.savedChoice(defaults)
    }
    /// 内容铺到标题栏下面（V3Scene 用）。这时每页顶上要多留一点地方给三个圆点。
    nonisolated(unsafe) static var overTitleBar = false
    /// 截图用：数字不做滚动，直接显示。
    static let still = ProcessInfo.processInfo.arguments.contains("-XiaxiaV3Still")
    static func value(_ key: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: key), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
    @MainActor static func apply(to state: V3State) {
        // `-XiaxiaV3Data empty`：从一本空账本开始，看每页没数据时的样子。
        if value("-XiaxiaV3Data") == "empty" { state.patch { $0.wipe() } }
        if ProcessInfo.processInfo.arguments.contains("-XiaxiaV3FakeUpdate") { state.updateVersion = "0.3.1" }
        if let f = value("-XiaxiaV3State") { state.forced = V3State.Forced(rawValue: f) }
        guard let p = value("-XiaxiaV3Page") else { return }
        if p.hasPrefix("ob"), let n = Int(p.dropFirst(2)), (1...5).contains(n) {
            state.onboardingStep = n - 1
        } else if ["smallerstep", "letter"].contains(p) {
            state.onboardingStep = nil
            state.wish = "三年后不用为钱发愁"
            state.ai = "Claude"
            if p == "smallerstep" { state.page = .goals; state.moment = .smallerStep }
            if p == "letter" {
                state.page = .goals
                state.patch {
                    $0.journey.resisted = 14
                    $0.journey.monthlyPlan = Money(cents: 100_00)
                    _ = $0.journey.deposit($0.journey.remainingToNext)
                }
                if let st = state.book.journey.stations.first(where: { $0.target == Money(cents: 700_00) }) {
                    let l = state.arrivalLetter(for: st)
                    state.patch { $0.letters.append(l) }
                    state.moment = .letter(l)
                }
            }
        } else if ["log", "add", "ask", "askfrom"].contains(p) || p.hasPrefix("sheet-") || p.hasPrefix("set-") {
            state.onboardingStep = nil
            state.wish = "三年后不用为钱发愁"
            state.ai = "Claude"
            if p == "log" { state.page = .settings; state.showLog = true }
            if p == "add" { state.showAdd = true }
            V3Sheet.fromLaunch(p, state)
            if p.hasPrefix("set-"), let sub = V3State.SettingsSub(rawValue: String(p.dropFirst(4))) { state.page = .settings; state.settingsSub = sub }
            if p == "ask" { state.page = .overview; state.chatOpen = true }
            if p == "askfrom" { state.page = .overview; state.sayPopsToday = 0 }
        } else if let page = V3State.Page(rawValue: p) {
            state.wish = "三年后不用为钱发愁"
            state.ai = "Claude"
            state.onboardingStep = nil
            state.page = page
            state.side = V3State.Page.biz.contains(page) ? .biz : .life
        }
    }
}

/// 开发版自己的窗口：没有标题栏那一条，红黄绿三个点直接压在内容上（和设计稿一样）。
public struct V3Scene: Scene {
    public init() {
        V3Prefs.loadAppLanguage()
        V3Launch.overTitleBar = true
    }
    public var body: some Scene {
        Window("夏夏账本 v3 试用", id: "main") {
            // 系统会给三个圆点那一条另算 28 点高，所以这里写 584，整个窗口最小正好 1000×612。
            V3RootView().frame(minWidth: 1000, minHeight: 584)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 800)
    }
}

public struct V3RootView: View {
    @State private var state: V3State
    private var model: LedgerModel?

    /// 用 app 里那本正式账本打开新界面（旧界面用的同一个模型：存盘、同步都是它的）。
    public init(model: LedgerModel) {
        let s = V3State(model: model)
        // 截图用：`-XiaxiaV3Page goals` 直接打开某一页（只认页面名，别的开关在正式账本上不管）
        if let p = V3Launch.value("-XiaxiaV3Page"), let page = V3State.Page(rawValue: p) {
            s.page = page
            if page != .settings { s.side = V3State.Page.biz.contains(page) ? .biz : .life }
        }
        s.lockIfNeeded(.launch)
        _state = State(initialValue: s)
        self.model = model
    }

    public init() {
        // `-XiaxiaV3Ledger demo`：不看编的那套试用数字，改看「示例正式账本」（DemoData，内存里现造的）整理出来的数。只读，不打开任何账本文件。
        let args = ProcessInfo.processInfo.arguments
        let useDemoLedger = args.firstIndex(of: "-XiaxiaV3Ledger").map { $0 + 1 < args.count && args[$0 + 1] == "demo" } ?? false
        // 能写：记一笔、改、删、撤销写进这份内存里的示例正式账本（不存盘，关掉就没了）
        // 示例正式账本先做一次「每个目标各开一个存钱罐」的迁移（内存里的这一份，不存盘）
        var demoLedger = DemoData.make()
        if useDemoLedger { _ = try? demoLedger.giveEveryGoalItsOwnAccount(author: "迁移") }
        let s = useDemoLedger ? V3State(snapshotOf: demoLedger, writable: true) : V3State()
        V3Launch.apply(to: s)
        s.lockIfNeeded(.launch)
        _state = State(initialValue: s)
    }

    public var body: some View {
        GeometryReader { g in
            // 窗口比设计稿（1280×800）小就整体等比缩小，所以最小窗口（1000×612）也一屏看完；比它大就把多出来的地方分给内容。
            let s = min(g.size.width / V3.design.width, g.size.height / V3.design.height, 1)
            let canvas = CGSize(width: g.size.width / max(s, 0.01), height: g.size.height / max(s, 0.01))
            ZStack {
                // 锁着的时候只画锁屏，后面的页面、小窗、消息卡都不画
                if state.locked {
                    V3LockScreen()
                } else if state.onboardingStep != nil {
                    V3Onboarding().environment(\.v3InlineXia, true).transition(.opacity)
                } else {
                    V3Shell().transition(.opacity)
                }
                if !state.locked { V3MomentLayer().environment(\.v3InlineXia, true) }
            }
            .frame(width: canvas.width, height: canvas.height)
            .overlay(alignment: .bottom) { if !state.locked { V3ToastHost() } }
            .scaleEffect(s, anchor: .topLeading)
            .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
        }
        .background(V3.bg)
        .ignoresSafeArea(.container, edges: V3Launch.overTitleBar ? .all : [])
        .modifier(V3LockWatcher())
        .task(id: model?.ledgerFileURL) { await state.monitorMCP() }
        .task {
            // 接着正式账本、没上锁：第一次打开时把「每个目标各开一个存钱罐」做掉（先备份，能撤销；做过了就什么都不干）
            if model != nil, !state.locked, NSClassFromString("XCTestCase") == nil { state.migrateGoalAccountsIfNeeded() }
            // 给官网截图时（app 自己把窗口画成图）：不留那条提示
            if ProcessInfo.processInfo.arguments.contains("-XiaxiaSnapshot") { state.toast = nil }
            state.startDailyReminder()
        }
        // 正式账本在别处变了（AI、命令行、手机）：界面上的数跟着重新算
        .onChange(of: model?.ledger) { _, _ in state.refreshFromModel() }
        .onChange(of: model?.usesSampleData) { _, _ in state.loadChatChoices() }
        .onChange(of: model?.showPrivate) { _, _ in state.refreshFromModel() }
        .onChange(of: model?.focusSearch) { _, value in
            guard value == true, !state.locked else { return }
            if state.side == .biz {
                state.showFullShopLedger = true
                state.go(.shopFlow)
            } else if state.page != .transactions {
                state.go(.transactions)
            }
        }
        .modifier(V3BookToolPresenter(model: model))
        .environment(state)
        .preferredColorScheme(.light)
        .background(V3WindowSetup())
        .foregroundStyle(V3.ink)
    }
}

/// 窗口：内容铺到标题栏下面，红黄绿三个点留在左上角（和设计稿一样）。
private struct V3WindowSetup: NSViewRepresentable {
    final class Probe: NSView {
        private struct Appearance {
            let fullSizeContent: Bool
            let titlebarTransparent: Bool
            let titleVisibility: NSWindow.TitleVisibility
            let separator: NSTitlebarSeparatorStyle
            let toolbar: NSToolbar?
            let movableByBackground: Bool
            let background: NSColor
            let minSize: NSSize

            init(window: NSWindow) {
                fullSizeContent = window.styleMask.contains(.fullSizeContentView)
                titlebarTransparent = window.titlebarAppearsTransparent
                titleVisibility = window.titleVisibility
                separator = window.titlebarSeparatorStyle
                toolbar = window.toolbar
                movableByBackground = window.isMovableByWindowBackground
                background = window.backgroundColor
                minSize = window.minSize
            }

            func restore(in window: NSWindow) {
                if fullSizeContent { window.styleMask.insert(.fullSizeContentView) }
                window.titlebarAppearsTransparent = titlebarTransparent
                window.titleVisibility = titleVisibility
                window.titlebarSeparatorStyle = separator
                if window.toolbar == nil { window.toolbar = toolbar }
                window.isMovableByWindowBackground = movableByBackground
                window.backgroundColor = background
                window.minSize = minSize
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if let window, window !== newWindow {
                if let token { NotificationCenter.default.removeObserver(token); self.token = nil }
                originalWindowAppearance?.restore(in: window)
                originalWindowAppearance = nil
                for view in hiddenTitlebarViews.allObjects { view.isHidden = false }
                hiddenTitlebarViews.removeAllObjects()
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            if originalWindowAppearance == nil { originalWindowAppearance = Appearance(window: window) }
            // SwiftUI 自己也会设一遍窗口，所以晚一点再设，并多设两次。
            for delay in [0.0, 0.2, 0.8] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.setUp() }
            }
            if token == nil {
                token = NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.setUp() }
                }
            }
        }
        private var token: NSObjectProtocol?
        private var originalWindowAppearance: Appearance?
        private let hiddenTitlebarViews = NSHashTable<NSView>.weakObjects()
        private var sized = false
        private func setUp() {
            guard let w = window else { return }
            if !V3Launch.overTitleBar, w.styleMask.contains(.fullSizeContentView) { w.styleMask.remove(.fullSizeContentView) }
            if !w.titlebarAppearsTransparent { w.titlebarAppearsTransparent = true }
            if w.titleVisibility != .hidden { w.titleVisibility = .hidden }
            if w.titlebarSeparatorStyle != .none { w.titlebarSeparatorStyle = .none }
            if w.toolbar != nil { w.toolbar = nil }
            // 有的系统版本设了透明还留着一条灰底：直接把标题栏的底藏起来（三个圆点还在）。
            func hideBackground(_ v: NSView, _ depth: Int) {
                let name = String(describing: type(of: v))
                if name.contains("TitlebarBackground") || name.contains("TitlebarDecoration") || (name == "NSView" && depth == 2) {
                    if !v.isHidden {
                        hiddenTitlebarViews.add(v)
                        v.isHidden = true
                    }
                    return
                }
                if depth < 3 { v.subviews.forEach { hideBackground($0, depth + 1) } }
            }
            if !V3Launch.overTitleBar {
                w.contentView?.superview?.subviews.filter { String(describing: type(of: $0)).contains("Titlebar") }.forEach { hideBackground($0, 0) }
            }
            w.isMovableByWindowBackground = true
            w.backgroundColor = NSColor(srgbRed: 0.863, green: 0.902, blue: 1, alpha: 1)
            w.minSize = NSSize(width: 1000, height: 612)
            // -XiaxiaWindowSize 1000x612：窗口内容改成这么大（检查最小窗口用）。
            if !sized, let v = V3Launch.value("-XiaxiaWindowSize") {
                sized = true
                let parts = v.split(separator: "x").compactMap { Double($0) }
                if parts.count == 2 {
                    // 整个窗口（连三个圆点那一条）就是这么大
                    var f = w.frame
                    f.origin.y += f.height - parts[1]
                    f.size = NSSize(width: parts[0], height: parts[1])
                    w.setFrame(f, display: true)
                }
            }
        }
    }
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ nsView: Probe, context: Context) {}
}

// MARK: - 底部提示（带撤销）

private struct V3ToastHost: View {
    @Environment(V3State.self) private var state
    var body: some View {
        ZStack {
            if let t = state.toast {
                HStack(spacing: 14) {
                    Text(t.text).font(V3.font(14, .bold)).foregroundStyle(.white).lineLimit(1)
                    if t.canUndo {
                        Button("撤销") { state.undo() }
                            .buttonStyle(.plain).font(V3.font(14, .heavy)).foregroundStyle(V3.hex(0xFFD778))
                            .accessibilityLabel("撤销刚才这一步")
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 10)
                .background(Capsule().fill(V3.ink).shadow(color: V3.ink.opacity(0.25), radius: 10, y: 4))
                .id(t.id)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityAddTraits(.isStaticText)
            }
        }
        .padding(.bottom, 26)
    }
}

// MARK: - 外壳：左边栏 + 顶栏 + 页面

struct V3Shell: View {
    @Environment(V3State.self) private var state

    var body: some View {
        HStack(spacing: 0) {
            V3Sidebar()
            VStack(alignment: .leading, spacing: 16) {
                V3TopBar()
                pageBody.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .id(state.page)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 10)), removal: .opacity))
            }
            .padding(.init(top: V3Launch.overTitleBar ? 22 : 14, leading: 30, bottom: 26, trailing: 30))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(V3.bg)
            // 夏夏的消息和整页对话：盖在主区域上，左边栏一直留着
            .overlayPreferenceValue(V3SayKey.self) { saying in V3XiaLayer(saying: saying) }
            .clipped()
        }
        .overlay { if state.showAdd { V3AddSheet().environment(\.v3InlineXia, true).transition(.opacity) } }
        .overlay { if let sheet = state.sheet { V3SheetHost(sheet: sheet).environment(\.v3InlineXia, true).transition(.opacity) } }
        // 把文件拖到任何一页：都是交给夏夏（出图、跑测试时不挂这个，离屏画不出来）
        .modifier(V3FileDrop())
        .sheet(isPresented: Bindable(state).showAddAccount) { V3AddAccountSheet().environment(state).environment(\.v3InlineXia, true) }
    }

    @ViewBuilder private var pageBody: some View {
        if state.forced == .loading { V3LoadingPage() }
        else if state.forced == .error { V3ErrorPage() }
        else if state.isEmpty(state.page) { V3EmptyPage(page: state.page) }
        else { pageData }
    }

    @ViewBuilder private var pageData: some View {
        switch state.page {
        case .overview: V3OverviewPage()
        case .goals: V3GoalsPage()
        case .wealth: V3WealthPage()
        case .spending: V3SpendingPage()
        case .trends:
            if state.isThisMonth { V3TrendsPage() } else {
                let d = state.monthData
                V3PastMonthPage(title: "\(state.monthLabel)花掉", amount: d.spentTotal,
                                facts: [("固定要付的", d.fixed.v3), ("平时花的", d.spent.v3), ("月底净剩", d.net.v3)], weekly: d.weekly)
            }
        case .transactions:
            if let model = state.model { V3LedgerTransactions(model: model) }
            else { V3TransactionsPage() }
        case .subscriptions: V3SubscriptionsPage()
        case .debts: V3DebtsPage()
        case .monthly: V3MonthlyPage()
        case .settings: V3SettingsPage()
        case .bizHome:
            if state.isThisMonth { V3BizHomePage() } else {
                let d = state.monthData
                V3PastMonthPage(title: "\(state.monthLabel) · 收的减花的", amount: d.shopIn - d.shopOut, teal: true, facts: [("收了", d.shopIn.v3), ("花了", d.shopOut.v3)])
            }
        case .sales:
            if state.isThisMonth { V3SalesPage() } else {
                let d = state.monthData
                V3PastMonthPage(title: "\(state.monthLabel)店里收了", amount: d.shopIn, teal: true, facts: [("花了", d.shopOut.v3), ("收的减花的", (d.shopIn - d.shopOut).v3)])
            }
        case .shopFlow: V3ShopFlowPage()
        case .shopWealth: V3ShopWealthPage()
        case .fixed: V3FixedPage()
        case .payback: V3PaybackPage()
        case .stock: V3StockPage()
        case .checkup: V3CheckupPage()
        case .bizDebts: V3BizDebtsPage()
        }
    }
}

private struct V3Sidebar: View {
    @Environment(V3State.self) private var state

    var body: some View {
        let biz = state.side == .biz
        VStack(alignment: .leading, spacing: 4) {
            if state.mode == .both {
                sideSwitch.padding(.bottom, 14)
            }
            // 天天看的 → 管钱的地方 → 回头看的；组之间一条细线。⌘1…⌘9 跟着这个顺序。
            let groups = V3State.Page.groups(state.side)
            let flat = groups.flatMap { $0 }
            ForEach(Array(groups.enumerated()), id: \.offset) { g, pages in
                if g > 0 { Rectangle().fill(V3.ink.opacity(0.1)).frame(height: 1).padding(.horizontal, 12).padding(.vertical, 5) }
                ForEach(pages, id: \.self) { p in
                    if let i = flat.firstIndex(of: p), i < 9, !state.showAdd, state.sheet == nil { navItem(p).keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command) } else { navItem(p) }
                }
            }
            if !biz, state.model != nil {
                Button { state.bookTool = .reimbursements } label: {
                    Label("报销", systemImage: "doc.text").font(V3.font(13, .semibold))
                        .foregroundStyle(V3.ink).padding(.horizontal, 12).frame(height: 29)
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(V3SinkStyle(depth: 1))
            }
            Spacer(minLength: 8)
            navItem(.settings).keyboardShortcut(",", modifiers: .command).padding(.bottom, 6)
            goalCard
        }
        .padding(.init(top: V3Launch.overTitleBar ? 54 : 26, leading: 16, bottom: 16, trailing: 16))
        .frame(width: 232).frame(maxHeight: .infinity, alignment: .top)
        .background(biz ? V3.hex(0xDCEFF3) : V3.side)
    }

    private var sideSwitch: some View {
        HStack(spacing: 0) {
            seg("生活", .life)
            seg("生意", .biz)
        }
        .padding(3).background(Capsule().fill(V3.hex(0xD5DFFB)))
        .accessibilityElement(children: .contain).accessibilityLabel("看哪边")
    }

    private func seg(_ title: String, _ s: V3State.Side) -> some View {
        let on = state.side == s
        return Button { state.switchSide(s) } label: {
            Text(title).font(V3.font(13, .bold)).foregroundStyle(on ? .white : V3.ink2)
                .frame(maxWidth: .infinity).padding(.vertical, 7)
                .background {
                    if on { Capsule().fill(s == .biz ? V3.teal : V3.navy).background(Capsule().fill(V3.ink).offset(y: 2)) }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(V3SinkStyle(depth: 2))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func navItem(_ p: V3State.Page) -> some View {
        let on = state.page == p && !state.chatOpen
        return Button { state.go(p) } label: {
            V3NavRow(on: on) {
            HStack(spacing: 10) {
                Image(systemName: p.symbol).font(.system(size: 14, weight: .semibold)).frame(width: 18)
                Text(p.title).font(V3.font(14.5, .semibold))
                Spacer(minLength: 0)
            }
            .foregroundStyle(on ? (state.side == .biz ? V3.teal : V3.navy) : V3.ink2)
            .padding(.horizontal, 12).padding(.vertical, 8)
            }
        }
        .buttonStyle(V3PlainSink())
        .accessibilityAddTraits(on ? .isSelected : [])
        .help(p.title)
    }

    /// 左边栏最下面：AI 连着没有、今天改了几次。（目标那张卡总览里已经有了，这里不再放一遍，ming 2026-11-28。）
    private var goalCard: some View {
        return VStack(spacing: 8) {
            // 卡片上面放一行「夏夏」会话，像聊天软件的列表那样（ming 2026-11-28）。
            V3SidebarXia()
            statusCard
        }
    }

    private var statusCard: some View {
        let status = aiSidebarStatus
        return VStack(spacing: 0) {
            if let version = state.sidebarUpdateVersion {
                statusRow(symbol: "arrow.down.circle.fill", title: tr("有新版本 \(version)"),
                          help: tr("看新版改了什么，点「安装更新」"), tint: state.side == .biz ? V3.teal : V3.navy) {
                    state.openSidebarUpdate()
                }
                .accessibilityIdentifier("sidebar.update")
                V3Divider()
            }
            statusRow(dot: status.tint, title: status.title, help: status.help) {
                state.page = .settings; state.openSettings(.ai)
            }
            V3Divider()
            if state.showsMCPStatus {
                statusRow(dot: state.mcpStatusTint, title: state.mcpStatusTitle, help: state.mcpStatusDetail) {
                    state.go(.settings)
                    state.openSettings(.ai)
                }
                .accessibilityIdentifier("sidebar.mcp")
                V3Divider()
            }
            TimelineView(.everyMinute) { clock in
                statusRow(symbol: "clock.arrow.circlepath", title: "今天改了 \(state.todayChangeCount(at: clock.date)) 次", help: "改动记录：谁改的，什么时候改的") {
                    withAnimation(.snappy(duration: 0.2)) { state.page = .settings; state.settingsSub = nil; state.showLog = true }
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white))
    }

    private var aiSidebarStatus: (title: String, help: String, tint: Color) {
        let linked = state.connectedChatApps.map(\.name)
        let help = linked.isEmpty ? "管理 AI 连接" : linked.joined(separator: "、")
        if let engine = state.chatChoices.engine {
            return state.selectedChatEngineAvailable
                ? ("聊天 · \(engine.app.name)", help, V3.green)
                : ("\(engine.app.name) 不可用", "管理 AI 连接", V3.dash)
        }
        if !state.chatUsesBuiltIn { return ("聊天 · OpenRouter", help, V3.green) }
        if linked.count == 1 { return ("\(linked[0]) 已配置", help, V3.green) }
        if linked.count > 1 { return ("\(linked.count) 个 AI 已配置", help, V3.green) }
        if state.real == nil, let ai = state.ai, ai != "夏夏自带的" { return ("\(ai) 连着", help, V3.green) }
        return ("还没连 AI", help, V3.dash)
    }

    private func statusRow(dot: Color? = nil, symbol: String = "", title: String, help: String,
                           tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let dot { Circle().fill(dot).frame(width: 9, height: 9).frame(width: 16) }
                else { Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(tint ?? V3.ink2).frame(width: 16) }
                Text(title).font(V3.font(13, .bold)).foregroundStyle(tint ?? V3.ink).lineLimit(1).contentTransition(.numericText())
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(V3.ink2)
            }
            .padding(.vertical, 9).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
    }

    private func strip(_ m: Money) -> String { m.v3Short.replacingOccurrences(of: "\u{00A0}€", with: "") }
}

/// 左边栏底部的「夏夏」：像聊天软件里的一行会话（ming 2026-11-28）。左边头像，右边上面名字和时间，下面是她最后一句话；点了打开整页聊天。
/// 头像只在这一处引用（`V3SidebarXia.asset`），以后角色定了新样子，换这一个名字就行。
private struct V3SidebarXia: View {
    static let asset = "head-happy"
    @Environment(V3State.self) private var state
    @State private var hover = false

    static func time(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
        if cal.isDateInYesterday(d) { return "昨天" }
        return d.formatted(.dateTime.month().day())
    }

    var body: some View {
        let unread = state.sayUnreadID != nil || state.sayCardID != nil
        Button { state.openChat() } label: {
            HStack(spacing: 10) {
                if state.prefs.showXia {
                    V3.image(Self.asset).resizable().scaledToFill().frame(width: 34, height: 30).offset(y: 2)
                        .frame(width: 40, height: 40)
                        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(V3.soft))
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(state.prefs.xiaName).font(V3.font(14, .heavy)).foregroundStyle(V3.ink).lineLimit(1)
                        Spacer(minLength: 2)
                        if let said = state.lastSaid { Text(Self.time(said.at)).font(V3.font(11, .regular)).foregroundStyle(V3.ink2) }
                    }
                    HStack(spacing: 4) {
                        Text(state.lastSaid?.text ?? "有事问我").font(V3.font(12, unread ? .semibold : .regular))
                            .foregroundStyle(unread ? V3.ink : V3.ink2).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 2)
                        if unread {
                            Text("1").font(V3.font(10, .heavy)).foregroundStyle(.white).frame(width: 16, height: 16).background(Circle().fill(V3.red))
                                .accessibilityLabel("有一句没看")
                        }
                    }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(hover ? V3.hex(0xF7F9FF) : .white))
            .contentShape(Rectangle())
        }
        .buttonStyle(V3SinkStyle(depth: 2))
        .onHover { hover = $0 }
        .help("问\(state.prefs.xiaName)（⌘K）")
        .accessibilityLabel("\(state.prefs.xiaName)：\(state.lastSaid?.text ?? "有事问我")。点一下和她聊")
    }
}

/// 左边栏的一行：选中是白底，鼠标移上去是半透明白底。
private struct V3NavRow<Content: View>: View {
    let on: Bool
    @ViewBuilder var content: Content
    @State private var hover = false
    var body: some View {
        content
            .background {
                let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
                if on { shape.fill(.white).shadow(color: V3.navy.opacity(0.08), radius: 4, y: 2) }
                else if hover { shape.fill(.white.opacity(0.55)) }
            }
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .animation(.easeOut(duration: 0.12), value: hover)
    }
}

private struct V3PlainSink: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.offset(y: configuration.isPressed ? 1 : 0).animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

private struct V3TopBar: View {
    @Environment(V3State.self) private var state

    var body: some View {
        HStack(spacing: 14) {
            if state.page == .settings, state.settingsSub != nil || state.showLog {
                Button { withAnimation(.snappy(duration: 0.2)) { state.settingsSub = nil; state.showLog = false } } label: { Label("设置", systemImage: "chevron.left") }
                    .buttonStyle(.v3(.ghost, .small)).help("回到设置")
            }
            Text(title).font(V3.font(26, .heavy)).foregroundStyle(V3.ink).lineLimit(1).fixedSize()
            // 每月小结不放月份切换（标题已经写了是哪个月；要看别的月从总览切过去再回来）
            if V3MonthSwitch.pages.contains(state.page), state.page != .monthly { V3MonthSwitch() }
            Text(subtitle).font(V3.font(14, .regular)).foregroundStyle(V3.ink2).lineLimit(1)
            Spacer(minLength: 8)
            // 「问夏夏」不再放在右上角（左下角已经有夏夏那一行了，ming 2026-11-28）；⌘K 照旧打开聊天。
            Button("") { state.openChat() }.keyboardShortcut("k", modifiers: .command).frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
            if let main = mainAction {
                Button("+ " + main.title, action: main.run)
                    .buttonStyle(.v3(state.side == .biz ? .teal : .primary))
                    .keyboardShortcut("n", modifiers: [.command, .shift]).help("\(main.title)（⇧⌘N）")
            }
            // ⌘L：立即上锁
            Button("") { state.lockNow() }.keyboardShortcut("l", modifiers: .command).frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
            // ⌘N 在哪一页都是记一笔
            Button("") { state.quickAdd() }.keyboardShortcut("n", modifiers: .command).frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
        }
        .frame(height: 48)
    }

    /// 右上角那个实心按钮：每页只有一个，做这一页最常做的那件事。小结、设置不放。
    private var mainAction: (title: String, run: () -> Void)? {
        let b = state.book
        switch state.page {
        case .overview, .transactions, .spending, .trends: return ("记一笔", { state.quickAdd() })
        case .wealth: return ("加账户", { state.showAddAccount = true })
        case .debts:
            if let d = b.debts.first(where: { $0.balance > .zero }) { return ("记一笔还款", { state.open(.repay(d.name)) }) }
            return ("加一笔欠款", { state.open(.debt) })
        case .subscriptions: return ("加订阅", { state.open(.subscription) })
        // 有在走的目标（大目标没存够，或者有小目标）就是存一笔；一个都没有才是定一个目标
        case .goals:
            let bigOpen = b.journey.total > .zero && !b.journey.isFinished
            return bigOpen || !b.activeSmallGoals.isEmpty ? ("存一笔", { state.open(.save) }) : ("定一个目标", { state.open(.goalNew) })
        case .monthly, .settings: return nil
        case .bizHome, .sales, .shopFlow, .checkup: return ("记今天的账", { state.open(.shopDay(b.todayDay)) })
        case .shopWealth: return ("加账户", { state.open(.shopAccount) })
        case .fixed: return ("加一样", { state.open(.fixed) })
        case .stock: return ("记一次进货", { state.open(.purchase) })
        case .bizDebts: return ("记一笔欠款", { state.open(.shopDebt) })
        case .payback: return ("又投了钱", { state.open(.capital) })
        }
    }

    private var title: String {
        if state.page == .settings, state.showLog { return "改动记录" }
        if state.page == .settings, let sub = state.settingsSub { return sub.title }
        // 小结写的是哪个月，标题里直接说（停在这个月时写的是上个月：这个月还没过完）
        if state.page == .monthly {
            let b = state.book
            let key = state.isThisMonth ? b.thisMonth.previous : state.monthKey
            return "\(key.label(thisYear: b.thisMonth.year))小结"
        }
        return state.page.title
    }

    /// 标题旁边只留「数据」：今天几号、哪家店。解释这页是干什么的那句话不放（ming 2026-11-27：小字太多）。
    private var subtitle: String {
        switch state.page {
        // 有月份切换的页，标题旁边不再放别的字（会被顶上的消息卡挡住）
        case .overview, .bizHome: ""
        default: ""
        }
    }
}

// MARK: - 加账户

struct V3AddAccountSheet: View {
    @Environment(V3State.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State private var pick = 0
    @State private var name = ""
    @State private var amount = ""

    static let kinds: [(emoji: String, name: String, note: String, kind: V3State.Account.Kind)] = [
        ("💳", "银行卡", "平时花钱用的", .own),
        ("💶", "现金", "钱包里", .own),
        ("🤝", "跟别人借的", "欠的钱", .debt),
        ("🧑", "借给别人的", "别人欠我", .lent),
    ]

    var body: some View {
        let k = Self.kinds[pick]
        VStack(alignment: .leading, spacing: 14) {
            Text("加一个账户").font(V3.font(22, .heavy))
            HStack(spacing: 10) {
                ForEach(Array(Self.kinds.enumerated()), id: \.offset) { i, item in
                    V3Option(picked: pick == i) { pick = i } content: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(item.emoji) \(item.name)").font(V3.font(15, .bold)).foregroundStyle(V3.ink)
                            Text(item.note).font(V3.font(12.5, .regular)).foregroundStyle(V3.ink2)
                        }
                    }
                    .frame(height: 70)
                }
            }
            HStack(spacing: 10) {
                field("叫什么（不填就叫「\(k.name)」）", text: $name)
                field(k.kind == .debt ? "欠多少（大概的数就行）" : "里面有多少（大概的数就行）", text: $amount).frame(width: 240)
            }
            if !amount.isEmpty && parsed == nil {
                V3Label("这个数我没看懂。写成 1500 或者 1.500,00 这样就行。", color: V3.red, weight: .semibold)
            }
            HStack {
                Spacer()
                Button("先不加") { dismiss() }.buttonStyle(.v3(.ghost)).keyboardShortcut(.cancelAction)
                Button("加上") {
                    state.addAccount(emoji: k.emoji, name: name.trimmingCharacters(in: .whitespaces).isEmpty ? k.name : name,
                                     note: k.note, balance: parsed ?? .zero, kind: k.kind)
                    dismiss()
                }
                .buttonStyle(.v3).keyboardShortcut(.defaultAction).disabled(parsed == nil)
            }
        }
        .padding(26).frame(width: 640)
        .background(V3.bg)
        .foregroundStyle(V3.ink)
        .preferredColorScheme(.light)
    }

    private var parsed: Money? {
        guard let m = Money(parsing: amount), m >= .zero else { return nil }
        return m
    }

    private func field(_ prompt: String, text: Binding<String>) -> some View {
        TextField(prompt, text: text).textFieldStyle(.plain).font(V3.font(15, .semibold))
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Capsule().fill(.white).overlay(Capsule().strokeBorder(V3.ink, lineWidth: 2)))
    }
}

/// 整个窗口都能接文件：小票、流水一律交给夏夏，她回确认卡以后才写入。
struct V3FileDrop: ViewModifier {
    @Environment(V3State.self) private var state
    func body(content: Content) -> some View {
        if NSClassFromString("XCTestCase") != nil || state.chatOpen {
            content
        } else {
            content.onDrop(of: [.fileURL], isTargeted: nil) { providers in
                _ = providers.first?.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in state.handToXia(file: url) }
                }
                return true
            }
        }
    }
}
#endif
