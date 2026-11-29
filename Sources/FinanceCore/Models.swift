import Foundation

/// 账本：个人、家庭、一家店……每个账本有自己的分类和报表。
public struct Book: Identifiable, Hashable, Codable, Sendable {
    public var id: String          // 短 id，如 "personal"
    public var name: String        // 显示名，如「个人」
    public var currency: String
    /// 生活还是生意：决定记一笔时先给哪些常用分类。老账本没写时按 nil 读。
    public var kind: BookKind?

    public init(id: String, name: String, currency: String = "EUR", kind: BookKind? = nil) {
        self.id = id; self.name = name; self.currency = currency; self.kind = kind
    }

    /// 是不是生意账本。早期的店账本没写 kind，按它的 id 认。
    public var isBusiness: Bool { kind == .business || (kind == nil && id == "miora") }
}

public enum BookKind: String, Codable, Sendable, CaseIterable {
    case personal, business
    public var label: String { self == .personal ? "生活" : "生意" }
}

public enum AccountKind: String, Codable, Sendable, CaseIterable {
    case bank, credit, cash, wallet, savings
}

/// 账户：银行卡、信用卡、现金、Revolut……不固定属于某个账本（可能混用）。
public struct Account: Identifiable, Hashable, Codable, Sendable {
    public var id: String          // 如 "caixabank"、"imagin"、"revolut"、"cash"
    public var name: String
    public var kind: AccountKind
    public var institution: String?
    /// 私房钱：只有自己看。app 默认不显示、不算进总览；AI 给别人看的报表里也不提。
    public var isPrivate: Bool
    /// 账户的币种（三个字母，如 USD）。nil = 账本的主币种。流水金额就是这个币种的。
    public var currency: String?
    /// 新界面（v3）的家底页：置顶成卡片时排第几张（0 起）。nil = 没置顶。只加不改：老账本没有这个字段，老版本读到也不会出错。
    public var cardPin: Int?
    /// 卡片底色是第几种。nil = 按种类自动给。
    public var cardStyle: Int?

    public init(id: String, name: String, kind: AccountKind, institution: String? = nil, isPrivate: Bool = false,
                currency: String? = nil) {
        self.id = id; self.name = name; self.kind = kind; self.institution = institution; self.isPrivate = isPrivate
        self.currency = currency?.uppercased()
    }

    enum CodingKeys: String, CodingKey { case id, name, kind, institution, isPrivate, currency, cardPin, cardStyle }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decode(AccountKind.self, forKey: .kind)
        institution = try c.decodeIfPresent(String.self, forKey: .institution)
        isPrivate = try c.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
        currency = try c.decodeIfPresent(String.self, forKey: .currency)
        cardPin = try c.decodeIfPresent(Int.self, forKey: .cardPin)
        cardStyle = try c.decodeIfPresent(Int.self, forKey: .cardStyle)
    }
}

