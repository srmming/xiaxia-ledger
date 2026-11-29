#if os(macOS)
import AppKit
import FinanceCore
import SwiftUI
import UniformTypeIdentifiers

// 记一笔（弹出来的面板）、问夏夏（右边滑出来）、设置、改动记录。

// MARK: - 记一笔

struct V3AddSheet: View {
    @Environment(V3State.self) private var state
    /// 用哪种方式记：0 说一句、1 自己填。记住上次用的。小票、流水文件不在这里，交给夏夏。
    @AppStorage("xiaxia.v3.addWay") private var way = 0
    @State private var text = ""
    /// 这句话没说怎么付时，问一次；默认先指着第一个。
    @State private var pay = 0
    @State private var receipt: NSImage?
    @FocusState private var focused: Bool
    static let ways = ["说一句", "自己填"]

    /// 话里提到的哪天（「昨天」「上周五」「12 号」）；没提就是今天。日期那几个字先拿掉再认金额。
    private var said: (daysAgo: Int, rest: String) { QuickDate.extract(text, today: state.book.todayDate) ?? (0, text) }
    private var parsed: QuickPhrase? { QuickPhrase.parse(said.rest) }
    private var accounts: [String] { state.book.accounts(for: .pay, side: .life).map(\.name) }
    /// 话里自己说了怎么付（「现金」「刷卡」或者账户的名字）。
    private var saidAccount: String? {
        if let hit = accounts.first(where: { text.contains($0) }) { return hit }
        if text.contains("现金"), accounts.contains("现金") { return "现金" }
        if text.contains("刷卡") || text.contains("卡付"), let card = accounts.first(where: { $0.contains("卡") }) { return card }
        return nil
    }

