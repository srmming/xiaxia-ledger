#if os(macOS)
import AppKit
import FinanceCore
import SwiftUI
import UniformTypeIdentifiers

/// 聊天里随一句话带上的东西：一张图，或者一个链接。试用版不识别、不联网，只是带着。
enum V3Attachment: Equatable {
    case image(NSImage, String)
    case link(String)
    /// 银行流水这类文件（只带着名字）。
    case file(String)
    var label: String {
        switch self {
        case .file(let name): "📄 " + name
        case .image(_, let name): "🖼 " + name
        case .link(let url): "🔗 " + (URL(string: url)?.host ?? url)
        }
    }
}

// 夏夏像聊天助手（ming 2026-11-27）：
// 平时页面上不放她。有事的时候，一条小消息从页面顶上滑下来；不点，几秒后收成「问夏夏」按钮上的小红点。
// 点消息或点「问夏夏」，打开一整页的对话（占满左边栏以右），那句话就是对话里她的第一句。
// 一天最多主动说三句；同一句当天点掉就不再提；一页一次只说一句。

extension V3State {
    struct ChatMessage: Identifiable, Equatable {
        let id = UUID()
        var mine: Bool
        var text: String
        /// 我发的这句带的图或链接（只留一个名字）。
        var attachment = ""
        /// 夏夏回的「要不要买」那张小卡。
        var check: PurchaseCheck?
        /// 这张卡已经点过哪个按钮了。
        var done = ""
        /// 夏夏回的确认卡：小票要不要记、流水要不要导进来。点了才写入。
        var confirm: Confirm?
        var isDuplicatePrompt = false
        /// 我带的那张图的小缩略图。
        var thumb: NSImage?
        var provider: String?
        var isError = false

        var language: AppLanguage?
        func localized(_ text: L10nText) -> String { L10n.string(text, in: language) }
        func choiceTitle(_ answer: String) -> String { isDuplicatePrompt ? localized("还是记上") : answer }

        static func == (a: ChatMessage, b: ChatMessage) -> Bool { a.id == b.id && a.done == b.done && a.text == b.text }
    }

    /// 聊天里记下的那一笔：卡上一行「今天 · 生活 · 午饭 12,50 €」、下面「已入账 · 现金」和「撤销」。
    struct ChatCard: Equatable {
        /// 对应的改动编号，「撤销」撤的就是它。
        var changeID: UUID?
        /// 卡上第二行：「已入账 · 现金」。
        var status: String
        var entryID: UUID?
        var category: String?
        /// 日期是按「凌晨说的晚饭」推出来的昨天：卡上显示「记在昨天 · 改」。
        var inferredDraft: ChatDraft?
    }

    /// 确认卡上的内容。试用版不真识别：小票是示例里那一笔，流水是示例那一份。
    enum Confirm: Equatable {
        /// 聊天已经记进账本的一笔（或者 AI 在账本里做的一次改动）。
        case recorded(ChatCard)
        /// 夏夏问一句，下面一排可以点的回答（账户、「还是记上」）。点了就当用户说了这句。
        case choices([String])
        case receipt(place: String, amount: Money, account: String)
        case statement(name: String, total: Int, added: Int, skipped: Int)
        /// 正式账本上的流水：真读了文件，放进哪个账户能换。
        case realStatement(name: String, account: String, added: Int)
    }

    /// 聊天按账本的「今天」加上现在的钟点判断日期（凌晨说的晚饭记在昨天）。
    var chatNow: Date {
        let calendar = Calendar(identifier: .gregorian)
        let clock = chatClock()
        if real != nil { return clock }
        var day = calendar.dateComponents([.year, .month, .day], from: book.todayDate)
        let time = calendar.dateComponents([.hour, .minute, .second], from: clock)
        day.hour = time.hour; day.minute = time.minute; day.second = time.second
        return calendar.date(from: day) ?? clock
    }

    @discardableResult
    func beginChatTurn() -> UUID {
        chatTurn = UUID()
        return chatTurn
    }

    /// 每一句先走核心里的记账流程（不管连的是哪个 AI）：能记就记，缺账户就问一次，重复就跳过，改和撤销照做。
    /// 返回 nil 说明这句不是记账，交给聊天的 AI。
    func chatStep(_ text: String, entrySide: TrialBook.Side? = nil, understood: ChatUnderstanding? = nil,
                  turn: UUID? = nil, sentAt: Date? = nil) -> ChatMessage? {
        if let turn {
            guard chatTurn == turn else { return nil }
        } else {
            beginChatTurn()
        }
        let now = chatNow
        useChatDay(now)
        let language = ChatEntryFlow.replyLanguage(for: text, pending: chatPending, lastRecorded: lastRecorded)
        let step = ChatEntryFlow.step(text, pending: chatPending, lastRecorded: lastRecorded, book: book,
                                      side: entrySide ?? chatEntrySide, now: now, understood: understood, sentAt: sentAt)
        if step == .pass, chatUsesBuiltIn, let answer = book.chatNumbersAnswer(text, side: entrySide ?? chatEntrySide) {
            return .init(mine: false, text: answer, provider: chatProviderName, language: language)
        }
        return applyChatStep(step, now: now, language: language)
    }

    func applyChatStep(_ step: ChatStep, now: Date, language: AppLanguage) -> ChatMessage? {
        func line(_ text: L10nText) -> String { L10n.string(text, in: language) }
        switch step {
        case .pass:
            return nil
        case .explain(let line):
            return .init(mine: false, text: line, language: language)
        case .ask(let draft, let missing, let choices):
            setChatPending(step.pending)
            let day = QuickDate.label(daysAgo: draft.daysAgo, today: now, language: draft.language)
            let amount = draft.chatMoney(in: book)?.formatted ?? draft.phrase.amount.v3
            let question = ChatEntryFlow.detailQuestion(missing, language: draft.language)
                ?? L10n.string("\(day) · \(draft.phrase.name) \(amount)，用哪个账户？", in: draft.language)
            let text = [draft.accountIssue, question].compactMap { $0 }.joined(separator: " ")
            return .init(mine: false, text: text, confirm: .choices(choices), language: draft.language)
        case .skipDuplicate(let draft, let existing):
            setChatPending(step.pending)
            let day = QuickDate.label(daysAgo: draft.daysAgo, today: now, language: draft.language)
            let name = existing.place.isEmpty ? existing.name : existing.place
            let amount = existing.chatMoney?.formatted ?? existing.amount.magnitude.v3
            return .init(mine: false, text: L10n.string("像是重复：\(day)已有 \(name) \(amount) · \(existing.account)，跳过了", in: draft.language),
                         confirm: .choices([ChatEntryFlow.recordAnyway]), isDuplicatePrompt: true, language: draft.language)
        case .record(let draft, _):
            return recordChat(draft)
        case .edit(let amount):
            return editChat(amount, language: language)
        case .undo:
            guard let last = lastRecorded, let id = last.changeID else { return .init(mine: false, text: line("这段对话里还没有可以撤销的入账。")) }
            let amount = last.entryID.flatMap { entryID in book.entries.first { $0.id == entryID }?.chatMoney?.formatted }
                ?? last.draft.chatMoney(in: book)?.formatted ?? last.draft.phrase.amount.v3
            guard undoChatChange(id) else { return .init(mine: false, text: line("没撤成，账本没动。")) }
            markChatCards(change: id, done: line("撤销了"))
            return .init(mine: false, text: line("撤销了 · \(last.draft.phrase.name) \(amount)"))
        }
    }