/// 一笔流水。每一笔单独决定属于哪个账本。
public struct Transaction: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var date: LocalDate
    public var amount: Money
    public var description: String
    public var accountID: String
    public var bookID: String?     // nil = 还没分账本
    public var category: String?
    /// 账本间转账（如店里取钱给个人）：两边各一笔，用同一个 transferID 关联，汇总「全部」时互相抵消。
    public var transferID: UUID?
    /// 来源：导入文件名或「手记」，方便追溯。
    public var source: String?
    /// 不算收支的流水：借出 / 借入 / 还款（往来）、存进目标（储蓄）、开账时的期初余额、
    /// 自己账户之间转钱（互转：转去 Revolut 充值、还信用卡、主账户转 imagin）。nil = 普通收支。
    public var flow: Flow?
    /// 外币账户的这笔记下时用的汇率（换成主币种用）。主币种账户的流水没有。
    public var fx: FXNote?
    /// 用别的币种付的原价（欧元卡在国外刷了 50 美元）。只是备注，amount 以银行扣的为准。
    public var original: ForeignAmount?
    /// 备注：名称之外想多写的话（「和小王 AA」）。单独存，能单独改、能搜。
    public var note: String?
    /// 标签：「旅行」「报销」……一笔可以有几个，不带 #。没有就是 nil。
    public var tags: [String]?

    public enum Flow: String, Codable, Sendable { case debt, saving, opening, `internal` }

    public init(id: UUID = UUID(), date: LocalDate, amount: Money, description: String,
                accountID: String, bookID: String? = nil, category: String? = nil,
                transferID: UUID? = nil, source: String? = nil, flow: Flow? = nil,
                fx: FXNote? = nil, original: ForeignAmount? = nil, note: String? = nil, tags: [String]? = nil) {
        self.id = id; self.date = date; self.amount = amount; self.description = description
        self.accountID = accountID; self.bookID = bookID; self.category = category
        self.transferID = transferID; self.source = source; self.flow = flow
        self.fx = fx; self.original = original; self.note = note; self.tags = tags
    }

    enum CodingKeys: String, CodingKey { case id, date, amount, description, accountID, bookID, category, transferID, source, flow, fx, original, note, tags }

    /// 自己写解码：flow 遇到不认识的值（比如更新版本写的）不让整本账打不开，当成普通收支读进来。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        date = try c.decode(LocalDate.self, forKey: .date)
        amount = try c.decode(Money.self, forKey: .amount)
        description = try c.decode(String.self, forKey: .description)
        accountID = try c.decode(String.self, forKey: .accountID)
        bookID = try c.decodeIfPresent(String.self, forKey: .bookID)
        category = try c.decodeIfPresent(String.self, forKey: .category)
        transferID = try c.decodeIfPresent(UUID.self, forKey: .transferID)
        source = try c.decodeIfPresent(String.self, forKey: .source)
        let raw = try c.decodeIfPresent(String.self, forKey: .flow)
        flow = raw.flatMap { Flow(rawValue: $0 == "move" ? "internal" : $0) }
        fx = try? c.decodeIfPresent(FXNote.self, forKey: .fx)
        original = try? c.decodeIfPresent(ForeignAmount.self, forKey: .original)
        note = try c.decodeIfPresent(String.self, forKey: .note)
        tags = try c.decodeIfPresent([String].self, forKey: .tags)
    }

    public var isTransfer: Bool { transferID != nil }
    /// 是否计入收支统计。借款往来和存进目标的钱不算。
    public var countsAsIncomeOrExpense: Bool { flow == nil }
    public static let refundCategory = "退款"
}

/// 不带时区的日期（对账单只有日期）。格式 yyyy-MM-dd。
public struct LocalDate: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    public var year: Int
    public var month: Int
    public var day: Int

    public init(year: Int, month: Int, day: Int) { self.year = year; self.month = month; self.day = day }

    public init?(_ text: String) {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        self.init(year: parts[0], month: parts[1], day: parts[2])
    }

    public var description: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    public var yearMonth: YearMonth { YearMonth(year: year, month: month) }

    public init(_ date: Date, calendar: Calendar = .current) {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(year: c.year ?? 2026, month: c.month ?? 1, day: c.day ?? 1)
    }

    /// 本机时区的今天。
    public static var today: LocalDate { LocalDate(Date()) }

    public static func < (a: LocalDate, b: LocalDate) -> Bool {
        (a.year, a.month, a.day) < (b.year, b.month, b.day)
    }

    public init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let d = LocalDate(s) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "bad date \(s)"))
        }
        self = d
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}

public struct YearMonth: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    public var year: Int
    public var month: Int
    public init(year: Int, month: Int) { self.year = year; self.month = month }
    public init?(_ text: String) {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2, (1...12).contains(parts[1]) else { return nil }
        self.init(year: parts[0], month: parts[1])
    }
    public var description: String { String(format: "%04d-%02d", year, month) }
    public static func < (a: YearMonth, b: YearMonth) -> Bool { (a.year, a.month) < (b.year, b.month) }
}

