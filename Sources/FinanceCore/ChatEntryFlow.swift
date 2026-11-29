import NaturalLanguage
import Foundation

// Mac 和 iPhone 先对每一句调用 step；只有 .pass 才交给聊天后端，有结构化理解时再调用一次。
// .ask 和 .skipDuplicate 用 ChatStep.pending 继续同一笔，保存在当前对话中，切模型时照样带上。
// .explain 和 .pass 保留已有 pending。用原有改动事务执行 .record / .edit / .undo，成功后清掉 pending，
// 用实际写入的流水和改动编号更新 lastRecorded。step 自己只读 TrialBook，不写账或调用模型。

public enum ChatDirection: String, CaseIterable, Sendable {
    case income, expense, transfer, unknown
}

public struct ChatDraft: Equatable, Sendable {
    public var phrase: QuickPhrase
    public var account: String?
    public var category: String?
    public var daysAgo: Int
    public var dayInferred: Bool
    public var note: String
    /// 状态解释使用的语言。日期、名称、金额和账户都是草稿或账本里的实际值。
    public var language: AppLanguage { answerLanguage ?? ChatEntryFlow.language(of: note) ?? .zhHans }

    // 保存用户发出原句时的当天，跨午夜补账户时仍能写到原来的日期。
    fileprivate var referenceDay: Date?
    fileprivate var answerLanguage: AppLanguage?
    fileprivate var approvedDuplicate: TrialBook.Entry?
    fileprivate var deniedAccounts: Set<String> = []
    fileprivate var namedAccounts: [String] = []
    fileprivate var requiresAccountAnswer = false
    fileprivate var directionUnspecified = false
    fileprivate var blockedWrite: ChatWriteGuard.EntryWrite?
    fileprivate var blockedMoney: ChatMoney?

    public var accountIssue: String? {
        guard account == nil, !namedAccounts.isEmpty else { return nil }
        let message: L10nText
        if namedAccounts.count > 1 {
            message = "这句话提到了几个账户：\(namedAccounts.joined(separator: "、"))。"
        } else {
            let name = namedAccounts[0]
            switch phrase.kind {
            case .spend: message = "「\(name)」不能用来付这笔钱。"
            case .income, .borrow, .repaidToMe: message = "「\(name)」不能用来收这笔钱。"
            default: message = "「\(name)」不适用于这笔流水。"
            }
        }
        return L10n.string(message, in: language)
    }

    public var confirmedCLIWrite: ChatWriteGuard.EntryWrite? {
        approvedDuplicate == nil ? nil : blockedWrite
    }

    public func chatMoney(in book: TrialBook) -> ChatMoney? {
        if blockedWrite != nil { return blockedMoney }
        return book.chatMoney(amount: phrase.amount, account: account, daysAgo: daysAgo)
    }

    public init(phrase: QuickPhrase, account: String? = nil, category: String? = nil,
                daysAgo: Int = 0, dayInferred: Bool = false, note: String = "") {
        self.phrase = phrase
        self.account = account
        self.category = category
        self.daysAgo = daysAgo
        self.dayInferred = dayInferred
        self.note = note
    }
}

/// 一笔等待账户或重复确认的账，只存在于本轮对话中。
public enum ChatPending: Equatable, Sendable {
    case account(ChatDraft)
    case duplicate(ChatDraft, existing: TrialBook.Entry)

    public var draft: ChatDraft {
        switch self {
        case .account(let draft), .duplicate(let draft, _): draft
        }
    }

    public var summary: String { explanation(in: draft.language) }

    fileprivate func explanation(in language: AppLanguage) -> String {
        let item = "\(draft.phrase.name) \(draft.blockedMoney?.formatted ?? draft.phrase.amount.formatted)"
        switch self {
        case .account:
            let missing = ChatEntryFlow.missingDetails(draft)
            if let question = ChatEntryFlow.detailQuestion(missing, language: language) { return question }
            return [draft.accountIssue, L10n.string("「\(item)」还差付款或收款账户。告诉我用哪个账户就能记。", in: language)]
                .compactMap { $0 }.joined(separator: " ")
        case .duplicate(_, let entry):
            let name = entry.place.isEmpty ? entry.name : entry.place
            let amount = entry.chatMoney?.formatted ?? entry.amount.magnitude.formatted
            let existing = "\(name) \(amount) · \(entry.account)"
            return L10n.string("「\(item)」像是重复。同一天已有 \(existing)，这笔已跳过。", in: language)
        }
    }
}