    /// 等着补的那一笔换了（补上了、换了一笔）：之前那排回答按钮收起来。
    private func setChatPending(_ next: ChatPending?) {
        if next != chatPending {
            for i in chat.indices where chat[i].done.isEmpty {
                if case .choices = chat[i].confirm { chat[i].done = chat[i].localized(next == nil ? "已回答" : "换了一笔") }
            }
        }
        chatPending = next
    }

    private func markChatCards(change id: UUID, done: String) {
        for i in chat.indices {
            if case .recorded(let card) = chat[i].confirm, card.changeID == id { chat[i].done = done }
        }
    }

    /// 用原来的改动事务写进账本（带作者、能撤销），回一张入账卡。
    private func recordChat(_ draft: ChatDraft) -> ChatMessage {
        func line(_ text: L10nText) -> String { L10n.string(text, in: draft.language) }
        if let write = draft.confirmedCLIWrite {
            let tx = write.transaction
            guard let model, !readOnly,
                  let change = try? model.edit(quiet: true, { try $0.recordConfirmedChatDuplicate(write, author: self.author) }) else {
                return .init(mine: false, text: line("没记成，账本没动。"), isError: true, language: draft.language)
            }
            refreshFromModel()
            return finishChatRecord(draft, entry: book.entries.first { $0.id == tx.id }, entryID: tx.id, changeID: change.id)
        }
        var trial = book
        let summary: L10nText
        do { summary = try trial.recordSummary(draft) } catch let e as TrialError {
            return .init(mine: false, text: line(L10nText(key: e.message)), isError: true, language: draft.language)
        } catch { return .init(mine: false, text: line("没记成，账本没动。"), isError: true, language: draft.language) }
        let before = Set(book.entries.map(\.id))
        let kind = P3ChatTurns.kind(of: draft.phrase)
        guard change(L10n.string(summary, in: .zhHans), kind: kind, displayText: line(summary), { try $0.record(draft) }) else {
            return .init(mine: false, text: line("没记成，账本没动。"), isError: true, language: draft.language)
        }
        let entry = book.entries.first { !before.contains($0.id) }
        return finishChatRecord(draft, entry: entry, entryID: entry?.id, changeID: changeHistory.first?.id)
    }

    private func finishChatRecord(_ draft: ChatDraft, entry: TrialBook.Entry?, entryID: UUID?, changeID: UUID?) -> ChatMessage {
        setChatPending(nil)
        lastRecorded = .init(draft: draft, entryID: entryID, changeID: changeID)
        let status = L10n.string("已入账 · \(draft.account ?? entry?.account ?? "")", in: draft.language)
        let card = ChatCard(changeID: changeID, status: status,
                            entryID: entryID, category: entry?.name, inferredDraft: draft.dayInferred && draft.daysAgo > 0 ? draft : nil)
        let text = recordedChatLine(draft, entry: entry)
        lastSaid = (card.status + " · " + text, Date())
        return .init(mine: false, text: text, confirm: .recorded(card), language: draft.language)
    }

    private func recordedChatLine(_ draft: ChatDraft, entry: TrialBook.Entry?) -> String {
        let language = draft.language
        let day = QuickDate.label(daysAgo: draft.daysAgo, today: book.todayDate, language: language)
        let side = L10n.string(draft.phrase.shop ? "生意" : "生活", in: language)
        let amount = entry?.chatMoney?.formatted ?? draft.chatMoney(in: book)?.formatted ?? draft.phrase.amount.v3
        return "\(day) · \(side) · \(draft.phrase.name) \(amount)"
    }

    /// 「刚才那笔改成 15」：改那一笔的金额，也走改动事务。
    private func editChat(_ amount: Money, language: AppLanguage) -> ChatMessage {
        func line(_ text: L10nText) -> String { L10n.string(text, in: language) }
        guard var last = lastRecorded, let id = last.entryID else { return .init(mine: false, text: line("这段对话里没有可以改金额的流水。")) }
        let name = last.draft.phrase.name
        let summary: L10nText = "改好了 · \(name) \(amount.v3)"
        guard change(L10n.string(summary, in: .zhHans), kind: .edit, displayText: line(summary), { try $0.editChatEntry(id, amount: amount) }) else {
            return .init(mine: false, text: line("没改成，账本没动。"), isError: true)
        }
        last.draft.phrase.amount = amount
        last.noteChange(changeHistory.first?.id)
        lastRecorded = last
        let account = last.draft.account.map { " · \($0)" } ?? ""
        return .init(mine: false, text: line(summary) + account,
                     confirm: .recorded(ChatCard(changeID: last.changeID, status: line("已改好"))), language: language)
    }

    /// 入账卡上点「撤销」。
    @discardableResult
    func undoChatCard(_ messageID: UUID) -> Bool {
        guard let i = chat.firstIndex(where: { $0.id == messageID && $0.done.isEmpty }),
              case .recorded(let card) = chat[i].confirm, let id = card.changeID, undoChatChange(id) else { return false }
        markChatCards(change: id, done: chat[i].localized("撤销了"))
        return true
    }

    func restoreLastChatEntry() {
        guard let lastRecorded else { return }
        let active = Set(changeHistory.filter { !$0.undone }.map(\.id))
        self.lastRecorded = lastRecorded.afterUndo(in: book, canUndo: active.contains)
    }