/// 改动记录：每次写入（导入、记一笔、改分类、分账本、转账）记一条，写明是谁改的，能撤销。
/// 不设「待确认」队列：要确认的事，AI 在对话里先和 ming 说清楚，确认后再写。
public struct ChangeRecord: Identifiable, Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case add, edit, categorize, assignBook, transfer, importBatch, debt, repay, account, delete, installment, installmentPayment, goal, goalDeposit, remove, opening
        case currency, subscription
        /// 待记录（手机随手记）入账 / 对上 / 不记；挂小票发票、改报销状态。
        case capture, paperwork

        /// 读到不认识的（更新版本加的）当成「改」，不让整本账打不开。
        public init(from decoder: Decoder) throws {
            self = Kind(rawValue: (try? decoder.singleValueContainer().decode(String.self)) ?? "") ?? .edit
        }
    }

    public var id: UUID
    public var kind: Kind
    public var summary: String          // 一句话说明，如「导入 Revolut 11 月对账单 37 笔」
    public var transactionIDs: [UUID]
    public var author: String           // 谁改的：「ming」「Claude」「Codex」「DeepSeek」……
    public var createdAt: Date
    public var undone: Bool
    /// 记欠款的改动指向那笔借款，撤销时一起删。
    public var debtID: UUID?
    /// 建目标、存钱的改动指向那个目标，撤销时用。
    public var goalID: UUID?
    /// 建分期、记分期还款的改动指向那个分期，撤销时用。
    public var installmentID: UUID?
    /// 改分类、分账本、标转账这类「改已有流水」的改动：改之前的样子。撤销时换回去。
    var pendingPhonePhoto: PendingPhonePhoto?
    public var syncConflicts: [SyncConflict]?
    public var planFieldHashes: [String: [String: Data]]?
    public var resultingTransactions: [Transaction]?
    public var previous: [Transaction]?
    /// 改或删账户、账本、借款、分期、目标的改动：改之前的样子。撤销时放回去。
    public var before: PlanSnapshot?

    /// 这条改动带不带可撤销的数据。结合当前账本校验时用 `Ledger.canUndo(changeID:)`。
    public var canUndo: Bool {
        !undone && kind != .delete && syncConflicts == nil
            && (!transactionIDs.isEmpty || debtID != nil || goalID != nil || installmentID != nil || before != nil)
    }

    public init(id: UUID = UUID(), kind: Kind, summary: String, transactionIDs: [UUID],
                author: String, createdAt: Date = Date(), undone: Bool = false) {
        self.id = id; self.kind = kind; self.summary = summary; self.transactionIDs = transactionIDs
        self.author = author; self.createdAt = createdAt; self.undone = undone
    }
}

/// 账户、账本、借款、分期、目标在某次改动之前的样子，只存被动到的那几个。
public struct PlanSnapshot: Hashable, Codable, Sendable {
    public var accounts: [Account]?
    public var books: [Book]?
    public var debts: [Debt]?
    public var installments: [Installment]?
    public var goals: [Goal]?
    /// AI 意见改之前的样子（被替换的点评、点「知道了」之前的那条）。
    public var insights: [Insight]?
    /// 这次改动新写的意见：撤销时删掉。
    public var addedInsightIDs: [UUID]?
    /// 这次改动新加的账户、账本：撤销时删掉。
    public var changedBusiness: Bool?
    public var business: BusinessSettings?
    /// 启用或切换生意账本时已经在相关账本里的记录，供撤销时区分后来才记的数据。
    var businessUsageBefore: [String]?
    public var addedAccountIDs: [String]?
    public var addedBookIDs: [String]?
    /// 夏夏性格、目标、自己加的分类改之前的样子。
    public var profile: Profile?
    /// 币种设置（主币种、汇率）改之前的样子。
    public var currency: CurrencySettings?
    /// 订阅改之前的样子；这次新加的订阅（撤销时删掉）。
    public var subscriptions: [Subscription]?
    public var addedSubscriptionIDs: [UUID]?
    /// 重复记账改之前的样子；这次新加的重复记账（撤销时删掉）。
    public var recurring: [Recurring]?
    public var addedRecurringIDs: [UUID]?
    /// 夏夏的记忆改之前的样子；这次新记的话题（撤销时删掉）。
    public var memories: [Memory]?
    public var addedMemoryIDs: [UUID]?
    /// 待记录改之前的样子；这次新记的待记录（撤销时删掉）。
    public var captures: [Capture]?
    public var addedCaptureIDs: [UUID]?
    /// 小票发票、报销状态改之前的样子；这次新建的（撤销时删掉）。
    public var paperwork: [Paperwork]?
    public var addedPaperworkIDs: [UUID]?
    /// 这次改动删掉的「客人欠款」（旧界面记的）：撤销时放回来。老改动记录没有这个字段。
    public var removedReceivables: [Receivable]?

