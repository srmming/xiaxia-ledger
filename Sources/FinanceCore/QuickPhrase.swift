import Foundation

/// 「说一句」记账：从一句大白话里认出是什么、多少钱。不用 AI，没网也行。
/// 「刚才咖啡 3 块 2」→ 咖啡，3,20。认不出金额就返回 nil，让界面说人话问一句。
public struct QuickPhrase: Equatable, Sendable {
    public var name: String
    public var emoji: String
    public var amount: Money

    /// 这句话是哪一种：花了、收了、还钱、自己账户之间转、借给别人、别人还我。
    public enum Kind: Equatable, Sendable {
        case spend
        case income
        /// 还欠的钱（信用卡、分期、欠某个人的）。`to` 是话里说的那个名字。
        case repay(to: String)
        /// 自己的账户之间挪（「转 200 到储蓄」）。
        case transfer(to: String)
        /// 借给别人。
        case lend(to: String)
        /// 别人把借的钱还我。
        case repaidToMe(from: String)
        /// 向别人借了钱（钱进来，欠着）。
        case borrow(from: String)
    }
    public var kind: Kind = .spend
    /// 话里说了「店里」「进货」等：记到生意那边。
    public var shop = false

    public init(name: String, emoji: String, amount: Money, kind: Kind = .spend, shop: Bool = false) {
        self.name = name; self.emoji = emoji; self.amount = amount; self.kind = kind; self.shop = shop
    }

    /// 这句话是不是在说一笔账（要动账本）：听得出金额，而且说了记、花、买、付，或者是收了、还钱、转账、借钱这几种。
    /// 「这个值得买吗 200」这种问话不算。Mac 和手机的聊天都用这一个来判断要不要自己记，不交给聊天模型。
    public static func isBookkeeping(_ text: String) -> Bool {
        guard let q = parse(text) else { return false }
        if ["吗", "？", "?", "值得", "要不要", "能不能", "该不该", "打算", "准备", "如果"].contains(where: text.contains) { return false }
        return q.kind != .spend || ["记", "花了", "买了", "付了", "吃饭吃了", "块"].contains(where: text.contains)
    }

    /// 聊天的本地入口。常见开销可以只说名字和金额；问句、计划和数量要交回聊天。
    public static func looksLikeEntry(_ text: String) -> Bool {
        guard !excludesEntry(text), let phrase = parse(text) else { return false }
        return phrase.kind != .spend || isBookkeeping(text) || phrase.emoji != "🧾"
    }

    static func excludesEntry(_ text: String) -> Bool {
        if deniesTransaction(text) { return true }
        let chinese = ["吗", "？", "?", "¿", "值得", "要不要", "能不能", "该不该", "打算", "准备", "如果", "够不够",
                       "还够", "多少钱", "多少", "预算", "记得", "总共", "合计", "没花", "没买", "没付", "没收到",
                       "别记", "不用记", "明天", "后天", "下周", "下个月"]
        if chinese.contains(where: text.contains) { return true }
        let words = MemorySearch.key(text)
        let startsWith = ["if ", "what ", "how ", "should ", "can i ", "could i ", "will ", "would ",
                          "si ", "cuanto ", "cuanta ", "puedo ", "deberia ", "voy a ", "no registres ",
                          "i will ", "i ll ", "i plan ", "don t record ", "do not record "]
        if startsWith.contains(where: words.hasPrefix) { return true }
        return text.range(of: #"\d+(?:[.,]\d+)?"# + quantitySuffix, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static let quantitySuffix = #"\s*(?:个|份|件|杯|碗|瓶|斤|袋|包|公里|分钟|小时|岁|年|人|克|公斤|kg\b|km\b|pieces?\b|people\b|personas?\b|manzanas?\b|apples?\b)"#

    // 模型一定要照抄完整的钱数；12、12,5 都不能当成「12,50」的匹配。
    static func groundedAmount(_ literal: String, in text: String) -> Money? {
        let token = literal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, let amount = Money(parsing: token), amount > .zero else { return nil }
        let escaped = NSRegularExpression.escapedPattern(for: token)
        let pattern = #"(?<![\p{Latin}\d.,+−-])(?<!\d:)"# + escaped + #"(?![\p{Latin}\d]|[.,:]\d)"#
        return text.range(of: pattern, options: .regularExpression) == nil ? nil : amount
    }

    static func wordRange(_ word: String, in text: String) -> Range<String.Index>? {
        let pattern = #"\b"# + NSRegularExpression.escapedPattern(for: word) + #"\b"#
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive])
    }