    /// 「记在昨天 · 改」：在同一个事务里改期，保留原流水和原入账记录。
    @discardableResult
    func moveChatCardToToday(_ messageID: UUID) -> Bool {
        guard let i = chat.firstIndex(where: { $0.id == messageID && $0.done.isEmpty }),
              case .recorded(var card) = chat[i].confirm, let entry = card.entryID,
              var draft = card.inferredDraft else { return false }
        let now = chatNow
        useChatDay(now)
        let summary: L10nText = "改记在今天"
        let localized = chat[i].localized(summary)
        guard change(L10n.string(summary, in: .zhHans), kind: .edit, displayText: localized,
                     { try $0.editChatEntry(entry, daysAgo: 0) }) else { return false }
        draft.daysAgo = 0
        draft.dayInferred = false
        card.changeID = changeHistory.first?.id
        card.inferredDraft = nil
        if lastRecorded?.entryID == entry {
            lastRecorded?.draft = draft
            lastRecorded?.noteChange(card.changeID)
        }
        chat[i].text = recordedChatLine(draft, entry: book.entries.first { $0.id == entry })
        chat[i].confirm = .recorded(card)
        return true
    }

    func acceptCLIWrites(engine: ChatEngine, runID: UUID, ledger: Ledger, question: String, before: Set<UUID>? = nil) -> [ChatMessage] {
        let author = ChatRunner.runAuthor(engine, runID: runID)
        let written = ledger.changes.filter { $0.author == author && !$0.undone }
        let language = ChatEntryFlow.replyLanguage(for: question)
        let cards = chatCards(for: written, provider: engine.name, language: language, ledger: ledger)
        if engine == .hermes, let before {
            let otherEntries = ledger.changes.filter {
                $0.author != author && !before.contains($0.id) && !$0.undone && !$0.transactionIDs.isEmpty
                    && ($0.kind == .add || $0.kind == .edit || $0.kind == .importBatch)
            }
            let hermes = otherEntries.filter { HermesChatAttribution.isUnattributedAuthor($0.author) }
            if !hermes.isEmpty || (written.isEmpty && !otherEntries.isEmpty) {
                // 旧连接没有传作者；既不能把同期其它改动算到这轮，也不能留下上一笔给「撤销」。
                lastRecorded = nil
                setChatPending(nil)
                let status = L10n.string("Hermes 记的，在流水里改", in: language)
                if hermes.isEmpty {
                    let text = L10n.string("无法确认 Hermes 记的是哪笔，请到流水里核对。", in: language)
                    return cards + [.init(mine: false, text: text, language: language)]
                }
                return cards + hermes.map {
                    .init(mine: false, text: chatChangeLine($0, ledger: ledger), confirm: .recorded(ChatCard(status: status)), language: language)
                }
            }
        }
        let changes = written.filter { change in
            guard change.canUndo, change.kind == .add || change.kind == .edit,
                  change.transactionIDs.count == 1, let id = change.transactionIDs.first else { return false }
            return ledger.transactions.contains { $0.id == id && $0.countsAsIncomeOrExpense && !$0.isTransfer }
        }
        guard let last = changes.last, let id = last.transactionIDs.first,
              let tx = ledger.transactions.first(where: { $0.id == id }) else { return cards }
        if changes.contains(where: { $0.kind == .add }) { setChatPending(nil) }
        let entry = book.entries.first { $0.id == id }
        let amount = tx.amount
        let draft = ChatDraft(
            phrase: QuickPhrase(name: tx.description, emoji: entry?.emoji ?? "🧾",
                                amount: amount.magnitude, kind: amount > .zero ? .income : .spend,
                                shop: ledger.chatSide(of: tx) == .biz),
            account: entry?.account ?? ledger.accounts.first { $0.id == tx.accountID }?.name,
            category: entry?.name, daysAgo: entry?.daysAgo ?? 0, note: question)
        var recorded = lastRecorded.flatMap { id == $0.entryID ? $0 : nil }
            ?? .init(draft: draft, entryID: id)
        recorded.draft = draft
        for record in changes where record.transactionIDs == [id] { recorded.noteChange(record.id) }
        lastRecorded = recorded
        return cards
    }

    /// AI（命令行）在这一轮里写进账本的改动：每一条一张卡，能撤销。
    func chatCards(for records: [ChangeRecord], provider: String? = nil, language: AppLanguage? = nil, ledger: Ledger? = nil) -> [ChatMessage] {
        records.filter { !$0.undone }.map { r in
            let status = L10n.string("已写入 · \(provider ?? r.author)", in: language)
            return .init(mine: false, text: chatChangeLine(r, ledger: ledger),
                         confirm: .recorded(ChatCard(changeID: r.id, status: status)), language: language)
        }
    }

    private func chatChangeLine(_ record: ChangeRecord, ledger: Ledger?) -> String {
        guard let ledger, record.kind == .add || record.kind == .edit, record.transactionIDs.count == 1,
              let id = record.transactionIDs.first, let tx = ledger.transactions.first(where: { $0.id == id }),
              let amount = ledger.chatMoney(for: tx) else { return record.summary }
        return "\(tx.description) · \(amount.formatted)"
    }

    /// 把一个文件交给夏夏：打开聊天，带上文件，她回一张确认卡。哪儿拖进来的、哪儿点的「导入流水」，都走这里。
    /// `url` 是 nil 时用示例的流水文件名（试用版）。
    func handToXia(file url: URL? = nil) {
        var image: NSImage?
        if let url {
            let scoped = url.startAccessingSecurityScopedResource()
            image = NSImage(contentsOf: url)
            if scoped { url.stopAccessingSecurityScopedResource() }
            if image == nil { keepStatement(url) }
        }
        // 正式账本上没有「示例流水」：没给文件就让人挑一个
        if real != nil, url == nil {
            if showAdd { showAdd = false }
            if sheet != nil { closeSheet() }
            openChat()
            chat.append(.init(mine: false, text: "把银行导出的 CSV 流水拖到这里，或者点输入框旁边的回形针选文件。我先数给你看，你点了才导。"))
            return
        }
        let name = url?.lastPathComponent ?? "晴空银行 11 月流水.csv"
        if showAdd { showAdd = false }
        if sheet != nil { closeSheet() }
        openChat()
        hand(image.map { .image($0, name) } ?? .file(name), text: "")
    }