    public init(accounts: [Account]? = nil, books: [Book]? = nil, debts: [Debt]? = nil,
                installments: [Installment]? = nil, goals: [Goal]? = nil,
                addedAccountIDs: [String]? = nil, addedBookIDs: [String]? = nil) {
        self.accounts = accounts; self.books = books; self.debts = debts
        self.installments = installments; self.goals = goals
        self.addedAccountIDs = addedAccountIDs; self.addedBookIDs = addedBookIDs
    }
}

/// 整份账本数据。
public struct Ledger: Codable, Sendable, Equatable {
    // 值副本第一次编辑时分离保存凭据。新增持久字段也沿用 willSet。
    var revision = LedgerRevision()

    public var business: BusinessSettings? { willSet { detachRevision() } }
    public var receivables: [Receivable] = [] { willSet { detachRevision() } }
    public var minReaderVersion = 1 { willSet { detachRevision() } }
    public var schemaVersion: Int = 1 { willSet { detachRevision() } }
    public var books: [Book] = [] { willSet { detachRevision() } }
    public var accounts: [Account] = [] { willSet { detachRevision() } }
    public var transactions: [Transaction] = [] { willSet { detachRevision() } }
    public var changes: [ChangeRecord] = [] { willSet { detachRevision() } }
    public var debts: [Debt] = [] { willSet { detachRevision() } }
    public var installments: [Installment] = [] { willSet { detachRevision() } }
    public var goals: [Goal] = [] { willSet { detachRevision() } }
    /// AI 写进来的意见（本月点评、提醒）。
    public var insights: [Insight] = [] { willSet { detachRevision() } }
    /// 夏夏的性格、你的目标、自己加的分类。
    public var profile = Profile() { willSet { detachRevision() } }
    /// 主币种和汇率表。
    public var currency = CurrencySettings() { willSet { detachRevision() } }
    /// 订阅：每月 / 每年固定在扣的钱。
    public var subscriptions: [Subscription] = [] { willSet { detachRevision() } }
    /// 重复记账：房租、话费这种固定的，到日子自动记上。
    public var recurring: [Recurring] = [] { willSet { detachRevision() } }
    /// 夏夏的记忆：规矩、记得的事、做事经验（见 Memory.swift）。
    public var memories: [Memory] = [] { willSet { detachRevision() } }
    /// 待记录：手机上说的一句话、拍的小票，还没入账（见 PhoneCapture.swift）。
    public var captures: [Capture] = [] { willSet { detachRevision() } }
    /// 每笔账挂的小票 / 发票和报销状态，按流水 id。
    public var paperwork: [Paperwork] = [] { willSet { detachRevision() } }
    /// 已经收进账本的手机小纸条（见 PhoneSync.swift），免得收两次。
    public var appliedNotes: [String] = [] { willSet { detachRevision() } }
    /// 清空时移除的删除操作编号，用来终结仍在路上的撤销。
    var clearedDeletionIDs: [UUID] = [] { willSet { detachRevision() } }
    /// 删除先到、对应新增尚未收到的流水。与已收编号在同一事务保存。
    var pendingPhoneDeletes: PhoneDeletionReceipts? { willSet { detachRevision() } }
    /// 上次导入/对账截止到哪天，按账户记。
    public var lastStatementDate: [String: LocalDate] = [:] { willSet { detachRevision() } }

