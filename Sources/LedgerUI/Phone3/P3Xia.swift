#if os(iOS)
import FinanceCore
import PhotosUI
import SwiftUI

// 问夏夏：像微信的对话页。拍照或贴图问「要不要买」，夏夏按规则算三件事再给一句意见。
// 示例里不连 AI：夏夏的回话是按固定规则写的。

struct P3Chat {
    enum Action: Equatable {
        /// 听懂的一句（花了、收了、还款、转账、借出、别人还我），记的时候交给 TrialBook.record(_:account:)，和 Mac 同一处
        /// 现在只有「要不要买」卡片上的「买了，记一笔」用；说一句记账走 P3ChatTurns（ChatEntryFlow）。
        case phrase(QuickPhrase, account: String)
    }

    struct Msg: Identifiable {
        enum Who { case me, xia }
        let id = UUID()
        var who: Who
        var text = ""
        var image: Image?
        var check: PurchaseCheck?
        /// 记账回合的回话：记好的那一笔（能撤销）、要选的账户、重复时的「还是记上」。
        var reply: P3ChatReply?
        /// 胶囊点过了，或者后面又说了别的：不再显示。
        var chipsUsed = false
        var done = ""
        var time = Date()
    }

    enum Outgoing {
        case text(String, displayText: String?, sentAt: Date, side: TrialBook.Side)
        case image(Image)
    }

    var messages: [Msg] = []
    var unread = 0

    /// 开头那句：夏夏说的每句话都要能从账本算出来（和 Mac 一样用 savingRemark），没什么可说就不说。
    init(book: TrialBook? = nil) {
        guard let book, let line = book.savingRemark else { return }
        messages = [Msg(who: .xia, text: line)]
        unread = 1
    }
    /// 刚发了一张图，等用户说是什么、多少钱。
    var waitingPrice = false

    var lastLine: String {
        guard let m = messages.last else { return "有什么想问的，直接说" }
        if m.image != nil { return "[图片]" }
        if let c = m.check { return "\(c.name) \(c.price.p3Short)：\(c.line)" }
        return ChatMarkdown.plain(m.text)
    }
    var lastTime: String { (messages.last?.time ?? Date()).formatted(date: .omitted, time: .shortened) }

    mutating func demoWant(book: TrialBook) {
        messages.append(Msg(who: .me, image: Image(systemName: "shoe.2.fill")))
        messages.append(Msg(who: .xia, text: "这是什么？多少钱？比如「跑鞋 95」"))
        messages.append(Msg(who: .me, text: "跑鞋 95"))
        if let c = try? book.checkPurchase(name: "跑鞋", price: Money(cents: 95_00)) { messages.append(Msg(who: .xia, check: c)) }
        unread = 0
    }
}