    var body: some View {
        ZStack {
            V3.ink.opacity(0.42).onTapGesture { close() }.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    // 三段等宽：先选用哪种方式，下面才出现那种方式的内容
                    HStack(spacing: 0) {
                        ForEach(Array(Self.ways.enumerated()), id: \.offset) { i, w in
                            Button { withAnimation(.snappy(duration: 0.2)) { way = i } } label: {
                                Text(w).font(V3.font(14, .bold)).foregroundStyle(way == i ? .white : V3.ink)
                                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                                    .background { if way == i { Capsule().fill(V3.navy) } }
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                            .accessibilityAddTraits(way == i ? .isSelected : [])
                        }
                    }
                    .padding(3).background(Capsule().fill(V3.soft))
                    Button { close() } label: { Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(V3.ink2).frame(width: 26, height: 26) }
                        .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("关掉")
                }
                switch way {
                case 1: V3ManualSheet(embedded: true) { close() }
                default: sayWay
                }
            }
            .padding(.horizontal, 26).padding(.vertical, 22)
            .frame(width: way == 1 ? 640 : 560)
            .v3Sticker(radius: 26, depth: 6)
            .accessibilityAddTraits(.isModal)
        }
        .onAppear { if way > 1 { way = 0 }; focused = true }
    }

    // MARK: 说一句

    @ViewBuilder private var sayWay: some View {
        let q = parsed
        let said = saidAccount
        HStack(spacing: 10) {
            TextField("咖啡 3,2 现金", text: $text).textFieldStyle(.plain).font(V3.font(22, .heavy)).foregroundStyle(V3.ink).focused($focused)
                .onSubmit { save(q) }
                .padding(.horizontal, 20).padding(.vertical, 14)
                .background(RoundedRectangle(cornerRadius: 20).fill(.white).overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(V3.ink, lineWidth: 2.5)))
                .accessibilityLabel("说一句")
            // 麦克风：说出来的字进输入框。这里不自动记，认出来的那一笔先给你看一眼再按「记好」
            V3MicButton(live: { text = $0 }, done: { text = $0 })
        }
        if let receipt { receiptChip(receipt) }
        if let q {
            HStack(spacing: 12) {
                V3Ico(emoji: q.emoji, size: 40)
                VStack(alignment: .leading, spacing: 0) {
                    Text(q.name).font(V3.font(16, .heavy)).lineLimit(1)
                    Text("\(QuickDate.label(daysAgo: self.said.daysAgo, today: state.book.todayDate)) · \(said ?? (accounts.indices.contains(pay) ? accounts[pay] : ""))").font(V3.font(12.5, .regular)).foregroundStyle(V3.ink2)
                }
                Spacer(minLength: 6)
                V3Amount((-q.amount).v3, size: 22, weight: .heavy)
                Button("改") { state.manualPrefill = (q.name, q.amount); withAnimation(.snappy(duration: 0.2)) { way = 1 } }.buttonStyle(.v3(.ghost, .small)).help("改日期、账户、分类、备注")
            }
            .padding(.horizontal, 16).padding(.vertical, 12).background(RoundedRectangle(cornerRadius: 16).fill(V3.bg))
            if said == nil, accounts.count > 1 {
                HStack(spacing: 8) {
                    Text("怎么付的？").font(V3.font(13, .semibold)).foregroundStyle(V3.ink2)
                    ForEach(Array(accounts.prefix(4).enumerated()), id: \.offset) { i, a in
                        Button { withAnimation(.snappy(duration: 0.12)) { pay = i } } label: {
                            Text(a).font(V3.font(13, .bold)).foregroundStyle(pay == i ? .white : V3.ink)
                                .padding(.horizontal, 12).padding(.vertical, 5)
                                .background(Capsule().fill(pay == i ? V3.navy : .white).overlay(Capsule().strokeBorder(V3.ink, lineWidth: 1.5)))
                        }
                        .buttonStyle(.plain).accessibilityAddTraits(pay == i ? .isSelected : [])
                    }
                }
            }
        } else if !text.trimmingCharacters(in: .whitespaces).isEmpty || receipt != nil {
            Text(receipt != nil ? "多少钱？" : "没听出多少钱，带上数字再说一遍").font(V3.font(13.5, .semibold)).foregroundStyle(V3.ink2)
        }
        HStack(spacing: 10) {
            V3Label("记完这个月还能随便花 \((state.book.month.left - (q?.amount ?? .zero)).v3)", size: 13)
            Spacer(minLength: 8)
            Button("记好 ↩") { save(q) }.buttonStyle(.v3).disabled(q == nil)
            // ⌘↩：记好，清空接着记下一笔
            Button("") { save(q, keepOpen: true) }.keyboardShortcut(.return, modifiers: .command).frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
        }
    }

    private func receiptChip(_ img: NSImage) -> some View {
        HStack(spacing: 8) {
            Image(nsImage: img).resizable().scaledToFill().frame(width: 40, height: 40).clipShape(RoundedRectangle(cornerRadius: 8))
            Text("小票").font(V3.font(13, .bold))
            Button { withAnimation(.snappy(duration: 0.15)) { receipt = nil } } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(V3.ink2).frame(width: 20, height: 20)
            }
            .buttonStyle(.plain).accessibilityLabel("去掉这张小票")
        }
        .padding(6).background(RoundedRectangle(cornerRadius: 12).fill(V3.bg))
    }

    private func save(_ q: QuickPhrase?, keepOpen: Bool = false) {
        guard let q else { return }
        let account = saidAccount ?? (accounts.indices.contains(pay) ? accounts[pay] : accounts.first ?? "")
        guard state.record(q, account: account, place: receipt != nil ? "小票" : "", daysAgo: said.daysAgo) else { return }
        text = ""; receipt = nil
        if keepOpen { focused = true } else { close() }
    }

    private func close() { withAnimation(.snappy(duration: 0.2)) { state.showAdd = false } }
}

// MARK: - 改动记录

struct V3LogPage: View {
    static func emoji(_ k: ChangeRecord.Kind) -> String {
        switch k {
        case .add, .capture: "✏️"
        case .categorize: "🏷"
        case .importBatch: "📥"
        case .goalDeposit, .goal: "⭐"
        case .subscription: "🔁"
        case .account: "🏦"
        case .debt, .repay: "💳"
        case .delete, .remove: "🗑"
        case .transfer: "🔄"
        default: "📝"
        }
    }
    @Environment(V3State.self) private var state
    @State private var author: String?

    private var authors: [String] {
        let names = Set(state.changeHistory.map(\.author)).union([state.author])
        return names.sorted()
    }