public enum ChatStep: Equatable, Sendable {
    public enum Missing: Equatable, Sendable { case account, direction, destination }

    /// duplicate 只在用户明确选了「还是记上」后带回。
    case record(ChatDraft, duplicate: TrialBook.Entry?)
    case ask(ChatDraft, missing: [Missing], choices: [String])
    case edit(Money)
    case undo
    case explain(String)
    case skipDuplicate(ChatDraft, existing: TrialBook.Entry)
    case pass

    public var pending: ChatPending? {
        switch self {
        case .ask(let draft, _, _): .account(draft)
        case .skipDuplicate(let draft, let existing): .duplicate(draft, existing: existing)
        default: nil
        }
    }
}

/// 后端给出的结构化理解。step 会根据原话和当前账本重新核对。
public struct ChatUnderstanding: Equatable, Sendable {
    public enum Intent: String, Sendable { case record, edit, undo, chat }

    public var intent: Intent
    public var amountText: String?
    public var name: String?
    public var kind: QuickPhrase.Kind?
    public var account: String?
    public var dateWords: String?
    public var book: TrialBook.Side?
    public var category: String?

    public init(intent: Intent, amountText: String? = nil, name: String? = nil, kind: QuickPhrase.Kind? = nil,
                account: String? = nil, dateWords: String? = nil, book: TrialBook.Side? = nil, category: String? = nil) {
        self.intent = intent
        self.amountText = amountText
        self.name = name
        self.kind = kind
        self.account = account
        self.dateWords = dateWords
        self.book = book
        self.category = category
    }
}

public enum ChatEntryFlow {
    public static let recordAnyway = "还是记上"

    /// 最近一次由聊天实际写入的账。借款、转账等可能只带改动编号。
    public struct Recorded: Equatable, Sendable {
        public var draft: ChatDraft
        public var entryID: UUID?
        public private(set) var changeID: UUID?
        private var earlierChanges: [UUID] = []

        public init(draft: ChatDraft, entryID: UUID? = nil, changeID: UUID? = nil) {
            self.draft = draft
            self.entryID = entryID
            self.changeID = changeID
        }

        public mutating func noteChange(_ id: UUID?) {
            if let changeID, changeID != id { earlierChanges.append(changeID) }
            changeID = id
        }

        /// 撤销后以实际恢复的流水为准，并回到同一笔上仍可撤销的上一步。
        public func afterUndo(in book: TrialBook, canUndo: (UUID) -> Bool) -> Recorded? {
            guard let entryID else { return changeID.map(canUndo) == true ? self : nil }
            guard let entry = book.entries.first(where: { $0.id == entryID }) else { return nil }
            var restored = self
            if restored.changeID.map(canUndo) != true {
                restored.earlierChanges.removeAll { !canUndo($0) }
                restored.changeID = restored.earlierChanges.popLast()
            }
            if restored.draft.daysAgo != entry.daysAgo {
                restored.draft.dayInferred = false
                restored.draft.referenceDay = book.todayDate
            }
            restored.draft.daysAgo = entry.daysAgo
            restored.draft.phrase.amount = entry.chatMoney?.native.magnitude ?? entry.amount.magnitude
            restored.draft.phrase.kind = entry.amount.isIncome ? .income : .spend
            restored.draft.phrase.shop = entry.side == .biz
            restored.draft.category = entry.name
            restored.draft.account = entry.account
            return restored
        }
    }