extension P3State {
    func chatSend(_ raw: String, displayText: String? = nil) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        chatQueue.append(.text(text, displayText: displayText, sentAt: useChatDay(chatClock()), side: side))
        deliverQueuedChat()
    }

    private func deliverQueuedChat() {
        while let message = chatQueue.next() {
            switch message {
            case .text(let text, let displayText, let sentAt, let side):
                if deliverChat(text, displayText: displayText, sentAt: sentAt, entrySide: side) { return }
            case .image(let image):
                withAnimation(.snappy(duration: 0.2)) { chat.messages.append(.init(who: .me, image: image)) }
                chat.waitingPrice = true
                appendXia(.init(who: .xia, text: "这是什么？多少钱？比如「跑鞋 95」"))
            }
            chatQueue.finish()
        }
    }

    /// 返回 true 表示正在等模型，收到回复前队列不会继续。
    private func deliverChat(_ text: String, displayText: String?, sentAt: Date, entrySide: TrialBook.Side) -> Bool {
        let language = chatTurns.language(for: text)
        // 之前那几个胶囊只管上一问：又说了一句就收起来
        for i in chat.messages.indices where chat.messages[i].reply?.chips.isEmpty == false { chat.messages[i].chipsUsed = true }
        withAnimation(.snappy(duration: 0.2)) { chat.messages.append(.init(who: .me, text: displayText ?? text)) }
        // 刚发了一张图：这句是在说那是什么、多少钱
        if chat.waitingPrice {
            if let want = PurchaseCheck.parseWant(text), let c = try? book.checkPurchase(name: want.name, price: want.price) {
                chat.waitingPrice = false
                appendXia(.init(who: .xia, check: c))
            } else {
                appendXia(.init(who: .xia, text: tr("没看到价钱。说一下多少钱就行，比如「跑鞋 95」")))
            }
            return false
        }
        // 每一句先过和 Mac 同一个记账流程：记、问账户、重复、改、撤销、「？」都在这里
        let now = useChatDay(chatClock())
        if let reply = chatTake(chatTurns.step(text, book: book, side: entrySide, now: now, sentAt: sentAt), language: language) {
            appendXia(.init(who: .xia, text: reply.text, reply: reply))
            return false
        }
        if ["买", "要不要", "值得", "想要"].contains(where: text.contains),
           let want = PurchaseCheck.parseWant(text), let c = try? book.checkPurchase(name: want.name, price: want.price) {
            appendXia(.init(who: .xia, check: c))
        } else if let answer = localAnswer(text, side: entrySide) {
            appendXia(.init(who: .xia, text: answer))
        } else if ai.hasKey {
            let history = chat.messages.dropLast().suffix(6).compactMap { m -> OpenRouterWire.ChatTurn? in
                let line = m.reply?.text ?? m.text
                return line.isEmpty ? nil : .init(mine: m.who == .me, text: line)
            }
            Task { @MainActor in
                defer {
                    self.chatQueue.finish()
                    self.deliverQueuedChat()
                }
                // 带数字的：先请 OpenRouter 只拆字段，再照原话核对一遍，能记就记
                if text.contains(where: \.isNumber) {
                    let understood = await self.ai.understand(text, accountChoices: self.book.chatAccountChoices(), now: sentAt)
                    if let understood {
                        let now = self.useChatDay(self.chatClock())
                        let step = self.chatTurns.step(text, book: self.book, side: entrySide, now: now, understood: understood, sentAt: sentAt)
                        if let reply = self.chatTake(step, language: language) {
                            self.appendXia(.init(who: .xia, text: reply.text, reply: reply))
                            return
                        }
                    }
                }
                let answer = await self.ai.chat(text, numbers: self.book.numbersCard, history: Array(history),
                                                pending: self.chatTurns.pending?.summary)
                self.appendXia(.init(who: .xia, text: answer ?? tr("这会儿没连上 OpenRouter，等一下再问我。")))
            }
            return true
        } else {
            appendXia(.init(who: .xia, text: tr("这句我没听懂。想记账直接说「午饭 12,5」；想问要不要买，发张图或者说「想买 xx 多少钱」。")))
        }
        return false
    }

    /// 夏夏说新的一句（本地能答的马上答，连着说几句时顺序不乱）：前面还亮着的胶囊只管上一问，收起来。
    private func appendXia(_ m: P3Chat.Msg) {
        for i in chat.messages.indices where chat.messages[i].reply?.chips.isEmpty == false { chat.messages[i].chipsUsed = true }
        withAnimation(.snappy(duration: 0.25)) { chat.messages.append(m) }
    }

    /// 照 step 的结果写账、拿回话（.pass 返回 nil）。说「撤销」撤掉的那笔，原来的气泡也标成撤销了。
    private func chatTake(_ step: ChatStep, language: AppLanguage) -> P3ChatReply? {
        let undoing = step == .undo ? chatTurns.lastRecorded?.changeID : nil
        let reply = chatTurns.take(step, writer: self, language: language)
        if let undoing, !canUndo(undoing) {
            for i in chat.messages.indices where chat.messages[i].reply?.changeID == undoing { chat.messages[i].done = chat.messages[i].reply?.localized("撤销了") ?? tr("撤销了") }
        }
        return reply
    }

    /// 气泡上点了「撤销」。
    func chatUndo(message id: UUID) {
        guard !chatQueue.isProcessing, let i = chat.messages.firstIndex(where: { $0.id == id }), let change = chat.messages[i].reply?.changeID else { return }
        if chatTurns.undoTapped(change, writer: self) {
            chatMark(id, chat.messages[i].reply?.localized("撤销了") ?? tr("撤销了"))
        }
    }

    func chatMoveToToday(message id: UUID) {
        guard !chatQueue.isProcessing, let index = chat.messages.firstIndex(where: { $0.id == id && $0.done.isEmpty }),
              let reply = chat.messages[index].reply, let change = reply.changeID, canUndo(change) else { return }
        _ = useChatDay(chatClock())
        if let updated = chatTurns.moveToToday(reply, writer: self) {
            chat.messages[index].reply = updated
            chat.messages[index].text = updated.text
        }
    }

    /// 不用 AI 也答得上的：这个月还能花多少、花了多少、家底多少。数都是 app 自己算的。
    private func localAnswer(_ text: String, side: TrialBook.Side) -> String? {
        if let answer = book.chatNumbersAnswer(text, side: side) { return answer }
        let b = book
        let m = b.month
        if ["还能花", "能花多少", "还剩多少", "还剩", "随便花"].contains(where: text.contains) {
            if side == .biz {
                let s = b.shopMonth()
                return "店里这个月收进来 \(s.income.p3)，开销 \(s.costs.p3)，真正赚了 \(s.earned.p3)。"
            }
            return m.left > .zero
                ? "这个月现在还能随便花 \(m.left.p3)，到月底还有 \(m.daysLeft) 天，一天大概 \(Money(cents: m.perDay.cents / 100 * 100).p3Short)。"
                : "这个月能随便花的已经用完了，超了 \(m.left.magnitude.p3)，到月底还有 \(m.daysLeft) 天。"
        }
        return nil
    }

    /// 点了「记下」：照听懂的那一下写进账本（先在一份副本上试一下，拿到要说的那句话，也先知道记不记得上）。
    func chatDo(_ a: P3Chat.Action) -> Bool {
        guard case let .phrase(q, account) = a else { return false }
        _ = useChatDay(chatClock())
        let draft = ChatDraft(phrase: q, account: account)
        var trial = book
        let line: String
        do { line = try trial.record(draft) }
        catch let e as TrialError { fail(e.message); return false }
        catch { fail("没记上，再试一次"); return false }
        return change(line, kind: P3ChatTurns.kind(of: q)) { _ = try $0.record(draft) }
    }

    func chatSendImage(_ image: Image) {
        chatQueue.append(.image(image))
        deliverQueuedChat()
    }

    func chatMark(_ id: UUID, _ done: String) {
        if let i = chat.messages.firstIndex(where: { $0.id == id }) { chat.messages[i].done = done }
    }
}