    /// 否定交易动词和拒绝某个账户是两回事。账户否定仍可能是一笔待补全的记录。
    static func deniesTransaction(_ text: String) -> Bool {
        let pattern = #"(?:没(?:有)?|未曾?|不曾|并未)(?:真的|实际)?(?:花|买|付|消费|收到|收钱|借|还钱|转账)|(?:别|不要|不用)记(?!在)|\b(?:did not|didn ?t|never|have not|haven ?t|do not|don ?t) (?:actually )?(?:buy|pay|spend|receive|borrow|lend|repay|transfer|record)\b|\b(?:no|nunca|jamas) (?:(?:lo|la|me|he|habia|haya) )?(?:compr\w*|pag\w*|gast\w*|cobr\w*|recib\w*|prest\w*|transfer\w*|registr\w*|anot\w*)\b"#
        return MemorySearch.key(text).range(of: pattern, options: .regularExpression) != nil
    }

    /// 选择账户时分别使用肯定和否定的分句。
    static func accountClauses(in text: String) -> (affirmative: String, negative: String) {
        let boundary = #"[，,。.;；!?！？\n](?!\d)|(?<=\D),(?=\d)|\b(?:but|instead|sino|pero)\b|而是|但是|改用"#
        let clauses = text.replacingOccurrences(of: boundary, with: "\n", options: [.regularExpression, .caseInsensitive])
            .split(separator: "\n")
        let denial = #"不是|不用|没用|不选|不要|别用|并非|\b(?:no|not|never|neither|nunca|sin)\b|\b(?:didn|don|wasn|isn)['’]t\b"#
        var affirmative: [Substring] = [], negative: [Substring] = []
        for clause in clauses {
            if clause.range(of: denial, options: [.regularExpression, .caseInsensitive]) == nil {
                affirmative.append(clause)
            } else {
                negative.append(clause)
            }
        }
        return (affirmative.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines),
                negative.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func affirmativeClauses(in text: String) -> String { accountClauses(in: text).affirmative }

    static func mentions(_ label: String, in text: String) -> Bool {
        let name = MemorySearch.key(label)
        let message = MemorySearch.key(text)
        guard !name.isEmpty else { return false }
        return name.range(of: #"\p{Han}"#, options: .regularExpression) != nil
            ? message.contains(name) : wordRange(name, in: message) != nil
    }

    static let incomeWords = ["收了", "收到", "进账", "到账", "卖了", "工资", "收入", "赚了", "奖金", "退税"]

    /// 从一句话里认出是哪一种。认不出来就是花了。
    static func kind(of text: String) -> Kind {
        func capture(_ pattern: String) -> String? {
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), m.numberOfRanges > 1,
                  let r = Range(m.range(at: 1), in: text) else { return nil }
            let who = text[r].trimmingCharacters(in: .whitespacesAndNewlines)
            return who.hasSuffix("的钱") ? String(who.dropLast(2)) : who
        }
        // 「小李还我 50」「小李还了我 50」
        if let who = capture(#"([^\d\s，,。]+?)还了?给?我"#), !who.isEmpty { return .repaidToMe(from: who) }
        // 「向阿青借了 500」「跟阿青借 500」「阿青借我 500」
        if let who = capture(#"(?:向|跟|找|问)\s*([^\d\s，,。]+?)借"#), !who.isEmpty { return .borrow(from: who) }
        if let who = capture(#"([^\d\s，,。]+?)借给?了?我"#), !who.isEmpty { return .borrow(from: who) }
        // 「借给小李 50」
        if let who = capture(#"借给?了?\s*([^\d\s，,。]+?)\s*\d"#), !who.isEmpty, !text.contains("借我") { return .lend(to: who) }
        // 「转 200 到储蓄」「存 100 进旅行」
        if let to = capture(#"(?:转|存|挪)[^到进去]*(?:到|进|去)\s*([^\d\s，,。]{1,10})"#), !to.isEmpty { return .transfer(to: to) }
        // 「还信用卡 640」「还款 200」「还阿青 100」
        if text.contains("信用卡"), text.contains("还") { return .repay(to: "信用卡") }
        if text.contains("还款") || text.contains("还贷") { return .repay(to: text.contains("分期") ? "分期" : "") }
        if let to = capture(#"还了?给?\s*([^\d\s，,。我]+?)\s*\d"#), !to.isEmpty { return .repay(to: to) }
        if incomeWords.contains(where: text.contains) { return .income }
        return .spend
    }

    private static let known: [(String, String)] = [
        ("咖啡", "☕"), ("奶茶", "🧋"), ("面包", "🥐"), ("午饭", "🥗"), ("晚饭", "🍜"), ("夜宵", "🍜"), ("早饭", "🥐"), ("早餐", "🥐"), ("外卖", "🥡"),
        ("超市", "🛒"), ("买菜", "🥬"), ("打车", "🚕"), ("地铁", "🚇"), ("公交", "🚌"), ("加油", "⛽"),
        ("电影", "🎬"), ("房租", "🏠"), ("话费", "📱"), ("水电", "💡"), ("药", "💊"),
    ]
    static let englishItems = [("coffee", "☕"), ("lunch", "🥗"), ("dinner", "🍜"), ("breakfast", "🥐"), ("taxi", "🚕"), ("groceries", "🛒")]
    static let spanishItems = [("café", "☕"), ("comida", "🥗"), ("cena", "🍜"), ("desayuno", "🥐"), ("supermercado", "🛒")]
    static let shopWords = ["店里", "店的", "进货", "进的货"]
    private static let filler = ["帮我记一笔", "记一笔", "帮我记", "刚才", "刚刚", "今天", "昨天", "早上", "中午", "晚上",
                                 "花了", "买了", "付了", "用了", "一共", "了", "的", "，", ",", "。", "：", ":", "欧元"]

    private static let amountPattern = try! NSRegularExpression(
        pattern: #"(?<![\p{Latin}\d.,])(?<!\d:)(\d+(?:[.,]\d+)*)(?!\d|[.,:]\d)(?:\s*(?:(?:块|元)(?:\s*(\d)(?![\d.,])\s*(?:毛|角)?)?|欧元?|€))?"#
    )

    static func amounts(in text: String) -> [(amount: Money, range: Range<String.Index>)] {
        amountPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let whole = Range(match.range(at: 1), in: text), let range = Range(match.range, in: text) else { return nil }
            guard text[range.upperBound...].range(of: quantitySuffix,
                    options: [.regularExpression, .anchored, .caseInsensitive]) == nil else { return nil }
            var number = String(text[whole])
            if !number.contains(","), !number.contains("."), let tail = Range(match.range(at: 2), in: text) {
                number += "," + text[tail] + "0"
            }
            guard let amount = Money(parsing: number) else { return nil }
            return (amount, range)
        }
    }

    /// 数值可以换小数点格式和收支符号，日期里的数字不能充当金额。
    public static func statedAmounts(in text: String, now: Date = Date()) -> Set<Money> {
        let rest = QuickDate.extract(text, today: now)?.rest ?? text
        guard !deniesTransaction(rest) else { return [] }
        return Set(amounts(in: rest).map(\.amount))
    }

    public static func parse(_ text: String) -> QuickPhrase? {
        let candidates = amounts(in: text)
        guard candidates.count == 1, let candidate = candidates.first, candidate.amount > .zero else { return nil }
        let amount = candidate.amount

        let kindText = text.replacingOccurrences(of: #"^(?:店里|店的|个人|自己)\s*"#, with: "", options: .regularExpression)
        let kind = Self.kind(of: kindText)
        let shop = shopWords.contains(where: text.contains) || text.hasPrefix("店")
        var rest = text
        rest.removeSubrange(candidate.range)
        for f in filler + ["店里", "店的"] { rest = rest.replacingOccurrences(of: f, with: "") }
        rest = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .income:
            var what = rest
            for f in ["收了", "收到", "进账", "到账", "卖了", "赚了"] { what = what.replacingOccurrences(of: f, with: "") }
            what = what.trimmingCharacters(in: .whitespacesAndNewlines)
            return QuickPhrase(name: what.isEmpty ? (shop ? "营业额" : "收入") : what, emoji: "💰", amount: amount, kind: kind, shop: shop)
        case .repay(let to): return QuickPhrase(name: to.isEmpty ? "还款" : "还\(to)", emoji: "💳", amount: amount, kind: kind, shop: shop)
        case .transfer(let to): return QuickPhrase(name: "转到\(to)", emoji: "🔀", amount: amount, kind: kind, shop: shop)
        case .lend(let to): return QuickPhrase(name: "借给\(to)", emoji: "🧑", amount: amount, kind: kind, shop: shop)
        case .repaidToMe(let from): return QuickPhrase(name: "\(from)还我", emoji: "🧑", amount: amount, kind: kind, shop: shop)
        case .borrow(let from): return QuickPhrase(name: "向\(from)借", emoji: "🤝", amount: amount, kind: kind, shop: shop)
        case .spend: break
        }
        if text.contains("进货") || text.contains("进的货") {
            return QuickPhrase(name: "进货", emoji: "📦", amount: amount, shop: shop)
        }
        if let hit = known.first(where: { text.contains($0.0) }) {
            return QuickPhrase(name: hit.0, emoji: hit.1, amount: amount, shop: shop)
        }
        if ["吃饭", "餐费", "饭钱"].contains(where: text.contains) {
            return QuickPhrase(name: "餐饮", emoji: "🥗", amount: amount, shop: shop)
        }
        if let hit = (Self.englishItems + Self.spanishItems).first(where: { wordRange($0.0, in: text) != nil }) {
            return QuickPhrase(name: hit.0, emoji: hit.1, amount: amount, shop: shop)
        }
        return QuickPhrase(name: rest.isEmpty ? "一笔开销" : rest, emoji: "🧾", amount: amount, shop: shop)
    }
}


// MARK: - 照一句话记账（Mac 和手机都只调这一处）

extension TrialBook {
    /// 照认出来的那句话记：花了记支出、收了记收入、还钱是还款、转是自己账户之间挪、借给别人和别人还我是借款往来。
    /// 后四种都不算花销也不算收入。话里说了「店里」而且开着生意那一边，就记到店里；只管生活时照样记在生活。
    /// - account: 钱从哪个账户出（收入、别人还我时是进哪个账户）。
    /// - Returns: 记了什么的一句话（给提示条和夏夏的回话用）。
    @discardableResult
    public mutating func record(_ q: QuickPhrase, account: String, place: String = "", daysAgo: Int = 0, note: String = "",
                                category: String? = nil) throws -> String {
        L10n.string(try recordSummary(q, account: account, place: place, daysAgo: daysAgo, note: note, category: category), in: .zhHans)
    }

    mutating func recordSummary(_ q: QuickPhrase, account: String, place: String = "", daysAgo: Int = 0, note: String = "",
                                category: String? = nil) throws -> L10nText {
        let inShop = q.shop && showBiz
        let side: Side = inShop ? .biz : .life
        let label = category?.trimmingCharacters(in: .whitespacesAndNewlines)
        let expenseName = label.flatMap { $0.isEmpty ? nil : $0 } ?? q.name
        let entryPlace = place.isEmpty && expenseName != q.name ? q.name : place
        let emoji = expenseName == q.name ? q.emoji : LedgerBridge.icon(for: expenseName)
        if let payment = try recordChatDebtPayment(q, account: account, side: side) { return payment }
        func at(_ name: String) throws -> Int {
            guard let i = accounts.firstIndex(where: { $0.name == name }) else { throw TrialError("没找到「\(name)」这个账户") }
            return i
        }
        func find(_ word: String, in list: [Account]) -> Account? {
            guard !word.isEmpty else { return list.count == 1 ? list.first : nil }
            return list.first { $0.name == word } ?? list.first { $0.name.contains(word) || word.contains($0.name) }
        }
        switch q.kind {
        case .spend:
            if inShop {
                let pay = accounts(for: .pay, side: .biz).first { $0.name == account }?.name ?? shopHeld.first?.name ?? account
                // 认不出是哪类（「花瓶」）就记成「其他」，不然会报「选一个生意的分类」记不上（iPhone 真人检查 2026-11-28）
                let cat = Self.shopCategories.first { expenseName.contains($0.name) }?.name
                    ?? Self.shopCategories.first { q.name.contains($0.name) }?.name ?? "其他"
                _ = try recordShopExpense(name: q.name, amount: q.amount, category: cat, account: pay, daysAgo: daysAgo, note: note)
                return "记好了 · 店里 \(q.name) \(q.amount.formatted) · \(pay)"
            }
            try record(name: expenseName, emoji: emoji, amount: q.amount, account: account, place: entryPlace, daysAgo: daysAgo, note: note)
            return "记好了 · \(q.name) \(q.amount.formatted) · \(account)"
        case .income:
            if inShop {
                // 店里收的钱：加在那一天那个渠道已经收的上面
                guard let into = shopHeld.first(where: { $0.name == account })?.name ?? shopHeld.first?.name else { throw TrialError("还没有店里收钱的账户") }
                let day = todayDay - daysAgo
                // 局部变量别叫 channels：会盖住 channels(of:)，CI 上的 Swift 编不过
                var dayChannels = shopDays.first { $0.day == day }.map { self.channels(of: $0) } ?? []
                if let i = dayChannels.firstIndex(where: { $0.account == into }) { dayChannels[i].amount = dayChannels[i].amount + q.amount }
                else { dayChannels.append(ShopChannel(into, q.amount)) }
                try recordShopIncome(daysAgo: daysAgo, channels: day >= 1 ? dayChannels : [ShopChannel(into, q.amount)])
                return "记好了 · 店里收了 \(q.amount.formatted) · \(into)"
            }
            try record(name: expenseName, emoji: emoji, amount: q.amount, income: true, account: account, place: entryPlace, daysAgo: daysAgo, note: note)
            return "记好了 · 收了 \(q.amount.formatted)（\(q.name)）· \(account)"
        case .repay(let to):
            let realDebts = Set(chatDebts?.map(\.status.id) ?? [])
            let owed = accounts.filter { $0.side == side && $0.kind == .debt && $0.balance > .zero && !realDebts.contains($0.id) }
            guard let debt = (to == "信用卡" ? owed.first { $0.isCreditCard } : nil) ?? find(to, in: owed) else {
                throw TrialError(to.isEmpty ? "欠的不止一笔，说一下还哪一笔，比如「还信用卡 640」" : "没找到欠着的「\(to)」")
            }
            let from = inShop ? (shopHeld.first { $0.name == account }?.name ?? shopHeld.first?.name ?? account) : account
            try repay(debt: debt.name, amount: q.amount, from: from)
            return "还好了 · \(debt.name) \(q.amount.formatted) · 从\(from)，不算花销"
        case .transfer(let to):
            guard let target = find(to, in: transferTargets(side).filter { $0.name != account }) else { throw TrialError("没找到叫「\(to)」的账户") }
            let from = inShop ? (shopHeld.first { $0.name == account }?.name ?? shopHeld.first?.name ?? account) : account
            try transferAny(q.amount, from: from, to: target.name)
            return "转好了 · \(from) → \(target.name) \(q.amount.formatted)，不算花销"
        case .lend(let to):
            let f = try at(account)
            guard accounts[f].balance >= q.amount else { throw TrialError("\(account)里只有 \(accounts[f].balance.formatted)") }
            if let i = accounts.firstIndex(where: { $0.side == side && $0.kind == .lent && ($0.name == "借给\(to)" || $0.name == to) }) {
                accounts[i].balance = accounts[i].balance + q.amount
            } else {
                try addDebt(name: "借给\(to)", amount: q.amount, owedToMe: true, note: "", side: side)
            }
            // 钱是从账户里拿出去的；重新找一遍位置（上面可能加了一行）
            let from = try at(account)
            accounts[from].balance = accounts[from].balance - q.amount
            return "记好了 · 借给\(to) \(q.amount.formatted) · 从\(account)，不算花销"
        case .borrow(let from):
            // 向别人借：钱进账户，多欠一笔。已经欠着这个人的，加在同一行上
            let into = try at(account)
            if let i = accounts.firstIndex(where: { $0.kind == .debt && !$0.isCreditCard && $0.side == side && $0.name == from }) {
                accounts[i].balance = accounts[i].balance + q.amount
            } else {
                try addDebt(name: from, amount: q.amount, owedToMe: false, note: "", side: side)
            }
            accounts[into].balance = accounts[into].balance + q.amount
            return "记好了 · 向\(from)借了 \(q.amount.formatted) · 进\(account)，不算收入"
        case .repaidToMe(let from):
            guard chatDebts == nil, let i = accounts.firstIndex(where: {
                $0.side == side && $0.kind == .lent && $0.balance > .zero && ($0.name.contains(from) || from.contains($0.name))
            }) else {
                throw TrialError("没找到「\(from)」欠你的那一笔")
            }
            guard q.amount <= accounts[i].balance else { throw TrialError("\(accounts[i].name)只欠 \(accounts[i].balance.formatted)") }
            let into = try at(account)
            accounts[i].balance = accounts[i].balance - q.amount
            accounts[into].balance = accounts[into].balance + q.amount
            if accounts[i].balance == .zero { accounts[i].note = "还清了" }
            return "记好了 · \(from)还了 \(q.amount.formatted) · 进\(account)，不算收入"
        }
    }

    private mutating func recordChatDebtPayment(_ phrase: QuickPhrase, account: String, side: Side) throws -> L10nText? {
        guard let debts = chatDebts else { return nil }
        let counterparty: String
        let direction: Debt.Direction
        switch phrase.kind {
        case .repay(let to): (counterparty, direction) = (to, .iOweThem)
        case .repaidToMe(let from): (counterparty, direction) = (from, .theyOweMe)
        default: return nil
        }
        let name = MemorySearch.key(counterparty)
        let open = debts.filter { $0.side == side && $0.status.direction == direction && $0.status.outstanding > .zero }
        let exact = open.filter { MemorySearch.key($0.status.counterparty) == name }
        let matches = exact.isEmpty ? open.filter { MemorySearch.key($0.status.counterparty).contains(name) || name.isEmpty } : exact
        if matches.count > 1 { throw TrialError("找到多笔欠款，说清楚是哪一笔") }
        guard let debt = matches.first?.status else { return nil }
        let amount = phrase.amount
        guard amount <= debt.outstanding else { throw TrialError("这笔只欠 \(debt.outstanding.formatted)") }
        guard let i = accounts.firstIndex(where: { $0.name == account }) else { throw TrialError("没找到「\(account)」这个账户") }
        let receiving = direction == .theyOweMe
        if !receiving, accounts[i].balance < amount { throw TrialError("\(account)里只有 \(accounts[i].balance.formatted)") }
        accounts[i].balance = accounts[i].balance + (receiving ? amount : -amount)
        chatDebtPayment = .init(debtID: debt.id, side: side, account: account, amount: amount)
        return receiving
            ? "记好了 · \(debt.counterparty)还了 \(amount.formatted) · 进\(account)，不算收入"
            : "还好了 · \(debt.counterparty) \(amount.formatted) · 从\(account)，不算花销"
    }

}
