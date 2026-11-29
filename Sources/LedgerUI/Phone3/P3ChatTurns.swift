import FinanceCore
import Foundation

// iPhone 问夏夏的记账回合（不分平台，Mac 上也能跑测试）。
// 每句先交给 FinanceCore 的 ChatEntryFlow.step；这里只按结果写账、拼回话，规则不在这里另写一套。
// 写账、撤销都交给 P3ChatWriter（iPhone 上是 P3State 的 change / undo：改动记录、作者、能撤销）。

/// 能写账的那一方。写成功返回这次改动的编号，没写成返回 nil（错误由它自己提示）。
@MainActor
protocol P3ChatWriter: AnyObject {
    var book: TrialBook { get }
    func chatWrite(_ summary: L10nText, kind: ChangeRecord.Kind, _ body: (inout TrialBook) throws -> Void) -> UUID?
    func canUndo(_ change: UUID) -> Bool
    func chatUndo(_ change: UUID) -> Bool
}

/// 一个回合要说的话。界面照这个画：记好的那句 + 撤销、要选账户的几个胶囊、重复时的「还是记上」。
struct P3ChatReply: Equatable {
    var text: String
    /// 点一下就当用户说了这句（账户名、「还是记上」）。
    var chips: [String] = []
    var isDuplicatePrompt = false
    var language: AppLanguage = .zhHans
    func localized(_ text: L10nText) -> String { L10n.string(text, in: language) }
    func chipTitle(_ answer: String) -> String { isDuplicatePrompt ? localized("还是记上") : answer }
    /// 这一回合写进账本的那一笔：显示「已入账」、能撤销。
    var entryID: UUID?
    var changeID: UUID?
    /// 凌晨说的晚饭，默认记在昨天：显示「记在昨天 · 改」。
    var dayInferred = false
}

/// 对话里接着用的两样（只在内存里，换模型也不清）：等着补账户 / 等着确认重复的那一笔，和刚记的那一笔。
struct P3ChatTurns: Equatable {
    var pending: ChatPending?
    var lastRecorded: ChatEntryFlow.Recorded?
    func language(for text: String) -> AppLanguage {
        ChatEntryFlow.replyLanguage(for: text, pending: pending, lastRecorded: lastRecorded)
    }

    func step(_ text: String, book: TrialBook, side: TrialBook.Side = .life, now: Date = Date(), understood: ChatUnderstanding? = nil,
              calendar: Calendar = .current, sentAt: Date? = nil) -> ChatStep {
        ChatEntryFlow.step(text, pending: pending, lastRecorded: lastRecorded, book: book, side: side, now: now,
                           understood: understood, calendar: calendar, sentAt: sentAt)
    }

    /// 按 step 的结果做。`.pass` 返回 nil，交给原来的聊天（要不要买、算好的数、OpenRouter）。
    @MainActor
    mutating func take(_ step: ChatStep, writer: P3ChatWriter, language: AppLanguage = .zhHans) -> P3ChatReply? {
        func line(_ text: L10nText) -> String { L10n.string(text, in: language) }
        switch step {
        case .pass:
            return nil
        case .explain(let text):
            return P3ChatReply(text: text, language: language)
        case .ask(let draft, let missing, let choices):
            pending = step.pending
            let question = ChatEntryFlow.detailQuestion(missing, language: draft.language) ?? Self.askLine(draft, today: writer.book.todayDate)
            let text = [draft.accountIssue, question].compactMap { $0 }.joined(separator: " ")
            return P3ChatReply(text: text, chips: choices, language: draft.language)
        case .skipDuplicate(let draft, let existing):
            pending = step.pending
            let name = existing.place.isEmpty ? existing.name : existing.place
            let day = QuickDate.label(daysAgo: draft.daysAgo, today: writer.book.todayDate, language: draft.language)
            let amount = existing.chatMoney?.formatted ?? existing.amount.magnitude.formatted
            return P3ChatReply(text: L10n.string("像是重复：\(day)已有 \(name) \(amount) · \(existing.account)，跳过了", in: draft.language),
                               chips: [ChatEntryFlow.recordAnyway], isDuplicatePrompt: true, language: draft.language)
        case .record(let draft, _):
            return record(draft, writer: writer)
        case .edit(let amount):
            return edit(amount, writer: writer, language: language)
        case .undo:
            guard let last = lastRecorded, let change = last.changeID else {
                return P3ChatReply(text: line("这段对话里还没有可以撤销的入账。"))
            }
            let book = writer.book
            let amount = last.entryID.flatMap { entryID in book.entries.first { $0.id == entryID }?.chatMoney?.formatted }
                ?? last.draft.chatMoney(in: book)?.formatted ?? last.draft.phrase.amount.formatted
            guard undoTapped(change, writer: writer) else { return P3ChatReply(text: line("这一笔撤不了了。")) }
            pending = nil
            return P3ChatReply(text: line("撤销了 · \(last.draft.phrase.name) \(amount)"))
        }
    }

