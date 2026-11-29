import Foundation

extension TrialBook {
    /// 内置聊天直接用花销页和家底页的数字回答常见的查账问题。
    public func chatNumbersAnswer(_ question: String, side currentSide: Side) -> String? {
        let text = MemorySearch.key(question)
        let language = ChatEntryFlow.replyLanguage(for: question)
        let side = ChatEntryFlow.namedSide(in: question, book: self) ?? currentSide
        guard side == .biz ? showBiz : showLife else { return nil }

        func matches(_ pattern: String) -> Bool {
            text.range(of: pattern, options: .regularExpression) != nil
        }
        func line(_ message: L10nText) -> String { L10n.string(message, in: language) }

        if matches(#"余额|家底|净资产|一共有多少|\b(?:balance|saldo|net worth|patrimonio neto)\b|\b(?:how much money do i have|cuanto dinero tengo)\b"#) {
            let candidates = accounts.filter { $0.kind == .own || $0.kind == .shop || $0.kind == .secret || $0.isCreditCard }
            let cashLabels = ["现金", "cash", "efectivo"]
            let matchingCash = candidates.filter { account in
                account.side == side && cashLabels.contains { QuickPhrase.mentions($0, in: account.name) }
            }
            let named = ChatCategories.named(in: question, choices: candidates.map(\.name))
                ?? (matchingCash.count == 1 && cashLabels.contains(where: { QuickPhrase.mentions($0, in: question) }) ? matchingCash.first?.name : nil)
            if let named, let account = candidates.first(where: { $0.name == named }) {
                let name = account.name
                let amount = account.isCreditCard ? -account.balance : account.balance
                return line("\(name)的余额是 \(amount.formatted)。")
            }
            if matches(#"家底|净资产|\b(?:net worth|patrimonio neto)\b"#) {
                let amount = side == .biz ? shopWorth.net : totals.net
                return line("现在的净资产是 \(amount.formatted)。")
            }
            let amount = side == .biz ? shopWorth.cash : inHand
            return line("账户余额合计 \(amount.formatted)。")
        }

        let thisMonth = matches(#"这个月|本月|\b(?:this month|monthly spending|monthly expenses|este mes|mes actual|gasto mensual)\b"#)
        let otherPeriod = matches(#"上个月|上月|下个月|去年|今年|上周|本周|今天|昨天|\b(?:last month|next month|this week|last week|last year|today|yesterday|mes pasado|proximo mes|esta semana|semana pasada|hoy|ayer)\b"#)
        let asksSpending = matches(#"花了多少|花掉多少|一共花|(?:花销|支出)(?:是多少|多少|合计|总额)?|\b(?:spend|spent|spending|expenses|gast\w+)\b"#)
        let asksAmount = matches(#"多少|合计|总额|\b(?:how much|what did|cuanto|cuantos|cual)\b"#)
            || question.contains("?") || question.contains("？")
        guard !otherPeriod, asksSpending, thisMonth || asksAmount else { return nil }

        let shopRows = side == .biz ? shopFlow : []
        let choices = categories.map(\.name) + (side == .biz ? Self.shopCategories.map(\.name) + shopRows.map(\.title) : spendByCategory.map(\.name))
        let custom = chatCustomCategories.filter { !$0.income }.map(\.name)
        if let category = ChatCategories.named(in: question, choices: choices)
            ?? ChatCategories.matching(question, choices: choices, custom: custom) {
            let amount = side == .biz
                ? shopRows.filter { $0.title == category && $0.amount < .zero }.map(\.amount).reduce(.zero, +).magnitude
                : spendByCategory.filter { $0.name == category }.map(\.amount).reduce(.zero, +)
            return line("这个月\(ChatCategories.displayName(category, in: language))花了 \(amount.formatted)。")
        }
        let explicitlyAsksCategory = matches(#"\b(?:spend|spent|spending) on\b|\bgast\w+ en (?!este mes)"#)
        guard !explicitlyAsksCategory else { return nil }
        let amount = side == .biz ? shopMonth().out : month.spentTotal
        return line("这个月一共花了 \(amount.formatted)。")
    }
}