    public static func step(_ text: String, pending: ChatPending? = nil, lastRecorded: Recorded? = nil,
                            book: TrialBook, side currentSide: TrialBook.Side = .life,
                            now: Date = Date(), understood: ChatUnderstanding? = nil,
                            calendar: Calendar = Calendar(identifier: .gregorian), sentAt: Date? = nil) -> ChatStep {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = MemorySearch.key(words)
        let language = replyLanguage(for: words, pending: pending, lastRecorded: lastRecorded)
        func explain(_ message: L10nText) -> ChatStep { .explain(L10n.string(message, in: language)) }

        if ["?", "？"].contains(words) || ["怎么了", "嗯", "huh", "que paso"].contains(key) {
            if let pending { return .explain(pending.explanation(in: language)) }
            if let lastRecorded { return .explain(recordedLine(lastRecorded, book: book, now: now, calendar: calendar, language: language)) }
            return .pass
        }

        let reference = sentAt ?? now
        let delay = max(0, calendar.dateComponents([.day], from: calendar.startOfDay(for: reference),
                                                   to: calendar.startOfDay(for: now)).day ?? 0)
        let date = QuickDate.entryDate(words, today: reference, calendar: calendar)
        if QuickPhrase.deniesTransaction(date.rest) { return explain("这笔没有入账。") }
        if !QuickPhrase.excludesEntry(date.rest) {
            let amounts = QuickPhrase.amounts(in: date.rest)
            if amounts.count > 1 { return explain("这句有几个金额。要记的是哪一个？") }
            if date.daysAgo < 0, !amounts.isEmpty || pending != nil {
                return explain("请确认这笔要记在哪一天。")
            }
            let lastReference = key.range(of: #"刚才|上一笔|上笔|这笔|最后一笔|\blast\b|\bultimo\b|\banterior\b"#, options: .regularExpression) != nil
            let undoCommand = key.range(of: #"撤销|\bundo\b|\bdeshacer\b"#, options: .regularExpression) != nil
            if ["撤销", "撤销刚才那笔", "撤销上一笔", "undo", "undo the last entry", "deshacer", "deshacer el ultimo apunte"].contains(key)
                || (understood?.intent == .undo && lastReference && undoCommand) {
                return lastRecorded?.changeID == nil ? explain("这段对话里还没有可以撤销的入账。") : .undo
            }

            let edit = words.range(of: #"^(?:把)?(?:刚才那笔|上一笔|这笔)(?:金额)?\s*改成|^(?:change|edit) (?:the )?last (?:entry|one) to\b|^(?:cambia|corrige) (?:el )?último apunte a\b"#,
                                   options: [.regularExpression, .caseInsensitive])
            let editCommand = key.range(of: #"改|调整|更正|\b(?:change|edit|cambia|corrige|ajusta)\b"#, options: .regularExpression) != nil
            if edit != nil || (understood?.intent == .edit && lastReference && editCommand) {
                guard let id = lastRecorded?.entryID, book.entries.contains(where: { $0.id == id }) else {
                    return explain("这段对话里没有可以改金额的流水。")
                }
                let amount = edit.flatMap { QuickPhrase.parse(String(words[$0.upperBound...]))?.amount }
                    ?? understood?.amountText.flatMap { QuickPhrase.groundedAmount($0, in: date.rest) }
                guard let amount else { return explain("告诉我刚才那笔要改成多少钱。") }
                return .edit(amount)
            }

            if confirmedDuplicate(words) {
                guard case .duplicate(let draft, let existing) = pending else { return explain("没有等确认的重复流水。") }
                var confirmed = rebased(draft, now: now, calendar: calendar)
                confirmed.approvedDuplicate = existing
                return next(confirmed, book: book)
            }

            if let pending {
                var draft = rebased(pending.draft, now: now, calendar: calendar)
                let askingBalance = book.chatNumbersAnswer(words, side: draft.phrase.shop ? .biz : .life) != nil
                let (account, named, rejected) = book.chatAccountSelection(in: date.rest, for: draft.phrase,
                                                                           anyDirection: draft.directionUnspecified)
                let isAccountName = account.map { key == MemorySearch.key($0) } == true
                let correction = QuickDate.extract(words, today: reference, calendar: calendar)
                switch pending {
                case .duplicate:
                    if correction == nil || !amounts.isEmpty { break }
                    fallthrough
                case .account:
                    guard !askingBalance else { break }
                    let direction = amounts.isEmpty && draft.directionUnspecified && !isAccountName ? directionAnswer(in: date.rest) : nil
                    let bookSide: TrialBook.Side = draft.phrase.shop ? .biz : .life
                    if let direction {
                        draft.phrase.kind = kind(for: direction, in: draft.note, book: book, side: bookSide)
                        draft.directionUnspecified = false
                    }
                    var destination: String?
                    if case .transfer(let to) = draft.phrase.kind, to.isEmpty, amounts.isEmpty {
                        destination = book.chatTransferDestination(in: date.rest, side: bookSide, bare: draft.account != nil)
                        if let destination { draft.phrase.kind = .transfer(to: destination) }
                    }
                    if isAccountName || (amounts.isEmpty && (!named.isEmpty || correction != nil || direction != nil || destination != nil)) {
                        draft.blockedWrite = nil
                        draft.blockedMoney = nil
                        if let correction {
                            guard correction.daysAgo >= 0 else { return explain("请确认这笔要记在哪一天。") }
                            draft.daysAgo = correction.daysAgo + delay
                            draft.dayInferred = false
                            draft.approvedDuplicate = nil
                        }
                        let selection = direction != nil || destination != nil
                            ? book.chatAccountSelection(in: date.rest, for: draft.phrase)
                            : (account: account, named: named, denied: rejected)
                        draft.deniedAccounts.formUnion(selection.denied)
                        if !selection.named.isEmpty {
                            draft.account = selection.account
                            draft.namedAccounts = selection.named
                        }
                        if let account = selection.account { draft.deniedAccounts.remove(account) }
                        if !isAccountName { draft.answerLanguage = language }
                        return next(draft, book: book)
                    }
                    draft.deniedAccounts.formUnion(rejected)
                    if amounts.isEmpty, !rejected.isEmpty { return next(draft, book: book) }
                }
            }
        }

        guard !QuickPhrase.excludesEntry(date.rest) else { return .pass }
        var phrase: QuickPhrase
        var category: String?
        if QuickPhrase.looksLikeEntry(date.rest), let local = QuickPhrase.parse(date.rest) {
            phrase = local
        } else if let understood, understood.intent == .record,
                  let literal = understood.amountText, let amount = QuickPhrase.groundedAmount(literal, in: date.rest),
                  let name = understood.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                  let kind = understood.kind {
            phrase = QuickPhrase(name: name, emoji: LedgerBridge.icon(for: understood.category ?? name), amount: amount,
                                 kind: kind)
            category = understood.category
        } else {
            return .pass
        }

        let side = namedSide(in: words, book: book) ?? currentSide
        guard side == .biz ? book.showBiz : book.showLife else {
            return explain(side == .biz ? "这笔是店里的。请先打开生意账本再记。" : "这笔是生活的。请先打开生活账本再记。")
        }
        phrase.shop = side == .biz
        // 日期由同一套本地语法直接从原话解析。
        let daysAgo = date.daysAgo + delay
        if daysAgo > 0, phrase.kind != .spend, phrase.kind != .income {
            return explain("这笔涉及之前的转账或借款，请到相应页面核对日期和账户。")
        }
        let (account, named, rejected) = book.chatAccountSelection(in: date.rest, for: phrase)
        var draft = ChatDraft(phrase: phrase, account: account, category: category, daysAgo: daysAgo,
                              dayInferred: date.dayInferred, note: words)
        draft.referenceDay = calendar.startOfDay(for: now)
        draft.deniedAccounts = rejected
        draft.namedAccounts = named
        return next(draft, book: book)
    }

    static func namedSide(in text: String, book: TrialBook? = nil) -> TrialBook.Side? {
        let words = QuickPhrase.affirmativeClauses(in: text)
        if let book {
            let life = book.lifeName != "生活" && QuickPhrase.mentions(book.lifeName, in: words)
            let shop = book.shopName != "店" && QuickPhrase.mentions(book.shopName, in: words)
            if life != shop { return life ? .life : .biz }
        }
        if ["个人", "自己", "personal", "life book", "libro personal"].contains(where: { QuickPhrase.mentions($0, in: words) }) {
            return .life
        }
        if ["生意账本", "business book", "business ledger", "shop book", "para el negocio", "libro del negocio", "para la tienda"]
            .contains(where: { QuickPhrase.mentions($0, in: words) })
            || QuickPhrase.shopWords.contains(where: words.contains) || words.hasPrefix("店") {
            return .biz
        }
        return nil
    }

    static func confirmedDuplicate(_ text: String) -> Bool {
        [recordAnyway, "record anyway", "registrar de todos modos"].contains(MemorySearch.key(text))
    }

    private static func directionAnswer(in text: String) -> ChatDirection? {
        let words = MemorySearch.key(QuickPhrase.affirmativeClauses(in: text))
        let answers: [(ChatDirection, String)] = [
            (.income, #"收入|进账|\b(?:income|ingresos?)\b"#),
            (.expense, #"支出|开销|\b(?:expense|gastos?)\b"#),
            (.transfer, #"转账|\b(?:transfer|transferencia)\b"#),
        ]
        let matches = answers.filter { words.range(of: $0.1, options: .regularExpression) != nil }
        return matches.count == 1 ? matches.first?.0 : nil
    }

    private static func kind(for direction: ChatDirection, in text: String, book: TrialBook, side: TrialBook.Side) -> QuickPhrase.Kind {
        switch direction {
        case .income: return .income
        case .expense, .unknown: return .spend
        case .transfer:
            return .transfer(to: book.chatTransferDestination(in: text, side: side) ?? "")
        }
    }

    /// CLI 给方向；项目与唯一金额仍取自用户原句。
    public static func cliAccountPrompt(_ text: String, direction: ChatDirection, book: TrialBook, side: TrialBook.Side,
                                        sentAt: Date, now: Date, calendar: Calendar = .current) -> ChatStep? {
        let date = QuickDate.entryDate(text, today: sentAt, calendar: calendar)
        guard date.daysAgo >= 0, !QuickPhrase.excludesEntry(date.rest),
              var phrase = QuickPhrase.parse(date.rest), phrase.name != "一笔开销",
              QuickPhrase.amounts(in: date.rest).count == 1 else { return nil }
        let side = namedSide(in: text, book: book) ?? side
        phrase.shop = side == .biz
        guard phrase.shop ? book.showBiz : book.showLife else { return nil }
        phrase.kind = kind(for: direction, in: date.rest, book: book, side: side)
        let (account, named, rejected) = book.chatAccountSelection(in: date.rest, for: phrase, anyDirection: direction == .unknown)
        let explicitAccount = direction == .unknown ? nil : account
        if explicitAccount != nil, phrase.kind != .transfer(to: "") { return nil }
        var draft = ChatDraft(phrase: phrase, account: explicitAccount, daysAgo: date.daysAgo, dayInferred: date.dayInferred, note: text)
        draft.referenceDay = calendar.startOfDay(for: sentAt)
        draft.deniedAccounts = rejected
        draft.namedAccounts = direction == .unknown ? [] : named
        draft.requiresAccountAnswer = true
        draft.directionUnspecified = direction == .unknown
        let step = next(rebased(draft, now: now, calendar: calendar), book: book)
        return step.pending == nil ? nil : step
    }

    fileprivate static func missingDetails(_ draft: ChatDraft) -> [ChatStep.Missing] {
        if draft.directionUnspecified { return draft.account == nil ? [.direction, .account] : [.direction] }
        if case .transfer(let to) = draft.phrase.kind, to.isEmpty {
            return draft.account == nil ? [.account, .destination] : [.destination]
        }
        return draft.account == nil ? [.account] : []
    }

    public static func detailQuestion(_ missing: [ChatStep.Missing], language: AppLanguage) -> String? {
        let message: L10nText
        if missing.contains(.direction) {
            message = missing.contains(.account) ? "这是收入、支出还是转账？用哪个账户？" : "这是收入、支出还是转账？"
        } else if missing.contains(.destination) {
            message = missing.contains(.account) ? "从哪个账户转出，又转入哪个账户？" : "转入哪个账户？"
        } else {
            return nil
        }
        return L10n.string(message, in: language)
    }

    /// MCP 已按实际保存内容校验金额，只把被去重拦下的那笔交给对话确认。
    public static func cliDuplicatePrompt(_ blocked: ChatWriteGuard.BlockedDuplicate, question: String,
                                          ledger: Ledger, book: TrialBook, side currentSide: TrialBook.Side, today: LocalDate) -> ChatStep? {
        let tx = blocked.write.transaction
        guard let existing = ledger.transactions.first(where: { $0.id == blocked.existingID }),
              ledger.duplicateChatTransaction(for: tx, in: [existing]) != nil,
              let account = ledger.accounts.first(where: { $0.id == tx.accountID }),
              QuickPhrase.statedAmounts(in: question) == [tx.amount.magnitude] else { return nil }
        let side = ledger.chatSide(of: tx)
        let daysAgo = LedgerBridge.days(from: tx.date, to: today)
        guard side == (namedSide(in: question, book: book) ?? currentSide), daysAgo >= 0 else { return nil }
        let phrase = QuickPhrase(name: tx.description, emoji: LedgerBridge.icon(for: tx.category ?? tx.description),
                                 amount: tx.amount.magnitude, kind: tx.amount.isIncome ? .income : .spend, shop: side == .biz)
        var draft = ChatDraft(phrase: phrase, account: account.name, category: tx.category, daysAgo: daysAgo, note: question)
        draft.referenceDay = Calendar.current.startOfDay(for: book.todayDate)
        draft.namedAccounts = [account.name]
        draft.blockedWrite = blocked.write
        draft.blockedMoney = ledger.chatMoney(for: tx)
        var prior = book.entries.first(where: { $0.id == existing.id }) ?? .init(
            id: existing.id, emoji: phrase.emoji, name: existing.category ?? "", meta: "", amount: ledger.baseAmount(existing),
            daysAgo: daysAgo, side: side, place: existing.description, account: ledger.accounts.first { $0.id == existing.accountID }?.name ?? "")
        prior.chatMoney = ledger.chatMoney(for: existing)
        return .skipDuplicate(draft, existing: prior)
    }

    static func similarItem(_ a: String, _ b: String) -> Bool {
        let first = MemorySearch.key(a).replacingOccurrences(of: " ", with: "")
        let second = MemorySearch.key(b).replacingOccurrences(of: " ", with: "")
        guard !first.isEmpty, !second.isEmpty else { return false }
        return first == second || (min(first.count, second.count) >= 2 && (first.contains(second) || second.contains(first)))
    }

    private static func next(_ input: ChatDraft, book: TrialBook) -> ChatStep {
        var draft = input
        let choices = book.chatAccountChoices(for: draft.phrase, anyDirection: draft.directionUnspecified).filter { !draft.deniedAccounts.contains($0) }
        if let account = draft.account, !choices.contains(account) { draft.account = nil }
        if draft.account == nil, draft.namedAccounts.isEmpty, draft.deniedAccounts.isEmpty, !draft.requiresAccountAnswer {
            draft.account = choices.count == 1 ? choices.first : book.learnedChatAccount(for: draft.phrase, choices: choices)
        }
        let missing = missingDetails(draft)
        if missing.contains(.direction) || missing.contains(.destination) {
            let options: [String]
            if missing.contains(.account) {
                options = Array(choices.prefix(4))
            } else if missing.contains(.destination) {
                let side: TrialBook.Side = draft.phrase.shop ? .biz : .life
                options = Array(book.transferTargets(side).map(\.name).filter { $0 != draft.account }.prefix(4))
            } else {
                options = []
            }
            return .ask(draft, missing: missing, choices: options)
        }
        if draft.accountIssue == nil, draft.approvedDuplicate == nil, let existing = book.sameDayEntry(for: draft.phrase, daysAgo: draft.daysAgo, account: draft.account) {
            return .skipDuplicate(draft, existing: existing)
        }
        if draft.account != nil { return .record(draft, duplicate: draft.approvedDuplicate) }
        if !choices.isEmpty || !draft.deniedAccounts.isEmpty || draft.accountIssue != nil {
            if draft.blockedWrite != nil {
                draft.blockedWrite = nil
                draft.blockedMoney = nil
                draft.approvedDuplicate = nil
            }
            return .ask(draft, missing: [.account], choices: Array(choices.prefix(4)))
        }
        return .explain(L10n.string("还没有可用的账户。请先添加一个账户再记。", in: draft.language))
    }

    private static func rebased(_ input: ChatDraft, now: Date, calendar: Calendar) -> ChatDraft {
        var draft = input
        let today = calendar.startOfDay(for: now)
        if let reference = draft.referenceDay {
            let elapsed = calendar.dateComponents([.day], from: reference, to: today).day ?? 0
            draft.daysAgo = max(0, draft.daysAgo + elapsed)
        }
        draft.referenceDay = today
        return draft
    }

    private static func recordedLine(_ last: Recorded, book: TrialBook, now: Date, calendar: Calendar, language: AppLanguage) -> String {
        let draft = rebased(last.draft, now: now, calendar: calendar)
        let entry = last.entryID.flatMap { id in book.entries.first { $0.id == id } }
        if last.entryID != nil, entry == nil {
            return L10n.string("刚才那笔流水现在不在账本里。", in: language)
        }
        let name = entry.map { $0.place.isEmpty ? $0.name : $0.place } ?? draft.phrase.name
        let amount = entry?.chatMoney?.formatted ?? draft.chatMoney(in: book)?.formatted
            ?? (entry?.amount.magnitude ?? draft.phrase.amount).formatted
        let daysAgo = entry?.daysAgo ?? draft.daysAgo
        let day = QuickDate.label(daysAgo: daysAgo, today: now, calendar: calendar, language: language)
        let account = entry?.account ?? draft.account
        let line = [day, "\(name) \(amount)", account].compactMap { $0 }.joined(separator: " · ")
        return L10n.string("刚才已入账 · \(line)", in: language)
    }

    public static func replyLanguage(for text: String, pending: ChatPending? = nil, lastRecorded: Recorded? = nil) -> AppLanguage {
        language(of: text) ?? pending?.draft.language ?? lastRecorded?.draft.language ?? .zhHans
    }

    fileprivate static func language(of text: String) -> AppLanguage? {
        if text.range(of: #"\p{Han}"#, options: .regularExpression) != nil { return .zhHans }
        let key = MemorySearch.key(text)
        let spanish = QuickPhrase.spanishItems.map(\.0) + ["ayer", "hoy", "anoche", "efectivo", "tarjeta", "deshacer", "registrar", "pagado", "pagué", "cambia", "corrige", "qué pasó", "negocio", "noviembre"]
        if text.contains("¿") || text.range(of: #"[áéíóúñü]"#, options: [.regularExpression, .caseInsensitive]) != nil
            || spanish.contains(where: { QuickPhrase.wordRange(MemorySearch.key($0), in: key) != nil }) { return .es }
        guard key.contains(where: \.isLetter) else { return nil }
        return NLLanguageRecognizer.dominantLanguage(for: text) == .spanish ? .es : .en
    }
}

extension Ledger {
    public mutating func recordConfirmedChatDuplicate(_ write: ChatWriteGuard.EntryWrite, author: String) throws -> ChangeRecord {
        let tx = write.transaction
        guard tx.countsAsIncomeOrExpense, !tx.isTransfer, !transactions.contains(where: { $0.id == tx.id }),
              tx.category.map({ isChatCategory($0, income: tx.amount.isIncome, bookID: tx.bookID) }) ?? true else {
            throw TrialError("没记成，账本没动。")
        }
        return try write.apply(to: &self, author: author)
    }

    public func chatSide(of tx: Transaction) -> TrialBook.Side {
        books.first(where: { $0.id == tx.bookID })?.isBusiness == true ? .biz : .life
    }

    public func duplicateChatTransaction(for incoming: Transaction, in candidates: [Transaction]) -> Transaction? {
        guard incoming.countsAsIncomeOrExpense, !incoming.isTransfer else { return nil }
        let side = chatSide(of: incoming)
        let amount = baseAmount(incoming)
        return candidates.first {
            $0.id != incoming.id && $0.countsAsIncomeOrExpense && !$0.isTransfer
                && $0.date == incoming.date && chatSide(of: $0) == side && baseAmount($0) == amount
                && ChatEntryFlow.similarItem($0.description, incoming.description)
        }
    }
}
