import XCTest
@testable import FinanceCore

final class ChatEntryFlowTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Madrid")!
        return calendar
    }()
    private var night: Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: 29, hour: 3, minute: 26))!
    }
    private let today = LocalDate(year: 2026, month: 11, day: 29)
    private func euros(_ text: String) -> Money { Money(parsing: text)! }

    private func account(_ name: String, kind: TrialBook.Account.Kind = .own, block: TrialBook.Account.Block = .daily) -> TrialBook.Account {
        .init(emoji: "💶", name: name, note: "", balance: euros("500"), kind: kind, block: block)
    }

    private func book(_ accounts: [TrialBook.Account]) -> TrialBook {
        var book = TrialBook.demo
        book.accounts = accounts
        book.entries = []
        book.todayDay = today.day
        return book
    }

    private func step(_ text: String, _ book: TrialBook, pending: ChatPending? = nil,
                      last: ChatEntryFlow.Recorded? = nil, understood: ChatUnderstanding? = nil, now: Date? = nil) -> ChatStep {
        ChatEntryFlow.step(text, pending: pending, lastRecorded: last, book: book,
                           now: now ?? night, understood: understood, calendar: calendar)
    }

    func testOwnerConversationAsksOnceAndExplainsFromTheRecordedEntry() throws {
        var book = book([account("现金")])
        guard case .record(let lunch, nil) = step("帮我记一笔：午饭 12,5", book) else { return XCTFail("完整的一笔立即记") }
        XCTAssertEqual(lunch.phrase.name, "午饭")
        XCTAssertEqual(lunch.phrase.amount, euros("12,5"))
        XCTAssertEqual(lunch.daysAgo, 0)
        XCTAssertFalse(lunch.dayInferred)
        try book.record(lunch)

        // 加一张卡后，晚饭确实有两个可用账户。
        book.accounts.append(account("日常卡"))
        let ask = step("晚饭 20", book)
        guard case .ask(let dinner, [.account], let choices) = ask else { return XCTFail("只问账户") }
        XCTAssertEqual(choices, ["现金", "日常卡"])
        XCTAssertEqual(dinner.daysAgo, 1)
        XCTAssertTrue(dinner.dayInferred)
        guard case .explain(let waiting) = step("?", book, pending: ask.pending) else { return XCTFail() }
        XCTAssertTrue(waiting.contains("账户"))
        XCTAssertFalse(waiting.contains("哪天"))
        guard case .record(let filled, nil) = step("现金", book, pending: ask.pending) else { return XCTFail("答完账户立即记") }
        XCTAssertEqual(filled.account, "现金")
        XCTAssertEqual(filled.daysAgo, 1)
        try book.record(filled)
        let entry = try XCTUnwrap(book.entries.first)
        let last = ChatEntryFlow.Recorded(draft: filled, entryID: entry.id)
        guard case .explain(let reply) = step("?", book, last: last) else { return XCTFail() }
        for fact in ["昨天", "晚饭", "现金", euros("20").formatted] {
            XCTAssertTrue(reply.contains(fact), reply)
        }
        XCTAssertEqual(book.entries.count, 2)
    }

    func testTypedAccountBeyondTheTopFourAndDateStaysPutAcrossMidnight() {
        var book = book(["第一张", "第二张", "第三张", "第四张", "第五张"].map { account($0) })
        book.entries = [.init(emoji: "🧾", name: "测试", meta: "", amount: -euros("2"), account: "第四张")]
        let ask = step("今天晚饭 23", book)
        guard case .ask(_, [.account], let choices) = ask else { return XCTFail() }
        XCTAssertEqual(choices, ["第四张", "第一张", "第二张", "第三张"])
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: night)!
        guard case .record(let entry, nil) = step("用第五张付的", book, pending: ask.pending, now: tomorrow) else { return XCTFail() }
        XCTAssertEqual(entry.account, "第五张")
        XCTAssertEqual(entry.daysAgo, 1)
        XCTAssertFalse(entry.dayInferred)
    }

    func testNewEntryWhileWaitingCanNameItsOwnAccount() {
        let book = book([account("现金"), account("日常卡")])
        let ask = step("晚饭 20", book)
        guard case .record(let lunch, nil) = step("午饭 18 日常卡", book, pending: ask.pending) else { return XCTFail() }
        XCTAssertEqual(lunch.phrase.name, "午饭")
        XCTAssertEqual(lunch.phrase.amount, euros("18"))
        XCTAssertEqual(lunch.daysAgo, 0)
        XCTAssertEqual(lunch.account, "日常卡")
    }

    func testDuplicateMatchesDateSideSignedAmountAndSimilarNameWithExplicitOverride() throws {
        var book = book([account("现金"), account("日常卡")])
        try book.record(name: "餐饮", emoji: "🍜", amount: euros("20"), account: "日常卡", place: "晚饭外卖", daysAgo: 1)
        let original = try XCTUnwrap(book.entries.first)
        let skip = step("晚饭 20", book)
        guard case .skipDuplicate(let draft, let existing) = skip else { return XCTFail() }
        XCTAssertEqual(existing.id, original.id)
        XCTAssertNil(draft.account, "未选账户也能去重")
        XCTAssertEqual(book.entries.count, 1)
        let override = step("还是记上", book, pending: skip.pending)
        guard case .ask(_, [.account], _) = override else { return XCTFail() }
        guard case .record(let filled, let duplicate?) = step("现金", book, pending: override.pending) else { return XCTFail() }
        XCTAssertEqual(duplicate.id, original.id)
        try book.record(filled)
        XCTAssertEqual(book.entries.count, 2)
        for text in ["今天晚饭 20 现金", "昨天午饭 20 现金", "晚饭 21 现金", "收到晚饭 20 现金"] {
            guard case .record(_, nil) = step(text, book) else { return XCTFail(text) }
        }
    }

    func testEditAndUndoUseExistingChangesAndOnlyTheLastChatEntry() throws {
        var ledger = DemoData.make(endingOn: today)
        let before = LedgerBridge.snapshot(of: ledger, today: today)
        let pay = try XCTUnwrap(before.accounts(for: .pay).first { $0.kind == .own }?.name)
        let name = "测试点心"
        let draft = ChatDraft(phrase: .init(name: name, emoji: "🥐", amount: euros("16")), account: pay)
        var after = before
        try after.record(draft)
        let id = try XCTUnwrap(after.entries.first?.id)
        let added = try LedgerBridge.apply(before: before, after: after, to: &ledger, today: today, author: "测试")
        let last = ChatEntryFlow.Recorded(draft: draft, entryID: id, changeID: added.last?.id)
        let snapshot = LedgerBridge.snapshot(of: ledger, today: today)
        XCTAssertEqual(step("刚才那笔改成 15", snapshot, last: last), .edit(euros("15")))
        XCTAssertEqual(step("撤销", snapshot, last: last), .undo)
        XCTAssertEqual(step("undo", snapshot, last: last), .undo)
        XCTAssertEqual(step("deshacer", snapshot, last: last), .undo)
        XCTAssertEqual(step("跑步 15", snapshot, last: last, understood: .init(intent: .undo)), .pass)
        XCTAssertEqual(step("跑步 15", snapshot, last: last, understood: .init(intent: .edit, amountText: "15")), .pass)
        var edited = snapshot
        try edited.editChatEntry(id, amount: euros("15"))
        let changed = try LedgerBridge.apply(before: snapshot, after: edited, to: &ledger, today: today, author: "测试")
        let change = try XCTUnwrap(changed.last)
        XCTAssertEqual(change.kind, .edit)
        XCTAssertEqual(change.author, "测试")
        XCTAssertEqual(ledger.transactions.first { $0.id == id }?.amount, -euros("15"))
        try ledger.undo(changeID: change.id, author: "测试")
        XCTAssertEqual(ledger.transactions.first { $0.id == id }?.amount, -euros("16"))
        try ledger.undo(changeID: XCTUnwrap(last.changeID), author: "测试")
        XCTAssertFalse(ledger.transactions.contains { $0.id == id })
        XCTAssertThrowsError(try edited.editChatEntry(UUID(), amount: euros("15")))
        guard case .explain = step("刚才那笔改成 15", snapshot) else { return XCTFail("不能改非聊天流水") }
    }

    func testTransferAndLoanKeepTheirKindsAndStayOutOfIncomeAndExpenses() throws {
        var book = book([account("现金"), account("储蓄", block: .emergency)])
        let month = book.month
        guard case .record(let transfer, nil) = step("从现金转 40 到储蓄", book) else { return XCTFail() }
        XCTAssertEqual(transfer.phrase.kind, .transfer(to: "储蓄"))
        try book.record(transfer)
        guard case .record(let loan, nil) = step("向测试员借了 30", book) else { return XCTFail() }
        XCTAssertEqual(loan.phrase.kind, .borrow(from: "测试员"))
        try book.record(loan)
        guard case .record(let lend, nil) = step("借给测试乙 25", book) else { return XCTFail() }
        XCTAssertEqual(lend.phrase.kind, .lend(to: "测试乙"))
        try book.record(lend)
        XCTAssertEqual(book.account("现金")?.balance, euros("465"))
        XCTAssertEqual(book.month.spentTotal, month.spentTotal)
        XCTAssertEqual(book.month.income, month.income)
        XCTAssertTrue(book.entries.isEmpty)
    }

    func testStockPurchaseUsesTheShopAccount() throws {
        var book = book([account("现金"), account("店现", kind: .shop)])
        guard case .record(let stock, nil) = step("进货 200", book) else { return XCTFail() }
        XCTAssertTrue(stock.phrase.shop)
        XCTAssertEqual(stock.account, "店现")
        try book.record(stock)
        XCTAssertEqual(book.entries.first?.side, .biz)
        XCTAssertEqual(book.entries.first?.name, "进货")
        XCTAssertEqual(book.account("现金")?.balance, euros("500"))
        book.showBiz = false
        guard case .explain = step("进货 201", book) else { return XCTFail("不应记进生活账本") }
    }

    func testShopLoanStaysInTheBusinessLedger() throws {
        var ledger = DemoData.make(endingOn: today)
        let before = LedgerBridge.snapshot(of: ledger, today: today)
        let pay = try XCTUnwrap(before.accounts(for: .receive, side: .biz).first?.name)
        guard case .record(let loan, nil) = step("店里向测试新债方借了 35 \(pay)", before) else { return XCTFail() }
        XCTAssertEqual(loan.phrase.kind, .borrow(from: "测试新债方"))
        var after = before
        try after.record(loan)
        _ = try LedgerBridge.apply(before: before, after: after, to: &ledger, today: today, author: "测试")
        XCTAssertEqual(ledger.debts.last?.bookID, ledger.books.first { $0.isBusiness }?.id)
        XCTAssertEqual(ledger.transactions.last?.flow, .debt)
    }

    func testAccountNameDigitsAreNotAnAmount() {
        let book = book([account("N26"), account("现金")])
        guard case .record(let lunch, nil) = step("N26 午饭 15", book) else { return XCTFail() }
        XCTAssertEqual(lunch.account, "N26")
        XCTAssertEqual(lunch.phrase.amount, euros("15"))
        XCTAssertEqual(step("N26 午饭", book), .pass)
    }

    func testQuestionsPlansAndCountsPassEvenAfterModelUnderstanding() {
        let book = book([account("现金")])
        let suggestions = [
            ("晚饭吃了2个苹果", "2"), ("如果晚饭花了 23,6，这个月还够吗？", "23,6"),
            ("这个值得买吗 200", "200"), ("Can I afford dinner for 20?", "20"),
            ("¿Puedo pagar una cena de 20?", "20"), ("这个月工资 3000 够不够", "3000"),
            ("I'll buy dinner tomorrow for 20", "20"),
        ]
        for (text, amount) in suggestions {
            XCTAssertEqual(step(text, book), .pass, text)
            let understood = ChatUnderstanding(intent: .record, amountText: amount, name: "晚饭", kind: .spend)
            XCTAssertEqual(step(text, book, understood: understood), .pass, text)
        }
    }

    func testEnglishAndSpanishAndModelFallback() throws {
        var book = book([account("Cash"), account("Card")])
        try book.addCategory(emoji: "🛒", name: "Supermercado")
        let en = step("dinner 21 Cash", book)
        guard case .record(let dinner, nil) = en else { return XCTFail() }
        XCTAssertEqual(dinner.daysAgo, 1)
        XCTAssertEqual(dinner.account, "Cash")
        let es = step("cena hoy 22", book)
        guard case .ask(let cena, [.account], _) = es else { return XCTFail() }
        XCTAssertEqual(cena.daysAgo, 0)
        guard case .explain(let explanation) = step("?", book, pending: es.pending) else { return XCTFail() }
        XCTAssertTrue(explanation.contains("cuenta"))
        let words = "panadería 7,25 ayer"
        XCTAssertEqual(step(words, book), .pass)
        let understood = ChatUnderstanding(intent: .record, amountText: "7,25", name: "Panadería",
                                           kind: .spend, account: "Card", dateWords: "ayer", category: "Supermercado")
        let ask = step(words, book, understood: understood)
        guard case .ask(_, [.account], _) = ask else { return XCTFail("模型不能代选账户") }
        guard case .record(let bakery, nil) = step("Card", book, pending: ask.pending) else { return XCTFail() }
        XCTAssertEqual(bakery.daysAgo, 1)
        XCTAssertFalse(bakery.dayInferred)
        try book.record(bakery)
        XCTAssertEqual(book.entries.first?.name, "Supermercado")
        XCTAssertEqual(book.entries.first?.place, "Panadería")
    }

    func testModelFallbackUsesCurrentSideAndPendingKeepsItAfterSwitching() {
        let book = book([account("个人卡"), account("小店收银", kind: .shop), account("小店储备", kind: .shop)])
        let model = ChatUnderstanding(intent: .record, amountText: "7,25", name: "Panadería", kind: .spend)
        let ask = ChatEntryFlow.step("panadería 7,25", book: book, side: .biz, now: night, understood: model, calendar: calendar)
        guard case .ask(let draft, [.account], let choices) = ask else { return XCTFail() }
        XCTAssertTrue(draft.phrase.shop)
        XCTAssertEqual(Set(choices), ["小店收银", "小店储备"])

        let answer = ChatEntryFlow.step("小店收银", pending: ask.pending, book: book, side: .life, now: night, calendar: calendar)
        guard case .record(let filled, nil) = answer else { return XCTFail() }
        XCTAssertTrue(filled.phrase.shop)
        XCTAssertEqual(filled.account, "小店收银")
    }
    func testFullDatesAndAmbiguousAmounts() throws {
        let book = book([account("现金")])
        for (text, offset) in [
            ("11月28日午饭 12,5 现金", 1), ("2026年11月28号午饭 12,5", 1),
            ("2026-11-28 午饭 12,5", 1), ("28/11 午饭 12,5", 1),
            ("November 28, 2026 lunch 12.50", 1), ("28 de noviembre comida 12,50", 1),
            ("October 31 lunch 12.50", 29), ("11/28 lunch 12.50", 1)
        ] {
            guard case .record(let draft, nil) = step(text, book) else { XCTFail(text); continue }
            XCTAssertEqual(draft.daysAgo, offset, text)
            XCTAssertEqual(draft.phrase.amount, euros("12,5"), text)
        }
        let words = "午饭 12 或 15 现金"
        let model = ChatUnderstanding(intent: .record, amountText: "12", name: "午饭", kind: .spend)
        for understood in [nil, model] {
            guard case .explain = step(words, book, understood: understood) else { return XCTFail("多个金额应先问") }
        }
        guard case .explain = step("2026-02-30 午饭 12", book) else { return XCTFail("无效日期应先问") }
    }

    func testNamedUnusableAccountOverridesHistoryAndAsksForAnAlternative() {
        var ledger = book([account("Cash"), account("Card"), account("Savings", block: .emergency)])
        for day in [2, 3] {
            ledger.entries.append(.init(emoji: "🥗", name: "餐饮", meta: "", amount: -euros("8"),
                                        daysAgo: day, place: "午饭", account: "Cash"))
        }
        guard case .record(let learned, nil) = step("午饭 25", ledger) else { return XCTFail() }
        XCTAssertEqual(learned.account, "Cash")
        guard case .ask(let draft, [.account], let choices) = step("午饭 25 用 Savings", ledger) else {
            return XCTFail("明确点名的账户不能被历史覆盖")
        }
        XCTAssertEqual(Set(choices), ["Cash", "Card"])
        XCTAssertTrue(draft.accountIssue?.contains("Savings") == true)
        guard case .record(let named, nil) = step("午饭 25 用 Card", ledger) else { return XCTFail() }
        XCTAssertEqual(named.account, "Card")
        let pending = ChatPending.account(draft)
        guard case .ask = step("Savings", ledger, pending: pending) else { return XCTFail() }
        guard case .record(let corrected, nil) = step("Card", ledger, pending: pending) else { return XCTFail() }
        XCTAssertEqual(corrected.account, "Card")
    }

    func testDeniedTransactionsAndRejectedSoleAccountDoNotRecord() {
        let model = ChatUnderstanding(intent: .record, amountText: "20", name: "Dinner", kind: .spend, account: "Cash")
        let cash = book([account("Cash")])
        for text in ["I didn't buy dinner for 20 Cash", "I did not spend 20 on dinner Cash", "No compré cena por 20 Cash",
                     "No pagué 20 por la cena Cash", "晚饭没花这 20 Cash"] {
            if case .record = step(text, cash, understood: model) { XCTFail(text) }
            let guardFile = ChatWriteGuard(messages: [text], author: "fixture")
            XCTAssertFalse(guardFile.allowedAmounts.contains(euros("20")), text)
        }
        let chinese = book([account("现金")])
        let answer = step("晚饭 20，不用现金", chinese)
        guard case .ask(_, [.account], let choices) = answer else { return XCTFail("拒绝的唯一账户仍须询问") }
        XCTAssertTrue(choices.isEmpty)
        guard case .ask = step("晚饭 20 现金，但不用现金", chinese) else { return XCTFail("同一句明确拒绝的账户仍须询问") }
        guard case .ask = step("现金，但不用现金", chinese, pending: answer.pending) else {
            return XCTFail("待补答复也不能选明确拒绝的账户")
        }
        guard case .record(let corrected, nil) = step("改用现金", chinese, pending: answer.pending) else { return XCTFail() }
        XCTAssertEqual(corrected.account, "现金")
    }

    func testAffirmedDateWinsOverNegatedDate() {
        let cash = book([account("现金")])
        for text in ["晚饭 20 现金，今天不是昨天", "dinner 20 现金 today, not yesterday", "cena 20 现金 no ayer sino hoy",
                     "晚饭 20 现金，不是2026-11-28，是今天"] {
            guard case .record(let draft, nil) = step(text, cash) else { XCTFail(text); continue }
            XCTAssertEqual(draft.daysAgo, 0, text)
            XCTAssertFalse(draft.dayInferred, text)
        }
    }

    func testPendingAnswersGroundAccountAndCorrectTheDate() {
        let book = book([account("现金"), account("日常卡"), account("Cash"), account("Card")])
        let ask = step("晚饭 20", book)
        XCTAssertNotNil(ask.pending)
        for text in ["不是现金", "not Cash", "no fue con Cash", "现金不用", "不用现金"] {
            if case .record = step(text, book, pending: ask.pending) { XCTFail(text) }
        }
        for (text, account) in [("现金，记今天", "现金"), ("不是现金，是日常卡，记今天", "日常卡"), ("not Cash, Card today", "Card")] {
            guard case .record(let filled, nil) = step(text, book, pending: ask.pending) else { XCTFail(text); continue }
            XCTAssertEqual(filled.account, account, text)
            XCTAssertEqual(filled.daysAgo, 0, text)
            XCTAssertFalse(filled.dayInferred, text)
        }
        let dateOnly = step("记今天", book, pending: ask.pending)
        guard case .record(let filled, nil) = step("现金", book, pending: dateOnly.pending) else { return XCTFail() }
        XCTAssertEqual(filled.daysAgo, 0)
    }

    func testModelCannotSupplyUnmentionedBookOrAccount() {
        let book = book([account("Cash"), account("Card"), account("Shop Cash", kind: .shop), account("Shop Card", kind: .shop)])
        let model = ChatUnderstanding(intent: .record, amountText: "7,25", name: "Panadería", kind: .spend,
                                      account: "Shop Card", book: .biz)
        guard case .ask(let draft, [.account], let choices) = step("panadería 7,25", book, understood: model) else { return XCTFail() }
        XCTAssertFalse(draft.phrase.shop)
        XCTAssertEqual(Set(choices), ["Cash", "Card"])
        guard case .record(let shop, nil) = step("panadería 7,25 business book Shop Card", book, understood: model) else { return XCTFail() }
        XCTAssertTrue(shop.phrase.shop)
        XCTAssertEqual(shop.account, "Shop Card")
    }

    func testAnExplicitCustomBookNameIsGroundedInTheLedger() {
        var book = book([account("Cash"), account("Card"), account("Shop Card", kind: .shop)])
        book.shopName = "Studio Azul"
        let model = ChatUnderstanding(intent: .record, amountText: "7,25", name: "Panadería", kind: .spend, book: .biz)
        guard case .record(let draft, nil) = step("panadería 7,25 para Studio Azul", book, understood: model) else { return XCTFail() }
        XCTAssertTrue(draft.phrase.shop)
        XCTAssertEqual(draft.account, "Shop Card")
    }

    func testChatRepaysAndCollectsTheMatchingDebtOnEachSide() throws {
        var ledger = DemoData.make(endingOn: today)
        for side in [TrialBook.Side.life, .biz] {
            let biz = side == .biz
            let bookID = try XCTUnwrap(ledger.books.first { $0.isBusiness == biz }?.id)
            let snapshot = LedgerBridge.snapshot(of: ledger, today: today)
            let account = try XCTUnwrap(snapshot.accounts(for: .receive, side: side).first?.name)
            let prefix = biz ? "店里" : "个人"
            for (text, direction) in [("还测试供货方 11", Debt.Direction.iOweThem), ("测试供货方还我 11", .theyOweMe)] {
                let debt = try ledger.addDebt(counterparty: "测试供货方", direction: direction, amount: euros("50"),
                                              bookID: bookID, date: today, accountID: nil, author: "测试").0
                let before = LedgerBridge.snapshot(of: ledger, today: today)
                guard case .record(let draft, nil) = step("\(prefix) \(text) \(account)", before) else { return XCTFail(text) }
                var after = before
                try after.record(draft)
                let changes = try LedgerBridge.apply(before: before, after: after, to: &ledger, today: today, author: "测试")
                XCTAssertEqual(changes.count, 1)
                XCTAssertEqual(ledger.debts.first { $0.id == debt.id }?.repaymentIDs.last, ledger.transactions.last?.id)
                XCTAssertEqual(ledger.transactions.last?.flow, .debt)
                XCTAssertEqual(ledger.transactions.last?.amount, direction == .iOweThem ? -euros("11") : euros("11"))
            }
        }
    }

}