    /// 聊天里带着附件发出去的那一下：小票 / 流水回确认卡。返回 false 说明这个附件不是来记账的（是在问要不要买）。
    @discardableResult
    func hand(_ a: V3Attachment, text: String) -> Bool {
        let buying = ["想买", "值得买", "要不要买", "能不能买", "买得起", "该不该买"].contains { text.contains($0) }
        if case .link = a { return false }
        if case .image = a, buying { return false }
        var thumb: NSImage?
        if case .image(let img, _) = a { thumb = img }
        chat.append(.init(mine: true, text: text, attachment: a.label, thumb: thumb))
        var reply: ChatMessage
        if real != nil {
            // 正式账本：不演。读得了的真读，读不了的直说，绝不记示例里的数
            switch a {
            case .image:
                reply = .init(mine: false, text: "照片上的字我在这里还读不了。小票可以点「记一笔」说一句；或者在 Claude 里把照片发给它，说「记进夏夏账本」。")
            case .file(let name):
                reply = statementReply(name, account: statementAccounts.first ?? "")
            case .link:
                return false
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(0.3))
                self?.chat.append(reply)
                self?.lastSaid = (reply.text, Date())
            }
            return true
        }
        switch a {
        case .image:
            let account = book.accounts(for: .pay, side: .life).first?.name ?? ""
            reply = .init(mine: false, text: "Super Sol 23,40 €，\(account)，今天？", confirm: .receipt(place: "Super Sol", amount: Money(cents: 23_40), account: account))
        case .file(let name):
            // 先在一份副本上试一遍：这份里有几笔新的、几笔重复
            var trial = book
            let rows = Self.demoBook.entries.filter { $0.side == .life }
            let r = (try? trial.importEntries(rows)) ?? (added: 0, skipped: 0)
            // 试用版的示例流水说成一整份 52 笔的样子：新的是真的会进来的那几笔
            let total = max(52, r.added + r.skipped)
            reply = .init(mine: false, text: "\(total) 笔，新的 \(r.added)、重复 \(total - r.added)，导进来？",
                          confirm: .statement(name: name, total: total, added: r.added, skipped: total - r.added))
        case .link:
            return false
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(0.7))
            self?.chat.append(reply)
            self?.lastSaid = (reply.text, Date())
        }
        return true
    }

    /// 正式账本上，一份流水放进某个账户的那张确认卡（只数，不写）。
    func statementReply(_ name: String, account: String) -> ChatMessage {
        guard statementFiles[name] != nil else {
            return .init(mine: false, text: "这种文件我在这里还读不了，现在只读得了 CSV。PDF、Excel 可以在 Claude 里发给它，说「导进夏夏账本」，它读完会先问你。")
        }
        do {
            let c = try checkStatement(name, account: account)
            let unread = c.unread > 0 ? "，有 \(c.unread) 行没读懂（多半是合计行）" : ""
            return .init(mine: false, text: "读到 \(c.total) 笔，新的 \(c.fresh)、账本里已经有的 \(c.duplicates)\(unread)。放进「\(account)」？",
                         confirm: .realStatement(name: name, account: account, added: c.fresh))
        } catch let e as TrialError { return .init(mine: false, text: e.message) } catch { return .init(mine: false, text: "这份文件没读成，账本没动") }
    }

    /// 页面有话要说（或者没话了）。
    func offer(_ id: String?) {
        // 主动提醒的那张卡正挂着：页面自己的那句先不抢
        if reminder != nil, sayCardID?.hasPrefix("remind:") == true { return }
        guard let id else { sayCardID = nil; sayUnreadID = nil; return }
        guard !sayDismissed.contains(id), id != sayCardID else { return }
        if lastSaid?.text != id { lastSaid = (id, Date()) }
        if chatOpen || sheet != nil || showAdd { return }
        // 一页一次只滑下来一句；今天说满三句以后只亮小红点
        if !prefs.bubbles || sayPoppedThisPage || sayPopsToday >= prefs.maxPerDay {
            if sayCardID == nil { sayUnreadID = id }
            return
        }
        sayPoppedThisPage = true
        sayPopsToday += 1
        withAnimation(.easeOut(duration: 0.22)) { sayCardID = id; sayUnreadID = nil }
        sayTask?.cancel()
        sayTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(7))
            guard !Task.isCancelled, let self, self.sayCardID == id else { return }
            withAnimation(.easeIn(duration: 0.22)) { self.sayCardID = nil; self.sayUnreadID = id }
        }
    }

    /// 点了叉：今天不再提这一句。
    func dismissSaying(_ id: String) {
        sayDismissed.insert(id)
        withAnimation(.easeIn(duration: 0.18)) { sayCardID = nil; sayUnreadID = nil }
    }

    func openChat() {
        sayTask?.cancel()
        withAnimation(.easeOut(duration: 0.22)) { chatOpen = true; sayCardID = nil; sayUnreadID = nil }
    }

    func closeChat() { withAnimation(.easeOut(duration: 0.22)) { chatOpen = false } }

    /// 试用版里用来再看一次效果：今天的次数清零，点掉过的也重新算。
    func sayAgain() {
        sayPopsToday = 0; sayDismissed = []; sayPoppedThisPage = false; sayCardID = nil; sayUnreadID = nil
        closeChat()
        sayReplay += 1
    }
}

/// 盖在主区域上面的那一层：消息卡，或者整页的对话。
struct V3XiaLayer: View {
    let saying: V3Saying?
    @Environment(V3State.self) private var state

