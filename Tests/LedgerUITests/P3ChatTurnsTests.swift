import XCTest
@testable import FinanceCore
@testable import LedgerUI

/// iPhone 问夏夏的记账回合（P3ChatTurns）。全是编的数，只在内存里的试用账本上写，不碰正式账本。
@MainActor
final class P3ChatTurnsTests: XCTestCase {
    private final class Writer: P3ChatWriter {
        var ledger: TrialLedger
        init(_ book: TrialBook) { ledger = TrialLedger(book: book) }
        var book: TrialBook { ledger.book }
        func chatWrite(_ summary: L10nText, kind: ChangeRecord.Kind, _ body: (inout TrialBook) throws -> Void) -> UUID? {
            (try? ledger.apply(kind, L10n.string(summary, in: .zhHans), author: "测试", body))?.id
        }
        func canUndo(_ change: UUID) -> Bool { ledger.canUndo(change) }
        func chatUndo(_ change: UUID) -> Bool {
            guard ledger.canUndo(change) else { return false }
            return (try? ledger.undo(change)) != nil
        }
    }

    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Madrid")!
        return c
    }()
    /// 2026-11-29 凌晨 03:26（和 ming 看到问题的那一刻同一个钟点）
    private var night: Date { calendar.date(from: DateComponents(year: 2026, month: 11, day: 29, hour: 3, minute: 26))! }
    private func euros(_ s: String) -> Money { Money(parsing: s)! }

    private func account(_ name: String) -> TrialBook.Account {
        .init(emoji: "💶", name: name, note: "", balance: euros("500"), kind: .own, block: .daily)
    }

    private func makeWriter(_ names: [String]) -> Writer {
        var book = TrialBook.demo
        book.accounts = names.map(account)
        book.entries = []
        book.todayDay = 29
        return Writer(book)
    }

    private func say(_ text: String, _ turns: inout P3ChatTurns, _ writer: Writer) -> P3ChatReply? {
        turns.take(turns.step(text, book: writer.book, now: night, calendar: calendar), writer: writer)
    }

    #if os(iOS)
    func testPhoneChatUsesTheSelectedBookUnlessTheMessageNamesASide() throws {
        let state = P3State()
        state.switchSide(.biz)
        for (message, expectedSide) in [("咖啡 3", TrialBook.Side.biz), ("个人午饭 8", .life), ("自己买了奶茶 4", .life)] {
            state.chatSend(message)
            if let account = state.chat.messages.last?.reply?.chips.first { state.chatSend(account) }
            let id = try XCTUnwrap(state.chat.messages.last?.reply?.entryID)
            XCTAssertEqual(state.book.entries.first { $0.id == id }?.side, expectedSide, message)
        }
        state.switchSide(.life)
        for (message, expectedSide) in [("咖啡 3", TrialBook.Side.life), ("进货 12", .biz), ("进的货 13", .biz), ("店里咖啡 14", .biz)] {
            state.chatSend(message)
            if let account = state.chat.messages.last?.reply?.chips.first { state.chatSend(account) }
            let id = try XCTUnwrap(state.chat.messages.last?.reply?.entryID)
            XCTAssertEqual(state.book.entries.first { $0.id == id }?.side, expectedSide, message)
        }
    }
    #endif

    func testPhoneForeignCurrencyDuplicateAndEntryCardsShowBothAmounts() throws {
        let day = LocalDate(night, calendar: calendar)
        var ledger = Ledger.fresh
        ledger.currency.rates = ["USD": [.init(date: day, perEUR: 1.25)]]
        ledger.accounts = [.init(id: "cash", name: "Cash", kind: .cash, currency: "USD")]
        ledger.transactions = [.init(date: day, amount: -euros("18"), description: "咖啡", accountID: "cash", bookID: "personal")]
        let writer = Writer(LedgerBridge.snapshot(of: ledger, today: day))
        var turns = P3ChatTurns()
        let duplicate = try XCTUnwrap(say("今天咖啡 18 Cash", &turns, writer))
        XCTAssertTrue(duplicate.isDuplicatePrompt, duplicate.text)
        let recorded = try XCTUnwrap(say("还是记上", &turns, writer))
        for reply in [duplicate, recorded] {
            XCTAssertTrue(reply.text.contains("18,00 US$"), reply.text)
            XCTAssertTrue(reply.text.contains("14,40 €"), reply.text)
            XCTAssertFalse(reply.text.contains("18,00 €"), reply.text)
        }
        XCTAssertNotNil(recorded.changeID)
    }

    func testEnglishChatReplyAndDuplicateChoice() throws {
        let language = L10n.choice
        defer { L10n.choice = language }
        L10n.choice = .es
        let writer = makeWriter(["Cash", "Card"])
        var turns = P3ChatTurns()

        let ask = try XCTUnwrap(say("dinner 8", &turns, writer))
        XCTAssertTrue(ask.text.contains("yesterday"), ask.text)
        XCTAssertTrue(ask.text.contains("Which account did you pay from?"), ask.text)
        XCTAssertEqual(ask.chips, ["Cash", "Card"])
        let recorded = try XCTUnwrap(say("Cash", &turns, writer))
        XCTAssertTrue(recorded.text.contains("Recorded"), recorded.text)
        XCTAssertTrue(recorded.text.contains("Cash"), recorded.text)
        let duplicate = try XCTUnwrap(say("dinner 8 Cash", &turns, writer))
        XCTAssertTrue(duplicate.text.contains("duplicate"), duplicate.text)
        let action = try XCTUnwrap(duplicate.chips.first)
        XCTAssertEqual(duplicate.chipTitle(action), "Record anyway")
        XCTAssertNotNil(say(action, &turns, writer)?.changeID)
    }

    func testOwnerSequenceRecordsAsksOnceExplainsSkipsDuplicateEditsAndUndoes() throws {
        let writer = makeWriter(["现金"])
        var turns = P3ChatTurns()

        // 1. 「午饭 12,5」只有一个能付钱的账户：马上记，回话就是记好的那句，能撤销
        let lunch = try XCTUnwrap(say("午饭 12,5", &turns, writer))
        XCTAssertNotNil(lunch.changeID)
        XCTAssertNotNil(lunch.entryID)
        XCTAssertTrue(lunch.text.contains("午饭"), lunch.text)
        XCTAssertFalse(lunch.dayInferred)
        XCTAssertEqual(writer.book.entries.count, 1)

        // 2. 再加一张卡：03:26 的「晚饭 20」只问一次账户，用胶囊列出（按用过的次数排），不写账
        writer.ledger.patch { $0.accounts.append(self.account("日常卡")) }
        let ask = try XCTUnwrap(say("晚饭 20", &turns, writer))
        XCTAssertEqual(ask.chips, ["现金", "日常卡"])
        XCTAssertNil(ask.changeID)
        XCTAssertTrue(ask.text.contains("昨天"), "凌晨的晚饭记在昨天，一起说清：\(ask.text)")
        XCTAssertFalse(ask.text.contains("哪天"))
        XCTAssertNotNil(turns.pending)
        XCTAssertEqual(writer.book.entries.count, 1)

        // 3. 「?」照着这一笔解释还差什么，那一笔还等着
        let waiting = try XCTUnwrap(say("?", &turns, writer))
        XCTAssertTrue(waiting.text.contains("账户"), waiting.text)
        XCTAssertNotNil(turns.pending)

        // 4. 答「现金」（点胶囊也是这句）：一定记上，记在昨天
        let dinner = try XCTUnwrap(say("现金", &turns, writer))
        XCTAssertNotNil(dinner.changeID)
        XCTAssertTrue(dinner.dayInferred, "显示「记在昨天 · 改」")
        XCTAssertNil(turns.pending)
        let dinnerEntry = try XCTUnwrap(writer.book.entries.first { $0.id == dinner.entryID })
        XCTAssertEqual(dinnerEntry.daysAgo, 1)
        XCTAssertEqual(dinnerEntry.account, "现金")
        XCTAssertEqual(dinnerEntry.amount, -euros("20"))

        // 5. 再说「?」：说刚才记了什么，都是账本里的数
        let explained = try XCTUnwrap(say("?", &turns, writer))
        for fact in ["昨天", "晚饭", "现金", euros("20").formatted] { XCTAssertTrue(explained.text.contains(fact), explained.text) }

        // 6. 同一天同样的晚饭：像是重复，跳过，给「还是记上」
        let dup = try XCTUnwrap(say("晚饭 20 现金", &turns, writer))
        XCTAssertTrue(dup.text.hasPrefix("像是重复"), dup.text)
        XCTAssertTrue(dup.text.hasSuffix("跳过了"), dup.text)
        XCTAssertEqual(dup.chips, ["还是记上"])
        XCTAssertNil(dup.changeID)
        XCTAssertEqual(writer.book.entries.count, 2)
        let anyway = try XCTUnwrap(say("还是记上", &turns, writer))
        XCTAssertNotNil(anyway.changeID)
        XCTAssertEqual(writer.book.entries.count, 3)

        // 7. 「刚才那笔改成 15」：改的是刚记的那笔，走改动记录
        let edited = try XCTUnwrap(say("刚才那笔改成 15", &turns, writer))
        XCTAssertEqual(edited.entryID, anyway.entryID)
        XCTAssertNotNil(edited.changeID)
        XCTAssertEqual(writer.book.entries.first { $0.id == anyway.entryID }?.amount, -euros("15"))
        XCTAssertEqual(turns.lastRecorded?.draft.phrase.amount, euros("15"))

        // 8. 撤销改金额后，原流水仍可继续改，也可撤销它的入账。
        let undone = try XCTUnwrap(say("撤销", &turns, writer))
        XCTAssertTrue(undone.text.hasPrefix("撤销了"), undone.text)
        XCTAssertEqual(writer.book.entries.first { $0.id == anyway.entryID }?.amount, -euros("20"))
        XCTAssertEqual(turns.lastRecorded?.entryID, anyway.entryID)
        let reedited = try XCTUnwrap(say("刚才那笔改成 16", &turns, writer))
        XCTAssertEqual(reedited.entryID, anyway.entryID)
        XCTAssertEqual(writer.book.entries.first { $0.id == anyway.entryID }?.amount, -euros("16"))
        XCTAssertTrue(turns.undoTapped(try XCTUnwrap(reedited.changeID), writer: writer))
        XCTAssertEqual(turns.lastRecorded?.entryID, anyway.entryID)
        _ = try XCTUnwrap(say("撤销", &turns, writer))
        XCTAssertNil(turns.lastRecorded)
        XCTAssertFalse(writer.book.entries.contains { $0.id == anyway.entryID })
        let nothing = try XCTUnwrap(say("撤销", &turns, writer))
        XCTAssertNil(nothing.changeID)
        XCTAssertTrue(nothing.text.contains("没有可以撤销"), nothing.text)
    }

    func testUndoRightAfterRecordingRemovesTheEntryAndTheButtonDoesTheSame() throws {
        let writer = makeWriter(["现金"])
        var turns = P3ChatTurns()
        _ = try XCTUnwrap(say("咖啡 3,5", &turns, writer))
        XCTAssertEqual(writer.book.entries.count, 1)
        _ = try XCTUnwrap(say("撤销", &turns, writer))
        XCTAssertTrue(writer.book.entries.isEmpty)

        let again = try XCTUnwrap(say("咖啡 3,5", &turns, writer))
        let change = try XCTUnwrap(again.changeID)
        XCTAssertTrue(turns.undoTapped(change, writer: writer))
        XCTAssertTrue(writer.book.entries.isEmpty)
        XCTAssertNil(turns.lastRecorded)
        XCTAssertFalse(turns.undoTapped(change, writer: writer), "撤过的不能再撤")
    }

    func testNewTurnCannotInvalidateActiveModelResponse() throws {
        let writer = makeWriter(["现金", "日常卡"])
        var turns = P3ChatTurns()
        var queue = P3ChatQueue<String>()
        queue.append("图书 9")
        let earlier = try XCTUnwrap(queue.next())
        queue.append("现金")
        queue.append("晚饭 20")
        XCTAssertNil(queue.next(), "下一句要等模型完成")
        let model = ChatUnderstanding(intent: .record, amountText: "9", name: "书", kind: .spend)
        let first = turns.step(earlier, book: writer.book, now: night, understood: model, calendar: calendar)
        XCTAssertNotNil(turns.take(first, writer: writer))
        queue.finish()
        let account = try XCTUnwrap(queue.next())
        XCTAssertEqual(account, "现金")
        XCTAssertNotNil(say(account, &turns, writer)?.changeID)
        XCTAssertEqual(writer.book.entries.first?.place, "书")
        queue.finish()
        XCTAssertEqual(queue.next(), "晚饭 20")
    }

    func testPhoneDateEditIsUndoableWithoutReplacingTheEntry() throws {
        let writer = makeWriter(["现金"])
        var turns = P3ChatTurns()
        let reply = try XCTUnwrap(say("晚饭 8", &turns, writer))
        let original = try XCTUnwrap(writer.book.entries.first)
        let updated = try XCTUnwrap(turns.moveToToday(reply, writer: writer))
        XCTAssertEqual(updated.entryID, original.id)
        XCTAssertFalse(updated.dayInferred)
        XCTAssertEqual(writer.book.entries.first?.daysAgo, 0)
        XCTAssertEqual(writer.ledger.changes.count, 2)
        XCTAssertTrue(turns.undoTapped(try XCTUnwrap(updated.changeID), writer: writer))
        XCTAssertEqual(writer.book.entries.first, original)
    }

    func testPendingSurvivesAQuestionAndNonEntriesPassToTheChat() throws {
        let writer = makeWriter(["现金", "日常卡"])
        var turns = P3ChatTurns()
        _ = try XCTUnwrap(say("午饭 12,5", &turns, writer))
        XCTAssertNotNil(turns.pending)
        // 不是记账的一句交给原来的聊天，那一笔接着等（换模型也是这份状态）
        XCTAssertNil(say("这个值得买吗 200", &turns, writer))
        XCTAssertNotNil(turns.pending)
        let done = try XCTUnwrap(say("日常卡", &turns, writer))
        XCTAssertNotNil(done.changeID)
        XCTAssertEqual(writer.book.entries.first?.account, "日常卡")
    }
}