    public init(books: [Book] = [], accounts: [Account] = [], transactions: [Transaction] = [],
                changes: [ChangeRecord] = []) {
        self.books = books; self.accounts = accounts; self.transactions = transactions; self.changes = changes
    }

    enum CodingKeys: String, CodingKey {
        case business, receivables, minReaderVersion
        case schemaVersion, books, accounts, transactions, changes, lastStatementDate, debts, installments, goals, insights, profile, recurring
        case currency, subscriptions
        case memories
        case captures, paperwork, appliedNotes, clearedDeletionIDs, pendingPhoneDeletes
    }

    /// 字段缺了就用默认值，旧版本的账本文件也能读。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        business = try c.decodeIfPresent(BusinessSettings.self, forKey: .business)
        receivables = try c.decodeIfPresent([Receivable].self, forKey: .receivables) ?? []
        minReaderVersion = try c.decodeIfPresent(Int.self, forKey: .minReaderVersion) ?? 1
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        books = try c.decodeIfPresent([Book].self, forKey: .books) ?? []
        accounts = try c.decodeIfPresent([Account].self, forKey: .accounts) ?? []
        transactions = try c.decodeIfPresent([Transaction].self, forKey: .transactions) ?? []
        changes = try c.decodeIfPresent([ChangeRecord].self, forKey: .changes) ?? []
        lastStatementDate = try c.decodeIfPresent([String: LocalDate].self, forKey: .lastStatementDate) ?? [:]
        debts = try c.decodeIfPresent([Debt].self, forKey: .debts) ?? []
        installments = try c.decodeIfPresent([Installment].self, forKey: .installments) ?? []
        goals = try c.decodeIfPresent([Goal].self, forKey: .goals) ?? []
        insights = try c.decodeIfPresent([Insight].self, forKey: .insights) ?? []
        profile = try c.decodeIfPresent(Profile.self, forKey: .profile) ?? Profile()
        currency = (try? c.decodeIfPresent(CurrencySettings.self, forKey: .currency)) ?? CurrencySettings()
        subscriptions = try c.decodeIfPresent([Subscription].self, forKey: .subscriptions) ?? []
        recurring = try c.decodeIfPresent([Recurring].self, forKey: .recurring) ?? []
        memories = try c.decodeIfPresent([Memory].self, forKey: .memories) ?? []
        captures = try c.decodeIfPresent([Capture].self, forKey: .captures) ?? []
        paperwork = try c.decodeIfPresent([Paperwork].self, forKey: .paperwork) ?? []
        pendingPhoneDeletes = try c.decodeIfPresent(PhoneDeletionReceipts.self, forKey: .pendingPhoneDeletes)
        appliedNotes = try c.decodeIfPresent([String].self, forKey: .appliedNotes) ?? []
        clearedDeletionIDs = try c.decodeIfPresent([UUID].self, forKey: .clearedDeletionIDs) ?? []
    }

    /// 新建账本时的默认结构：两个账本，没有任何流水。
    /// 新用户第一次打开：只有一个「个人」账本，别的自己加。
    public static var fresh: Ledger { Ledger(books: [Book(id: "personal", name: "个人", kind: .personal)]) }

    /// 从调用前保存的改动列表找出新记录，按账本中的顺序返回。
    /// 保存后的时间戳精度只有秒，同一秒里的记录用 id 区分。
    public func changes(since previous: [ChangeRecord]) -> [ChangeRecord] {
        let known = Set(previous.map(\.id))
        return changes.filter { !known.contains($0.id) }
    }

    /// 测试用的两账本样例。
    public static var starter: Ledger {
        Ledger(books: [Book(id: "personal", name: "个人"), Book(id: "miora", name: "Miora 美甲店")])
    }
}