struct P3ChatView: View {
    var inTab = false
    @Environment(P3State.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var photo: PhotosPickerItem?
    @FocusState private var typing: Bool
    @State private var voice = SpeechDictation()
    @State private var camera = false
    @State private var pickPhoto = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if inTab {
                    Color.clear.frame(width: 44, height: 44)
                } else {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left").font(.system(size: 18, weight: .semibold)).foregroundStyle(P3.ink)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("返回")
                }
                Spacer()
                Text("夏夏").font(P3.font(17, .bold)).foregroundStyle(P3.ink)
                Spacer()
                Color.clear.frame(width: 44, height: 44)
            }
            .padding(.horizontal, 6)
            .background(P3.bg)
            P3Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 14) {
                        let status = state.ai.hasKey ? tr("夏夏用 OpenRouter 听懂你的话，记账由 app 来记") : tr("没填密钥，夏夏按固定规则回话")
                        Text(state.isReal ? status : tr("示例账本 · \(status)"))
                            .font(P3.font(11.5, .regular)).foregroundStyle(P3.ink2).padding(.top, 8)
                        if state.chat.messages.isEmpty {
                            Text("问我还能花多少、这个要不要买，或者直接说一句「咖啡 3,5」我帮你记。").font(P3.font(14, .regular)).foregroundStyle(P3.ink2)
                                .multilineTextAlignment(.center).padding(.top, 40).padding(.horizontal, 24)
                        }
                        ForEach(state.chat.messages) { m in
                            bubble(m).id(m.id)
                        }
                    }
                    .padding(.horizontal, 12).padding(.bottom, 12)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: state.chat.messages.count) { _, _ in
                    if let last = state.chat.messages.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
                .onAppear { if let last = state.chat.messages.last { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
            .background(P3.hex(0xEDEDF2))

            if state.chatQueue.isProcessing {
                Text(tr("处理中")).font(P3.font(11.5, .regular)).foregroundStyle(P3.ink2)
            }
            inputBar
        }
        .background(P3.bg)
        .fullScreenCover(isPresented: $camera) {
            P3Camera { img in
                camera = false
                if let img { state.chatSendImage(Image(uiImage: img)) }
            }
            .ignoresSafeArea()
        }
        .photosPicker(isPresented: $pickPhoto, selection: $photo, matching: .images)
        .onAppear { runIntent() }
        .onChange(of: state.chatIntent) { _, _ in runIntent() }
        .onChange(of: voice.error) { _, e in if let e { state.fail(e) } }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task {
                if let img = try? await item.loadTransferable(type: Image.self) { state.chatSendImage(img) }
                photo = nil
            }
        }
    }

    private var inputBar: some View {
        HStack(spacing: 8) {
            Button {
                openCamera()
            } label: {
                Image(systemName: "camera").font(.system(size: 20)).foregroundStyle(P3.ink).frame(width: 38, height: 40)
            }
            .accessibilityLabel("拍一张问夏夏要不要买")
            PhotosPicker(selection: $photo, matching: .images) {
                Image(systemName: "photo").font(.system(size: 19)).foregroundStyle(P3.ink).frame(width: 38, height: 40)
            }
            .accessibilityLabel("从相册选一张")
            P3MicButton(voice: voice, live: { text = $0 }) { said in
                if P3Permissions.autoSend { state.chatSend(said); text = "" } else { text = said }
            }
            TextField(voice.listening ? "在听，说完停一下就发" : "问夏夏，比如「想买跑鞋 95」", text: $text)
                .font(P3.font(15.5, .regular))
                .focused($typing)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white))
                .submitLabel(.send)
                .onSubmit(send)
            if !text.isEmpty {
                Button("发送", action: send).font(P3.font(15, .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 12).frame(height: 36).background(Capsule().fill(P3.navy))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(P3.hex(0xF6F6F8))
        .overlay(alignment: .top) { P3Divider() }
    }

    /// 有相机就直接拍；没有相机（模拟器）就打开相册，别弹一个白屏退不出来
    private func openCamera() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else { pickPhoto = true; return }
        Task { if await P3Permissions.camera() { camera = true } else { state.fail("没有相机权限，去「设置」里给夏夏账本打开相机") } }
    }

    private func runIntent() {
        guard let i = state.chatIntent else { return }
        state.chatIntent = nil
        switch i {
        case .camera: openCamera()
        case .voice:
            P3Permissions.prepare(voice)
            voice.toggle(live: { text = $0 }) { said in
                if P3Permissions.autoSend { state.chatSend(said); text = "" } else { text = said }
            }
        }
    }

    private func send() {
        state.chatSend(text)
        text = ""
    }

    @ViewBuilder private func bubble(_ m: P3Chat.Msg) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if m.who == .me { Spacer(minLength: 50) }
            if m.who == .xia {
                P3.face(m.check != nil ? "think" : "talk").resizable().scaledToFill().frame(width: 40, height: 40)
                    .background(P3.soft).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 8) {
                if let img = m.image {
                    img.resizable().scaledToFit().foregroundStyle(P3.navy).frame(maxWidth: 160, maxHeight: 180).padding(m.text.isEmpty ? 14 : 0)
                }
                if !m.text.isEmpty {
                    Text(ChatMarkdown.attributed(m.text)).font(P3.font(15.5, .regular)).foregroundStyle(P3.ink).fixedSize(horizontal: false, vertical: true)
                }
                if let c = m.check { checkCard(c, m) }
                if let r = m.reply { replyExtras(r, m) }
                if !m.done.isEmpty { P3Tag(text: m.done, tone: m.reply != nil ? .gold : .green) }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(m.who == .me ? P3.hex(0xA9C3FF) : .white))
            if m.who == .me {
                Image(systemName: "person.fill").font(.system(size: 18)).foregroundStyle(.white)
                    .frame(width: 40, height: 40).background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(P3.sky))
            }
            if m.who == .xia { Spacer(minLength: 30) }
        }
    }

    /// 记账回合的下半截：记好的那笔（已入账 · 撤销，凌晨的晚饭多一个「记在昨天 · 改」），或者要点的胶囊。
    @ViewBuilder private func replyExtras(_ r: P3ChatReply, _ m: P3Chat.Msg) -> some View {
        if let change = r.changeID, m.done.isEmpty, !state.canUndo(change) {
            // 说「撤销」时这条气泡可能还没出来：按账本里的样子显示
            P3Tag(text: r.localized("撤销了"), tone: .gold)
        } else if r.changeID != nil, m.done.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { recordedRow(r, m) }
                VStack(alignment: .leading, spacing: 8) { recordedRow(r, m) }
            }
        }
        if !r.chips.isEmpty, !m.chipsUsed {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(r.chips, id: \.self) { chip in
                        Button { state.chatSend(chip, displayText: r.chipTitle(chip)) } label: {
                            Text(r.chipTitle(chip)).font(P3.font(13.5, .bold)).foregroundStyle(P3.ink2).lineLimit(1).fixedSize()
                                .padding(.horizontal, 14).frame(minHeight: 34).background(Capsule().fill(P3.soft))
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(r.isDuplicatePrompt ? r.localized("照样记上这一笔") : r.localized("用这个账户记"))
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    @ViewBuilder private func recordedRow(_ r: P3ChatReply, _ m: P3Chat.Msg) -> some View {
        P3Tag(text: r.localized("已入账"), tone: .green)
        if r.dayInferred, r.entryID != nil {
            Button(r.localized("记在昨天 · 改")) { state.chatMoveToToday(message: m.id) }.buttonStyle(.p3(.text, .small))
                .disabled(state.chatQueue.isProcessing)
                .accessibilityHint(r.localized("改记在今天"))
        }
        Button(r.localized("撤销")) { state.chatUndo(message: m.id) }.buttonStyle(.p3(.ghost, .small))
            .disabled(state.chatQueue.isProcessing)
    }

    private func checkCard(_ c: PurchaseCheck, _ m: P3Chat.Msg) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(c.name) \(c.price.p3Short)").font(P3.font(15.5, .heavy)).foregroundStyle(P3.ink)
                Spacer()
                P3Tag(text: c.verdict == .ok ? "买得起" : c.verdict == .wait ? "先等等" : "先别买", tone: c.verdict == .ok ? .green : c.verdict == .wait ? .gold : .red)
            }
            Text(c.line).font(P3.font(15, .bold)).foregroundStyle(c.verdict == .no ? P3.red : P3.ink)
            VStack(alignment: .leading, spacing: 3) {
                fact("买完这个月还能随便花", c.leftAfter.p3Short, c.leftAfter < .zero ? P3.red : P3.navy)
                if let d = c.days { fact("等于平时几天的花销", "\(d) 天", P3.navy) }
                if let w = c.weeksLate { fact("从目标里拿，晚到", "\(w) 周", P3.navy) }
            }
            if m.done.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Button("先放着想想（48 小时）") {
                        if state.change("放进想要清单了：\(c.name)", kind: .edit, { try $0.addWanted(name: c.name, price: c.price) }) { state.chatMark(m.id, "放进想要清单了") }
                    }
                    .buttonStyle(.p3(.ghost, .small))
                    if state.book.journey.total > .zero {
                        Button("不买了，钱存进目标") {
                            if state.change("算你忍住一次 +\(c.price.p3Short)", kind: .goalDeposit, { _ = try $0.holdBack(name: c.name, amount: c.price) }) { state.chatMark(m.id, "忍住了，存进目标") }
                        }
                        .buttonStyle(.p3(.primary, .small))
                    }
                    Button("买了，记一笔") {
                        // 在哪边问的就记到哪边（店里问的记进店里）
                        var q = QuickPhrase(name: c.name, emoji: "🛍", amount: c.price)
                        q.shop = state.side == .biz
                        let from = q.shop ? (state.book.shopHeld.first?.name ?? "") : state.dailyName
                        if state.chatDo(.phrase(q, account: from)) { state.chatMark(m.id, "记好了") }
                    }
                    .buttonStyle(.p3(.ghost, .small))
                }
            }
        }
        .frame(minWidth: 230, alignment: .leading)
    }

    private func fact(_ l: String, _ v: String, _ c: Color) -> some View {
        HStack {
            Text(l).font(P3.font(13, .regular)).foregroundStyle(P3.ink2)
            Spacer()
            Text(v).font(P3.num(14, .bold)).foregroundStyle(c)
        }
    }
}
#endif