    /// 气泡和文字指令都从撤销后的账本恢复上下文。
    @MainActor
    mutating func undoTapped(_ change: UUID, writer: P3ChatWriter) -> Bool {
        guard writer.chatUndo(change) else { return false }
        restoreLastEntry(in: writer.book, canUndo: writer.canUndo)
        return true
    }

    mutating func restoreLastEntry(in book: TrialBook, canUndo: (UUID) -> Bool) {
        lastRecorded = lastRecorded?.afterUndo(in: book, canUndo: canUndo)
    }

    @MainActor
    private mutating func record(_ draft: ChatDraft, writer: P3ChatWriter) -> P3ChatReply? {
        func line(_ text: L10nText) -> String { L10n.string(text, in: draft.language) }
        // 先在副本上试一次：拿到要说的那句，也先知道记不记得上
        var trial = writer.book
        let summary: L10nText
        do { summary = try trial.recordSummary(draft) }
        catch let e as TrialError { return P3ChatReply(text: line(L10nText(key: e.message))) }
        catch { return P3ChatReply(text: line("没记上，再试一次")) }
        let before = Set(writer.book.entries.map(\.id))
        guard let change = writer.chatWrite(summary, kind: Self.kind(of: draft.phrase), { _ = try $0.record(draft) }) else {
            return P3ChatReply(text: line("没记上，再试一次"))
        }
        let entry = writer.book.entries.first { !before.contains($0.id) }?.id
        lastRecorded = ChatEntryFlow.Recorded(draft: draft, entryID: entry, changeID: change)
        pending = nil
        return P3ChatReply(text: line(summary), language: draft.language, entryID: entry, changeID: change, dayInferred: draft.dayInferred && draft.daysAgo == 1)
    }

    @MainActor
    private mutating func edit(_ amount: Money, writer: P3ChatWriter, language: AppLanguage) -> P3ChatReply? {
        func line(_ text: L10nText) -> String { L10n.string(text, in: language) }
        guard var last = lastRecorded, let id = last.entryID else { return P3ChatReply(text: line("这段对话里没有可以改金额的流水。")) }
        let name = writer.book.entries.first { $0.id == id }.map { $0.place.isEmpty ? $0.name : $0.place } ?? last.draft.phrase.name
        let summary: L10nText = "改好了 · \(name) \(amount.formatted)"
        guard let change = writer.chatWrite(summary, kind: .edit, { try $0.editChatEntry(id, amount: amount) }) else { return nil }
        last.draft.phrase.amount = amount
        last.noteChange(change)
        lastRecorded = last
        pending = nil
        return P3ChatReply(text: line(summary), language: language, entryID: id, changeID: change)
    }

    @MainActor
    mutating func moveToToday(_ reply: P3ChatReply, writer: P3ChatWriter) -> P3ChatReply? {
        guard reply.dayInferred, let entry = reply.entryID else { return nil }
        let summary: L10nText = "改记在今天"
        guard let change = writer.chatWrite(summary, kind: .edit, { try $0.editChatEntry(entry, daysAgo: 0) }) else { return nil }
        if lastRecorded?.entryID == entry {
            lastRecorded?.draft.daysAgo = 0
            lastRecorded?.draft.dayInferred = false
            lastRecorded?.noteChange(change)
        }
        var updated = reply
        updated.text = reply.localized(summary) + " · " + reply.text
        updated.changeID = change
        updated.dayInferred = false
        return updated
    }

    static func kind(of phrase: QuickPhrase) -> ChangeRecord.Kind {
        switch phrase.kind {
        case .spend, .income: .add
        case .repay: .repay
        default: .transfer
        }
    }

    /// 只缺账户：一次问完，并说明这一笔已经推断出的日期。
    static func askLine(_ draft: ChatDraft, today: Date) -> String {
        func line(_ text: L10nText) -> String { L10n.string(text, in: draft.language) }
        let q = draft.phrase
        let what = "\(q.name) \(q.amount.formatted)"
        let day = QuickDate.label(daysAgo: draft.daysAgo, today: today, language: draft.language)
        let dated = draft.daysAgo > 0 ? line("\(what)，记在\(day.lowercased())") : what
        switch q.kind {
        case .income, .borrow, .repaidToMe: return line("\(dated)。进哪个账户？")
        default: return line("\(dated)。用哪个账户付的？")
        }
    }
}


/// 一次只取出一条待发消息，回答送达后才处理下一条。
struct P3ChatQueue<Message> {
    private var pending: [Message] = []
    private(set) var isProcessing = false

    mutating func append(_ message: Message) { pending.append(message) }

    mutating func next() -> Message? {
        guard !isProcessing, !pending.isEmpty else { return nil }
        isProcessing = true
        return pending.removeFirst()
    }

    mutating func finish() { isProcessing = false }
}
