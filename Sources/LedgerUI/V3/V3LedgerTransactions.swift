#if os(macOS)
import FinanceCore
import SwiftUI

/// Filters the real ledger directly so older entries and movements between accounts stay available.
struct V3LedgerTransactionFilter: Equatable {
    var query = ""
    var range: DateRange = .all
    var month: YearMonth?
    var account: String?
    var category: String?
    var tag: String?
    var direction: Direction = .all
    var onlyAI = false

    enum DateRange: String, CaseIterable {
        case all = "全部日期", today = "今天", week = "近 7 天", month = "近 30 天"

        var daysBack: Int? {
            switch self {
            case .all: nil
            case .today: 0
            case .week: 6
            case .month: 29
            }
        }
    }

    enum Direction: String, CaseIterable {
        case all = "全部类型", income = "收入", expense = "支出", movement = "资金往来"
    }

    static func available(in ledger: Ledger, shop: Bool, showPrivate: Bool) -> [Transaction] {
        let hidden = showPrivate ? [] : ledger.privateAccountIDs
        let business = Set(ledger.books.filter(\.isBusiness).map(\.id))
        return ledger.transactions.filter { tx in
            let isBusiness = tx.bookID.map(business.contains) ?? false
            return !hidden.contains(tx.accountID) && isBusiness == shop
        }
    }

    func includes(_ tx: Transaction, today: LocalDate, accountName: String, amount: String, recordedByAI: Bool = false,
                  expenseCategories: Set<String> = [Transaction.refundCategory]) -> Bool {
        if let month, tx.date.yearMonth != month { return false }
        if let days = range.daysBack, tx.date < today.adding(days: -days) || tx.date > today { return false }
        if let account, tx.accountID != account { return false }
        if let category, (tx.category ?? "未分类") != category { return false }
        if let tag, !tx.tagList.contains(tag) { return false }
        if onlyAI && !recordedByAI { return false }
        switch direction {
        case .all: break
        case .income: guard tx.isPlainEntry, Summaries.countsAsIncome(tx, expenseCategories: expenseCategories) else { return false }
        case .expense: guard tx.isPlainEntry, !Summaries.countsAsIncome(tx, expenseCategories: expenseCategories) else { return false }
        case .movement: guard !tx.isPlainEntry else { return false }
        }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return term.isEmpty || tx.matches(term) || accountName.localizedCaseInsensitiveContains(term) || amount.contains(term)
    }
}

struct V3LedgerTransactions: View {
    @Environment(V3State.self) private var state
    let model: LedgerModel
    var shop = false
    @State private var filter = V3LedgerTransactionFilter()
    @State private var selection: Set<UUID> = []
    @FocusState private var searchFocused: Bool