    var body: some View {
        ZStack(alignment: .top) {
            if state.chatOpen {
                V3ChatPage(saying: saying.flatMap { state.sayDismissed.contains($0.id) ? nil : $0 })
                    .transition(.opacity.combined(with: .offset(y: 10)))
            } else if let r = state.reminder, state.sayCardID == "remind:" + r.key {
                // D1 判断要说的那一句：多一个「别再提醒这个」
                V3SayCard(saying: V3Saying(id: "remind:" + r.key, face: "worried", text: r.text, tone: 2, extra: AnyView(EmptyView())), muteKind: r.kind)
                    .padding(.top, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
            } else if let s = saying, state.sayCardID == s.id {
                V3SayCard(saying: s)
                    .padding(.top, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: saying?.id, initial: true) { _, id in state.offer(id) }
        .onChange(of: state.sayReplay) { _, _ in state.offer(saying?.id) }
    }
}

/// 从顶上滑下来的小消息，样子像聊天列表里的一行：左边头像，名字和时间，下面一句话，最右一个叉。点这一行打开对话。
struct V3SayCard: View {
    let saying: V3Saying
    /// 是主动提醒的那种卡：给一个「别再提醒这个」。
    var muteKind: String?
    @Environment(V3State.self) private var state
    @State private var hover = false
    /// 这一句是什么时候滑下来的。
    @State private var shownAt = Date()

    var body: some View {
        HStack(spacing: 10) {
            Button { state.openChat() } label: {
                HStack(spacing: 10) {
                    // 像聊天列表里的一行（ming 2026-11-28）：左边头像，上面名字、右上角时间，下面是她说的那句
                    V3Face(face: saying.face, width: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(state.prefs.xiaName).font(V3.font(15, .heavy)).foregroundStyle(V3.ink).lineLimit(1)
                            Spacer(minLength: 6)
                            Text(shownAt.formatted(date: .omitted, time: .shortened)).font(V3.font(12, .regular)).foregroundStyle(V3.ink2)
                        }
                        Text(saying.text).font(V3.font(13.5, .semibold)).foregroundStyle(V3.ink2).lineLimit(2)
                            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("夏夏说：\(saying.text)。点一下和她聊")
            if let muteKind {
                Button("别再提醒这个") { state.muteReminder(muteKind) }.buttonStyle(.plain)
                    .font(V3.font(12.5, .bold)).foregroundStyle(V3.ink2).fixedSize()
            }
            Button { state.dismissSaying(saying.id); if muteKind != nil { state.reminder = nil } } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(V3.ink2)
                    .frame(width: 28, height: 28).background(Circle().fill(V3.bg))
            }
            .buttonStyle(.plain).accessibilityLabel("知道了，今天不再提").help("今天不再提")
        }
        .padding(.leading, 12).padding(.trailing, 10).padding(.vertical, 9)
        .frame(width: 520)
        .v3Sticker(fill: saying.tone == 1 ? V3.goodBG : saying.tone == 2 ? V3.warnBG : .white, radius: 18, depth: 3)
        .offset(y: hover ? 1 : 0)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
    }
}

/// 和夏夏聊天：一整页。中间一列对话（最宽 720），底下一个输入框。
struct V3ChatPage: View {
    let saying: V3Saying?
    @Environment(V3State.self) private var state
    @State private var input = ""
    private var thinking: Bool { state.chatWaitingOn != nil }
    @FocusState private var focused: Bool
    @State private var picking = false
    @State private var dropping = false
    private let examples = ["这个月还能花多少", "这个值得买吗？（可以贴图或链接）", "信用卡什么时候还", "帮我记一笔：午饭 12,5"]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { state.closeChat() } label: { Label("返回", systemImage: "chevron.left") }
                    .buttonStyle(.v3(.ghost, .small)).keyboardShortcut(.cancelAction).help("回到刚才那页（esc）")
                Spacer()
            }
            .frame(height: 48)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let s = saying {
                            // 从消息进来：那句话就是她的第一句，要回答的按钮跟在下面
                            HStack(alignment: .top, spacing: 10) {
                                V3Face(face: s.face, width: 44)
                                VStack(alignment: .leading, spacing: 8) {
                                    bubble(s.text, mine: false, lead: true)
                                    s.extra
                                }
                            }
                        }
                        if saying == nil && state.chat.isEmpty && !thinking {
                            VStack(spacing: 14) {
                                V3Face(face: "happy", width: 96)
                                Text("想问什么？").font(V3.font(26, .heavy)).foregroundStyle(V3.ink)
                            }
                            .frame(maxWidth: .infinity).padding(.top, 70)
                        }
                        ForEach(state.chat) { m in
                            if m.mine {
                                VStack(alignment: .trailing, spacing: 4) {
                                    if let img = m.thumb {
                                        // 带的图显示成小缩略图
                                        Image(nsImage: img).resizable().scaledToFill().frame(width: 96, height: 72)
                                            .clipShape(RoundedRectangle(cornerRadius: 12)).overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(V3.ink, lineWidth: 1.5))
                                            .accessibilityLabel(m.attachment)
                                    } else if !m.attachment.isEmpty {
                                        HStack(spacing: 6) {
                                            Image(systemName: m.attachment.hasPrefix("🔗") ? "link" : "doc.text").font(.system(size: 12, weight: .bold))
                                            Text(m.attachment.dropFirst(2)).font(V3.font(12.5, .bold)).lineLimit(1)
                                        }
                                        .foregroundStyle(V3.ink2).padding(.horizontal, 10).padding(.vertical, 5).background(Capsule().fill(V3.soft))
                                    }
                                    if !m.text.isEmpty { bubble(m.text, mine: true) }
                                }
                                .frame(maxWidth: .infinity, alignment: .trailing)
                            } else {
                                HStack(alignment: .top, spacing: 10) {
                                    V3Face(face: "talk", width: 44)
                                    if let c = m.check { V3BuyCard(message: m, check: c) }
                                    else if let c = m.confirm {
                                        V3ConfirmCard(message: m, confirm: c, choose: { ask($0, displayText: m.choiceTitle($0)) })
                                    }
                                    else {
                                        VStack(alignment: .leading, spacing: 4) {
                                            if let provider = m.provider {
                                                Text(provider).font(V3.font(12, .bold)).foregroundStyle(V3.ink2)
                                            }
                                            bubble(m.text, mine: false, lead: true)
                                        }
                                    }
                                }
                            }
                        }
                        if let provider = state.chatWaitingOn {
                            HStack(spacing: 10) {
                                V3Face(face: "think", width: 44)
                                Text("\(provider) 正在回答…").font(V3.font(14, .semibold)).foregroundStyle(V3.ink2)
                            }
                            .id("thinking")
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .frame(maxWidth: 720).frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
                .onChange(of: state.chat.count) { _, _ in withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
                .onChange(of: thinking) { _, _ in withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
            }
            VStack(spacing: 10) {
                if state.chat.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(examples, id: \.self) { e in V3Chip(text: e, size: 13) { ask(e) } }
                    }
                }
                if let a = state.chatAttachment {
                    HStack(spacing: 8) {
                        if case .image(let img, _) = a {
                            Image(nsImage: img).resizable().scaledToFill().frame(width: 34, height: 34).clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        Text(a.label).font(V3.font(13, .bold)).foregroundStyle(V3.ink).lineLimit(1)
                        Button { withAnimation(.snappy(duration: 0.15)) { state.chatAttachment = nil } } label: {
                            Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(V3.ink2).frame(width: 20, height: 20)
                        }
                        .buttonStyle(.plain).accessibilityLabel("去掉这个附件")
                    }
                    .padding(.leading, 8).padding(.trailing, 6).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 12).fill(.white).overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(V3.ink, lineWidth: 1.5)))
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(spacing: 10) {
                    Button { picking = true } label: {
                        Image(systemName: "paperclip").font(.system(size: 15, weight: .semibold)).foregroundStyle(V3.navy).frame(width: 40, height: 40)
                            .background(Circle().fill(.white).overlay(Circle().strokeBorder(V3.ink, lineWidth: 2)))
                    }
                    .buttonStyle(V3SinkStyle(depth: 2)).help("带一张图（也可以直接把图拖进来、把链接贴进来）").accessibilityLabel("带一张图")
                    TextField("问一句，或者让我帮你记", text: $input).textFieldStyle(.plain).font(V3.font(15, .semibold)).focused($focused)
                        .onSubmit { send() }
                        .padding(.horizontal, 18).padding(.vertical, 11)
                        .background(Capsule().fill(.white).overlay(Capsule().strokeBorder(V3.ink, lineWidth: 2)))
                        .accessibilityLabel("对夏夏说")
                    // 麦克风：字边说边进输入框，停顿够了自己发出去
                    V3MicButton(live: { input = $0 }, done: { input = $0; if VoiceRules.pause(state.prefs.voicePause) != nil { send() } })
                    Button("发送") { send() }.buttonStyle(.v3).disabled((input.trimmingCharacters(in: .whitespaces).isEmpty && state.chatAttachment == nil) || thinking)
                }
                V3ChatProviderBar()
            }
            .frame(maxWidth: 720).padding(.bottom, 4)
        }
        .padding(.init(top: V3Launch.overTitleBar ? 22 : 14, leading: 30, bottom: 24, trailing: 30))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(V3.bg)
        .overlay { if dropping { RoundedRectangle(cornerRadius: 22).strokeBorder(V3.navy, style: StrokeStyle(lineWidth: 3, dash: [9, 7])).padding(12).allowsHitTesting(false) } }
        .onDrop(of: [.image, .fileURL, .url], isTargeted: $dropping) { providers in take(providers); return true }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.image, .commaSeparatedText, .pdf, .plainText, .spreadsheet]) { result in
            if case .success(let url) = result { attach(file: url) }
        }
        .onAppear { state.refreshChatConnections(); focused = true }
    }

    /// 拖进来的东西：图片文件、图片、链接。
    private func take(_ providers: [NSItemProvider]) {
        guard let p = providers.first else { return }
        if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in attach(file: url) }
            }
        } else if p.canLoadObject(ofClass: NSImage.self) {
            _ = p.loadObject(ofClass: NSImage.self) { img, _ in
                guard let img = img as? NSImage else { return }
                Task { @MainActor in state.chatAttachment = .image(img, "一张图") }
            }
        } else if p.canLoadObject(ofClass: URL.self) {
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in state.chatAttachment = .link(url.absoluteString) }
            }
        }
    }

    private func attach(file url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // 图片当小票或者想买的东西；别的文件当银行流水
        if let img = NSImage(contentsOf: url) { state.chatAttachment = .image(img, url.lastPathComponent) }
        else { state.keepStatement(url); state.chatAttachment = .file(url.lastPathComponent) }
    }

    /// 夏夏的话：加粗的那几个字用更重的字，斜体照斜体。记号本身不显示。
    static func styled(_ text: String) -> AttributedString {
        var a = ChatMarkdown.attributed(text)
        for run in a.runs {
            guard let intent = run.inlinePresentationIntent else { continue }
            if intent.contains(.stronglyEmphasized) { a[run.range].font = V3.font(15, .heavy) }
            else if intent.contains(.code) { a[run.range].font = .system(size: 14, design: .monospaced) }
        }
        return a
    }

    private func bubble(_ text: String, mine: Bool, lead: Bool = false) -> some View {
        // 夏夏的话里带 Markdown（**加粗**、分点）的显示成样式；自己打的字原样
        (mine ? Text(text) : Text(Self.styled(text))).font(V3.font(15, .semibold)).foregroundStyle(mine ? .white : V3.ink)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(UnevenRoundedRectangle(topLeadingRadius: mine || !lead ? 16 : 4, bottomLeadingRadius: 16, bottomTrailingRadius: 16,
                                               topTrailingRadius: mine ? 4 : 16).fill(mine ? V3.navy : .white))
            .frame(maxWidth: 520, alignment: mine ? .trailing : .leading)
            .frame(maxWidth: lead ? nil : .infinity, alignment: mine ? .trailing : .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func send() {
        guard !thinking else { return }
        let text = input
        input = ""
        ask(text)
    }

    private func ask(_ raw: String, displayText: String? = nil) {
        guard !thinking else { return }
        var q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // 话里贴了链接：拿出来当附件
        if state.chatAttachment == nil, let link = q.split(separator: " ").map(String.init).first(where: { $0.hasPrefix("http://") || $0.hasPrefix("https://") }) {
            state.chatAttachment = .link(link)
            q = q.replacingOccurrences(of: link, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let attachment = state.chatAttachment
        guard !q.isEmpty || attachment != nil else { return }
        state.chatAttachment = nil
        // 小票、流水：夏夏回一张确认卡，点了才写入
        if let attachment, state.hand(attachment, text: q) { return }
        state.refreshChatConnections()
        // 换过 AI 也接着前面的话说
        let history = Array(state.chat.suffix(6))
        let engine = state.chatChoices.engine
        let sentAt = state.chatNow
        let turn = state.beginChatTurn()
        state.chat.append(.init(mine: true, text: displayText ?? q, attachment: attachment?.label ?? ""))
        // 不管连的是哪个 AI，先由 app 自己记账：能记就记，缺账户问一次，重复就跳过
        if attachment == nil, state.pendingWant == nil {
            if let local = state.chatStep(q, turn: turn, sentAt: sentAt) { answer([local]); return }
            if (q.contains("帮我记") || q.contains("记一笔")), !q.contains(where: \.isNumber) {
                answer([.init(mine: false, text: tr("告诉我是什么、多少钱，比如「晚饭 18,50」。"))]); return
            }
        }
        let buy = buyReply(q, attachment: attachment)
        let builtIn = state.chatUsesBuiltIn
        let localName = "\(state.prefs.xiaName)内置"
        if let buy { answer([buy]); return }
        withAnimation(.snappy) { state.chatWaitingOn = builtIn ? localName : state.chatProviderName }
        Task { @MainActor in
            var replies: [V3State.ChatMessage] = []
            if let engine {
                replies = await state.answerWithCLI(q, engine: engine, history: history, sentAt: sentAt)
            } else if !builtIn, let m = await state.answerWithOpenRouter(q, history: history, turn: turn, sentAt: sentAt) {
                replies = [m]
            }
            withAnimation(.snappy) { state.chatWaitingOn = nil }
            guard state.chatTurn == turn else { return }
            if replies.isEmpty { replies = [.init(mine: false, text: reply(q), provider: localName)] }
            answer(replies)
        }
    }

    private func answer(_ replies: [V3State.ChatMessage]) {
        state.chat.append(contentsOf: replies)
        if let last = replies.last(where: { !$0.isError && $0.confirm == nil }) { state.lastSaid = (ChatMarkdown.plain(last.text), Date()) }
    }

    /// 「要不要买」：话里有价钱就算三件事；只有图或链接、没说价钱，就只问一句多少钱。不是在问买东西就返回 nil。
    private func buyReply(_ q: String, attachment: V3Attachment?) -> V3State.ChatMessage? {
        let asking = ["想买", "值得买", "要不要买", "能不能买", "买得起", "该不该买"].contains { q.contains($0) }
        guard asking || attachment != nil || state.pendingWant != nil else { return nil }
        guard let want = PurchaseCheck.parseWant(q) else {
            state.pendingWant = state.pendingWant ?? "这样东西"
            return .init(mine: false, text: attachment == nil ? "多少钱？贴图、贴链接也行。" : "多少钱？")
        }
        let name = want.name == "这样东西" ? (state.pendingWant ?? want.name) : want.name
        state.pendingWant = nil
        do {
            let c = try state.book.checkPurchase(name: name, price: want.price)
            return .init(mine: false, text: c.line, check: c)
        } catch let e as TrialError { return .init(mine: false, text: e.message) } catch { return .init(mine: false, text: "没算出来，再说一遍？") }
    }

    /// 试用版没接 AI：常问的几句按账本里的数字现算，别的就老实说。
    private func reply(_ q: String) -> String {
        let b = state.book
        let m = b.month
        let j = b.journey
        if q.contains("还能花") || q.contains("随便花") {
            return "还能随便花 \(m.left.v3)。到月底还有 \(m.daysLeft) 天，平均每天 \(Money(cents: m.perDay.cents / 100 * 100).v3Short)。"
        }
        if state.real != nil, q.contains("信用卡") || q.contains("下个月") {
            return "这句需要查账。在输入框下方选一个已经接好账本的 AI，再问一次。"
        }
        if q.contains("信用卡") {
            let card = b.debts.first { $0.name == "信用卡" }?.balance ?? .zero
            return card > .zero ? "12 月 5 日要还 \(card.v3)，日常卡里有 \(b.accounts.first { $0.name == "日常卡" }?.balance.v3 ?? "")，够付。" : "信用卡这个月的已经还清了。"
        }
        if q.contains("下个月") { return "12 月要付 1.532,00 €：房租 650、信用卡 640、手机分期 200、订阅 42。钱够，还多 808 €。" }
        if q.contains("值得买") { return "发张图、贴个链接，或者直接说多少钱。" }
        if q.contains("电脑") {
            if j.isFinished { return "已经存够了，\(j.total.v3Short)。去把它带回家吧。" }
            return "还差 \(j.remainingToEnd.v3Short)。照每月存 \(j.monthlyPlan.v3Short)，大概\(V3State.monthName(after: j.monthsToFinish() ?? 0))到手。"
        }
        if q.contains("花多") {
            guard let less = b.spentLessThanLastMonthSameDay else { return "这个月一共花掉 \(m.spentTotal.v3)。上个月的数还不够，比不了。" }
            return less >= .zero ? "这个月一共花掉 \(m.spentTotal.v3)，比上月同期少 \(less.v3)。" : "这个月一共花掉 \(m.spentTotal.v3)，比上月同期多 \(less.magnitude.v3)。"
        }
        if state.real != nil { return "这句可以交给已连接的 AI。在输入框下方选一个，再问一次。" }
        return "这是试用版，我还没接上 AI，只会答下面那几句。正式版里这句话会交给你连着的 AI 来答。"
    }
}

/// 夏夏回的那张小卡：东西和价钱，三个数，一句意见，两个按钮。
/// 小票 / 流水的确认卡：点了才写入，写入以后能撤销。
struct V3ConfirmCard: View {
    let message: V3State.ChatMessage
    let confirm: V3State.Confirm
    @Environment(V3State.self) private var state
    /// 撤销了、问题已经答过：灰字，不是「做好了」的绿字。
    private var doneIsNeutral: Bool {
        switch confirm {
        case .choices, .recorded: true
        default: false
        }
    }

    /// 点了选项：交给聊天页，当成用户说的一句。
    var choose: (String) -> Void = { _ in }
    @State private var picking = false

    private func mark(_ done: String) {
        if let i = state.chat.firstIndex(where: { $0.id == message.id }) { state.chat[i].done = done }
    }

    private func chips(_ options: [String]) -> some View {
        ForEach(options, id: \.self) { option in
            V3Chip(text: message.choiceTitle(option), size: 13) { choose(option) }
                .disabled(state.chatWaitingOn != nil)
        }
    }

    /// 入账卡：「已入账 · 现金」，按推断记在昨天的多一句「记在昨天 · 改」，最后是「撤销」。
    private func recordedRow(_ card: V3State.ChatCard) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { recordedParts(card) }
            VStack(alignment: .leading, spacing: 8) { recordedParts(card) }
        }
    }

    @ViewBuilder private func recordedParts(_ card: V3State.ChatCard) -> some View {
        Text(card.status).font(V3.font(13, .bold)).foregroundStyle(V3.green).fixedSize(horizontal: false, vertical: true)
        if let category = card.category {
            Text(message.localized("分类 · \(message.localized(L10nText(key: category)))"))
                .font(V3.font(13, .semibold)).foregroundStyle(V3.ink2)
        }
        if let draft = card.inferredDraft {
            HStack(spacing: 4) {
                let day = QuickDate.label(daysAgo: draft.daysAgo, today: state.book.todayDate, language: draft.language)
                Text(message.localized("记在\(day) ·"))
                    .font(V3.font(13, .semibold)).foregroundStyle(V3.ink2)
                Button(message.localized("改")) { state.moveChatCardToToday(message.id) }
                    .disabled(state.chatWaitingOn != nil)
                    .buttonStyle(.v3(.ghost, .small))
                    .accessibilityLabel(message.localized("改记在今天")).help(message.localized("改记在今天"))
            }
            .fixedSize()
        }
        if card.changeID != nil {
            Button(message.localized("撤销")) { state.undoChatCard(message.id) }
                .disabled(state.chatWaitingOn != nil).buttonStyle(.v3(.ghost, .small)).fixedSize()
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(message.text).font(V3.font(15, .heavy)).foregroundStyle(V3.ink).fixedSize(horizontal: false, vertical: true)
            if !message.done.isEmpty {
                Text(message.done).font(V3.font(13, .bold)).foregroundStyle(doneIsNeutral ? V3.ink2 : V3.green)
            } else {
                switch confirm {
                case .recorded(let card):
                    recordedRow(card)
                case .choices(let options):
                    // 账户、「还是记上」：点一下等于自己打了这句
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { chips(options) }
                        VStack(alignment: .leading, spacing: 8) { chips(options) }
                    }
                case .receipt(let place, let amount, let account):
                    HStack(spacing: 8) {
                        Button("记好") {
                            let ok = state.change("记好了 · 超市 \(amount.v3) · \(account)", kind: .add) {
                                try $0.record(name: "超市", emoji: "🛒", amount: amount, account: account, place: place, tag: "拍小票")
                            }
                            if ok { mark("记好了，记错了点底下的「撤销」") }
                        }
                        .buttonStyle(.v3(.primary, .small))
                        Button("改一下") {
                            mark("去改了")
                            state.manualPrefill = (place, amount)
                            state.closeChat(); state.open(.manual)
                        }
                        .buttonStyle(.v3(.ghost, .small))
                    }
                case .realStatement(let name, let account, let added):
                    HStack(spacing: 8) {
                        Button("导进来") {
                            if let done = state.importStatement(name, account: account) { mark("进来 \(done.fresh) 笔，放在「\(account)」。不对就点底下的「撤销」") }
                        }
                        .buttonStyle(.v3(.primary, .small)).disabled(added == 0)
                        Button(picking ? "收起" : "换个账户") { withAnimation(.snappy(duration: 0.15)) { picking.toggle() } }
                            .buttonStyle(.v3(.ghost, .small))
                    }
                    if picking {
                        // 换一个账户：重新数一遍（还是只数不写）
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(state.statementAccounts.filter { $0 != account }, id: \.self) { other in
                                Button(other) {
                                    let next = state.statementReply(name, account: other)
                                    if let i = state.chat.firstIndex(where: { $0.id == message.id }) {
                                        state.chat[i].text = next.text; state.chat[i].confirm = next.confirm
                                    }
                                    picking = false
                                }
                                .buttonStyle(.v3(.ghost, .small))
                            }
                        }
                    }
                case .statement(_, _, let added, _):
                    HStack(spacing: 8) {
                        Button("导进来") {
                            mark("在导了，进度在流水页顶上")
                            state.closeChat(); state.importSample(dropped: true)
                        }
                        .buttonStyle(.v3(.primary, .small)).disabled(added == 0)
                        Button("先看看") {
                            let rows = V3State.demoBook.entries.filter { $0.side == .life }.prefix(3)
                            let lines = rows.map { "\($0.name) \($0.amount.v3)" }.joined(separator: "、")
                            state.chat.append(.init(mine: false, text: "前几笔是：\(lines)。看着对就点上面的「导进来」。"))
                        }
                        .buttonStyle(.v3(.ghost, .small))
                    }
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: 440, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16).fill(.white).overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(V3.ink, lineWidth: 2)))
    }
}