    var body: some View {
        TimelineView(.everyMinute) { clock in
            log(at: clock.date)
        }
    }

    private func log(at date: Date) -> some View {
        let today = state.changesToday(at: date, author: author)
        let calendar = Calendar.current
        let monthChanges = state.changeHistory.filter {
            !$0.undone && (author == nil || $0.author == author) &&
                calendar.isDate($0.createdAt, equalTo: date, toGranularity: .month)
        }
        let imported = monthChanges.filter { $0.kind == .importBatch }.reduce(0) { $0 + $1.transactionIDs.count }
        let mine = monthChanges.count { state.model?.isMe($0.author) ?? ($0.author == state.author) }
        let earlier = state.changeHistory.filter {
            (author == nil || $0.author == author) && calendar.compare($0.createdAt, to: date, toGranularity: .day) == .orderedAscending
        }
        return V3Cols(left: 1.6, right: 1) {
            V3GrowCard(spacing: 4) {
                V3CardTitle("今天", note: "\(today.count { !$0.undone }) 次改动")
                if today.isEmpty { V3Label("今天没有改动。").padding(.top, 10) }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(today) { item in row(item, earlier: false) }
                        if !earlier.isEmpty {
                            V3CardTitle("更早").padding(.top, 12)
                            ForEach(earlier) { item in row(item, earlier: true) }
                        }
                    }
                }
            }
        } trailing: {
            VStack(spacing: 16) {
                V3Card {
                    V3CardTitle("只看谁改的")
                    FlowLayout(spacing: 6) {
                        authorChip(nil, title: "全部")
                        ForEach(authors, id: \.self) { name in
                            authorChip(name, title: name == "夏夏" ? "夏夏自己认的" : name)
                        }
                    }
                }
                V3GrowCard {
                    Spacer(minLength: 0)
                    VStack(alignment: .leading, spacing: 2) {
                        V3Label("这个月", size: 12.5)
                        Text("导入 \(imported) 笔流水 · 你改了 \(mine) 次").font(V3.num(16)).contentTransition(.numericText())
                    }
                    .padding(.horizontal, 12).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 14).fill(V3.bg))
                }
            }
        }
    }

    private func authorChip(_ name: String?, title: String) -> some View {
        Button { withAnimation(.snappy(duration: 0.15)) { author = name } } label: {
            Text(title).font(V3.font(12.5, .bold)).foregroundStyle(author == name ? .white : V3.ink)
                .padding(.horizontal, 11).padding(.vertical, 5)
                .background(Capsule().fill(author == name ? V3.navy : .white).overlay(Capsule().strokeBorder(V3.ink, lineWidth: 1.5)))
        }
        .buttonStyle(V3SinkStyle(depth: 2))
        .accessibilityAddTraits(author == name ? .isSelected : [])
    }

    private func row(_ item: ChangeRecord, earlier: Bool) -> some View {
        VStack(spacing: 0) {
            V3Divider()
            HStack(spacing: 12) {
                V3Ico(emoji: Self.emoji(item.kind))
                VStack(alignment: .leading, spacing: 0) {
                    Text(item.summary).font(V3.font(14, .bold)).lineLimit(1).strikethrough(item.undone).foregroundStyle(item.undone ? V3.ink2 : V3.ink)
                    Text(item.createdAt.formatted(date: earlier ? .abbreviated : .omitted, time: .shortened))
                        .font(V3.font(12.5, .regular)).foregroundStyle(V3.ink2)
                }
                Spacer(minLength: 6)
                V3Tag(text: item.author, tone: item.author == "夏夏" ? .green : item.author == "Claude" ? .gold : .blue)
                if item.undone { V3Tag(text: "已撤销", tone: .blue) }
                if state.canUndoFromLog(item.id) {
                    Button("撤销") { state.undo(change: item.id) }
                        .buttonStyle(.v3(.ghost, .small))
                        .accessibilityLabel("撤销：\(item.summary)")
                        .help(state.real == nil ? "它后面做的也会一起撤回" : "撤销这条改动")
                }
            }
            .padding(.vertical, 8)
        }
    }
}
#endif