    var body: some View {
        let all = V3LedgerTransactionFilter.available(in: model.ledger, shop: shop, showPrivate: model.showPrivate)
        let authors = filter.onlyAI ? model.authors : [:]
        let expenseCategories = filter.direction == .income || filter.direction == .expense ? Summaries.expenseCategories(all) : []
        let items = all.filter { tx in
            filter.includes(tx, today: state.bookToday, accountName: model.accountName(tx.accountID),
                            amount: tx.amount.display(in: model.ledger.currency(ofAccount: tx.accountID)),
                            recordedByAI: authors[tx.id].map { !model.isMe($0) } ?? false,
                            expenseCategories: expenseCategories)
        }.sorted { ($0.date, $0.description, $0.id.uuidString) > ($1.date, $1.description, $1.id.uuidString) }
        let visibleIDs = items.map(\.id)
        let selected = selection.intersection(visibleIDs)
        let picked = selected.isEmpty ? items.first : items.first { selected.contains($0.id) }
        V3Cols(left: 1.55, right: 1) {
            V3GrowCard(spacing: 8) {
                if let progress = state.importProgress {
                    HStack {
                        V3Label("正在读 \(progress.name) \(progress.read)/\(progress.total)").fixedSize()
                        V3Bar(fraction: Double(progress.read) / Double(max(1, progress.total)), height: 8)
                        Button("停下") { state.stopImport() }.buttonStyle(.v3(.ghost, .small))
                    }
                }
                if !shop, let q = state.placeQuestion {
                    V3Ask(face: "think", text: "\(q.place) 那 \(q.amount.v3Short)，算\(q.category)？") {
                        Button("好") { state.answerPlaceQuestion(q, yes: true) }.buttonStyle(.v3(.primary, .small))
                        Button("不是") { state.answerPlaceQuestion(q, yes: false) }.buttonStyle(.v3(.ghost, .small))
                    }
                }
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(V3.ink2)
                    TextField("搜商户、账户、备注、标签、金额", text: $filter.query)
                        .textFieldStyle(.roundedBorder).focused($searchFocused)
                    Button("导入流水") { state.handToXia() }.buttonStyle(.v3(.ghost, .small))
                        .disabled(state.importProgress != nil)
                }
                filters(all)
                if items.isEmpty {
                    let term = filter.query.trimmingCharacters(in: .whitespacesAndNewlines)
                    V3Label(term.isEmpty ? (filter == .init() ? "还没有流水。" : "没有符合筛选条件的流水。") : "没找到「\(term)」。")
                        .padding(.top, 14)
                    Spacer()
                } else {
                    ScrollViewReader { scroll in
                        rows(items, focused: picked?.id)
                            .onAppear { if let id = selection.first { scroll.scrollTo(id, anchor: .center) } }
                            .onChange(of: state.txFocus) { _, id in
                                if let id { scroll.scrollTo(id, anchor: .center) }
                            }
                    }
                }
            }
        } trailing: {
            V3GrowCard(spacing: 8) {
                ScrollView {
                    if selected.count > 1 {
                        V3CardTitle("已选 \(selected.count) 笔")
                        BulkActions(ids: selected) { selection = [] }
                    } else if let picked {
                        VStack(alignment: .leading, spacing: 12) {
                            TransactionDetail(tx: picked, onTag: { filter.tag = $0 }, useCard: false, showsLegacyChat: false)
                            if !shop, picked.isPlainEntry, picked.amount.isExpense {
                                let marked = isSurprise(picked)
                                Button(marked ? "算回平时的开销" : "标成意外开销") {
                                    model.perform { try $0.markOneOff([picked.id], oneOff: !marked, author: model.author) }
                                }
                                .buttonStyle(.v3(.ghost, .small))
                            }
                        }
                        .id(picked.id)
                    } else {
                        V3Label("点左边一笔看详情。按住 ⌘ 或 ⇧ 选多笔。").frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .environment(model)
        .task(id: visibleIDs) {
            await Task.yield()
            guard !Task.isCancelled else { return }
            let remaining = selection.intersection(visibleIDs)
            if remaining != selection { selection = remaining }
        }
        .onChange(of: model.focusSearch) { _, value in
            if value { searchFocused = true; model.focusSearch = false }
        }
        .onChange(of: state.txFocus) { _, _ in takeFocus() }
        .onChange(of: state.txQuery) { _, _ in if !shop { takeFocus() } }
        .onChange(of: state.txCategory) { _, _ in if !shop { takeFocus() } }
        .onAppear {
            takeFocus()
            if model.focusSearch { searchFocused = true; model.focusSearch = false }
        }
    }

    private func isSurprise(_ tx: Transaction) -> Bool {
        if let flag = model.ledger.profile.oneOff?[tx.id.uuidString] { return flag }
        let month = TrialBook.MonthKey(tx.date.year, tx.date.month)
        return state.book.surprises(in: month).contains { $0.id == tx.id }
    }

    private func takeFocus() {
        if let id = state.txFocus {
            filter = .init()
            selection = [id]
            state.txFocus = nil
        }
        guard !shop else { return }
        if state.txCategory != nil || state.resetTransactionFilters {
            filter = .init(month: state.txMonth, category: state.txCategory)
            state.txMonth = nil
            state.txCategory = nil
            state.resetTransactionFilters = false
        }
        if let query = state.txQuery { filter = .init(query: query); state.txQuery = nil }
    }

    private func filters(_ all: [Transaction]) -> some View {
        let months = Set(all.map { $0.date.yearMonth }).sorted(by: >)
        let categories = Set(all.map { $0.category ?? "未分类" }).sorted()
        let tags = Set(all.flatMap(\.tagList)).sorted()
        let accountIDs = Set(all.map(\.accountID))
        return FlowLayout(spacing: 6) {
            Menu(filter.month?.description ?? filter.range.rawValue) {
                ForEach(V3LedgerTransactionFilter.DateRange.allCases, id: \.self) { range in
                    Button(range.rawValue) { filter.range = range; filter.month = nil }
                }
                if !months.isEmpty { Divider() }
                ForEach(months, id: \.self) { month in
                    Button(month.description) { filter.month = month; filter.range = .all }
                }
            }
            Menu(filter.account.map(model.accountName) ?? "账户") {
                Button("全部账户") { filter.account = nil }
                ForEach(accountIDs.sorted(), id: \.self) { id in
                    Button(model.accountName(id)) { filter.account = id }
                }
            }
            Menu(filter.category ?? "分类") {
                Button("全部分类") { filter.category = nil }
                ForEach(categories, id: \.self) { category in Button(category) { filter.category = category } }
            }
            Menu(filter.direction.rawValue) {
                ForEach(V3LedgerTransactionFilter.Direction.allCases, id: \.self) { direction in
                    Button(direction.rawValue) { filter.direction = direction }
                }
            }
            if !tags.isEmpty {
                Menu(filter.tag.map { "#\($0)" } ?? "标签") {
                    Button("全部标签") { filter.tag = nil }
                    ForEach(tags, id: \.self) { tag in Button("#\(tag)") { filter.tag = tag } }
                }
            }
            Toggle("只看 AI 记的", isOn: $filter.onlyAI).toggleStyle(.checkbox)
            if filter != .init() {
                Button("清除筛选") { filter = .init() }.buttonStyle(.plain).foregroundStyle(V3.navy)
            }
        }
        .font(.system(size: 12))
    }

    private func rows(_ items: [Transaction], focused: UUID?) -> some View {
        let groups = Dictionary(grouping: items, by: \.date)
        return List(selection: $selection) {
            ForEach(groups.keys.sorted(by: >), id: \.self) { date in
                if let transactions = groups[date] {
                    Section {
                        ForEach(transactions) { tx in
                            let code = model.ledger.currency(ofAccount: tx.accountID)
                            V3Row(emoji: tx.category.flatMap { model.ledger.categoryEmojis[$0] } ?? LedgerBridge.icon(for: tx.category ?? ""), name: Merchant.display(tx.description),
                                  meta: [tx.category, model.accountName(tx.accountID)].compactMap { $0 }.joined(separator: " · "),
                                  amount: tx.amount.display(in: code), color: tx.amount.isIncome ? V3.green : V3.navy,
                                  tag: tx.source ?? "", compact: true)
                                .tag(tx.id)
                                .listRowBackground(selection.isEmpty && tx.id == focused ? V3.bg : Color.clear)
                                .accessibilityAddTraits(tx.id == focused ? .isSelected : [])
                        }
                    } header: {
                        let total = transactions.filter(\.isPlainEntry).reduce(Money.zero) { $0 + model.ledger.baseAmount($1) }
                        HStack {
                            Text(date.description)
                            Spacer()
                            Text("当日收支 \(total.display(in: model.ledger.baseCurrency))")
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .accessibilityIdentifier("v3-ledger-transactions")
    }
}
#endif