struct V3BuyCard: View {
    let message: V3State.ChatMessage
    let check: PurchaseCheck
    @Environment(V3State.self) private var state

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(check.name).font(V3.font(16, .heavy)).foregroundStyle(V3.ink).lineLimit(1)
                Spacer(minLength: 8)
                V3Amount(check.price.v3, size: 18, weight: .heavy)
            }
            HStack(alignment: .top, spacing: 22) {
                V3KV(value: check.leftAfter.v3Short, label: "买了这个月还能随便花", color: check.leftAfter >= .zero ? V3.navy : V3.red)
                if let d = check.days { V3KV(value: "\(d) 天", label: "等于平时几天的花销") }
                if let w = check.weeksLate { V3KV(value: "晚 \(w) 周", label: "从目标里拿的话") }
            }
            Text(check.line).font(V3.font(15, .bold)).foregroundStyle(check.verdict == .no ? V3.red : V3.ink)
            if message.done.isEmpty {
                HStack(spacing: 8) {
                    Button("先放着想想") {
                        if state.change("放进想要清单了：\(check.name)", { try $0.addWanted(name: check.name, price: check.price) }) { mark("放进想要清单了，在「目标」页") }
                    }
                    .buttonStyle(.v3(check.verdict == .ok ? .ghost : .primary, .small))
                    Button("就买了") {
                        guard let acc = state.book.accounts(for: .pay, side: .life).first?.name else { state.fail("还没有能付钱的账户，先去家底加一个"); return }
                        if state.change("记好了 · \(check.name) \(check.price.v3) · \(acc)", kind: .add, { try $0.record(name: check.name, emoji: "🛍", amount: check.price, account: acc, tag: "跟夏夏说的") }) { mark("记了一笔，\(acc)") }
                    }
                    .buttonStyle(.v3(check.verdict == .ok ? .primary : .ghost, .small))
                }
            } else {
                V3Tag(text: message.done, tone: .green)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14).frame(width: 520, alignment: .leading)
        .v3Sticker(radius: 18, depth: 3)
    }

    private func mark(_ text: String) {
        if let i = state.chat.firstIndex(where: { $0.id == message.id }) { withAnimation(.snappy) { state.chat[i].done = text } }
    }
}
#endif
