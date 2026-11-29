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

        if matches(#"家底|净资产|\b(?:net worth|patrimonio neto)\b"#) {
            let amount = side == .biz ? shopWorth.net : totals.net
            return line("现在的净资产是 \(amount.formatted)。")
        }

        if matches(#"余额|一共有多少|\b(?:balances?|saldos?|how much money do i have|cuanto dinero tengo)\b"#) {
            let candidates = accounts.filter { $0.kind == .own || $0.kind == .shop || $0.kind == .secret || $0.isCreditCard }
            let targets = Self.chatBalanceTargets(question, accountNames: candidates.map(\.name),
                                                  bookNames: [lifeName, shopName])
            guard !targets.isEmpty else {
                let amount = side == .biz ? shopWorth.cash : inHand
                return line("账户余额合计 \(amount.formatted)。")
            }
            let cashLabels = ["现金", "cash", "efectivo"]
            let matchingCash = candidates.filter { account in
                account.side == side && account.kind != .secret
                    && cashLabels.contains { QuickPhrase.mentions($0, in: account.name) }
            }
            let choices = candidates.filter { $0.side == side && $0.kind != .secret }.map(\.name).joined(separator: " · ")
            var lines: [String] = []
            var seen: Set<UUID> = []
            for target in targets {
                let key = MemorySearch.key(target)
                let exact = candidates.filter { MemorySearch.key($0.name) == key }
                let aliases = exact.isEmpty ? candidates.filter {
                    $0.side == side && $0.kind != .secret && !$0.short.isEmpty && MemorySearch.key($0.short) == key
                } : exact
                let matches = aliases.isEmpty && cashLabels.contains(key) ? matchingCash : aliases
                if matches.count == 1, let account = matches.first {
                    guard seen.insert(account.id).inserted else { continue }
                    let amount = account.isCreditCard ? -account.balance : account.balance
                    lines.append(line("\(account.name)的余额是 \(amount.formatted)。"))
                } else {
                    let message = matches.isEmpty ? line("没找到账户「\(target)」。") : line("有多个账户叫「\(target)」。")
                    lines.append(message + (choices.isEmpty ? "" : "\n" + line("可用账户 · \(choices)")))
                }
            }
            return lines.joined(separator: "\n")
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

    private static func chatBalanceTargets(_ question: String, accountNames: [String], bookNames: [String]) -> [String] {
        let queryWords = #"^\s*(?:[¿¡]\s*)?(?:what (?:is|are)|what['’]s|show me|tell me|check|cu[aá]l(?:es)? (?:es|son)|how much money do i have|cu[aá]nto dinero tengo)\b|\b(?:balances?|saldos?)\b|请问|查一下|查查|告诉我|是多少|还有多少|有多少钱|一共有多少|余额|多少|账上"#
        let glue = #"^(?:(?:the|my|our|of|for|in|on|el|los|mi|mis|de|del|en|la|las|cuenta|cuentas)\b\s*|[¿¡?？：:\s「“'\"])+|(?:\s+(?:cuenta|account))?[?？。！\s」”'\"]*$|的$"#
        let raw = question.replacingOccurrences(of: queryWords, with: " ", options: [.regularExpression, .caseInsensitive])
        func clean(_ text: String) -> String {
            text.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: glue, with: "", options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let totals = Set(["", "total", "combined", "all", "all accounts", "accounts", "账户", "账户合计", "合计", "总", "总计",
                          "我的", "我", "生活", "个人", "店里", "生意", "business", "personal", "negocio"] + bookNames.map(MemorySearch.key))
        let names = Set(accountNames.map(MemorySearch.key))
        let accountRanges = accountNames.compactMap { raw.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) }
        let separators = #"[,，、]|\b(?:and|y|e)\b|以及|和|与|及"#
        let breaks = (try? NSRegularExpression(pattern: separators, options: .caseInsensitive))?.matches(
            in: raw, range: NSRange(raw.startIndex..., in: raw)
        ).compactMap { Range($0.range, in: raw) } ?? []
        var pieces: [Substring] = []
        var start = raw.startIndex
        for separator in breaks where !accountRanges.contains(where: { $0.overlaps(separator) }) {
            pieces.append(raw[start..<separator.lowerBound])
            start = separator.upperBound
        }
        pieces.append(raw[start...])
        return pieces.compactMap { piece in
            let target = clean(String(piece))
            let key = MemorySearch.key(target)
            return names.contains(key) || !totals.contains(key) ? target : nil
        }
    }
}
