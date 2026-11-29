import Foundation

extension Ledger {
    /// 旧账本可能已有悬空引用。只拒绝这次撤销新造成的问题，仍允许正常撤销或修复旧数据。
    func validateUndoReferences(comparedTo original: Ledger) throws {
        let issues = undoReferenceIssues()
        guard !issues.isEmpty else { return }
        let existing = Set(original.undoReferenceIssues())
        if let issue = issues.first(where: { !existing.contains($0) }) {
            throw BusinessError(message: "不能撤销：\(issue.problem.rawValue)")
        }
    }

    private struct UndoIssue: Hashable {
        enum Problem: String {
            case account = "撤销后有记录会关联到不存在的账户。请先处理相关记录或恢复该账户。"
            case book = "撤销后有记录会归到不存在的账本。请先处理相关记录或恢复该账本。"
            case transaction = "撤销后有记录会关联到不存在的流水。请先处理相关记录。"
            case opening = "撤销后同一个账户会有多笔期初余额。请先处理其中一笔。"
        }

        let row: String
        let reference: String
        let problem: Problem
    }

    private func undoReferenceIssues() -> [UndoIssue] {
        let accountIDs = Set(accounts.map(\.id))
        let bookIDs = Set(books.map(\.id))
        let transactionIDs = Set(transactions.map(\.id))
        var issues: [UndoIssue] = []
        var openingAccounts: Set<String> = []

        func account(_ id: String?, from row: @autoclosure () -> String) {
            if let id, !accountIDs.contains(id) { issues.append(.init(row: row(), reference: id, problem: .account)) }
        }
        func book(_ id: String?, from row: @autoclosure () -> String) {
            if let id, !bookIDs.contains(id) { issues.append(.init(row: row(), reference: id, problem: .book)) }
        }
        func transaction(_ id: UUID?, from row: String) {
            if let id, !transactionIDs.contains(id) { issues.append(.init(row: row, reference: id.uuidString, problem: .transaction)) }
        }

        for entry in transactions {
            account(entry.accountID, from: "流水/\(entry.id)")
            book(entry.bookID, from: "流水/\(entry.id)")
            if entry.flow == .opening, !openingAccounts.insert(entry.accountID).inserted {
                issues.append(.init(row: "流水/\(entry.id)", reference: entry.accountID, problem: .opening))
            }
        }
        for rule in recurring {
            let row = "重复记账/\(rule.id)"
            account(rule.template.accountID, from: row)
            book(rule.template.bookID, from: row)
        }
        for item in subscriptions {
            let row = "订阅/\(item.id)"
            account(item.accountID, from: row)
            book(item.bookID, from: row)
        }
        for debt in debts {
            let row = "借款/\(debt.id)"
            book(debt.bookID, from: row)
            for id in debt.repaymentIDs { transaction(id, from: row) }
        }
        for installment in installments {
            let row = "分期/\(installment.id)"
            book(installment.bookID, from: row)
            account(installment.accountID, from: row)
            transaction(installment.purchaseID, from: row)
            for id in installment.paidIDs { transaction(id, from: row) }
        }
        for goal in goals {
            let row = "目标/\(goal.id)"
            book(goal.bookID, from: row)
            account(goal.savingsAccountID, from: row)
            for id in goal.contributionIDs { transaction(id, from: row) }
        }
        for insight in insights { book(insight.bookID, from: "建议/\(insight.id)") }
        for item in paperwork {
            let row = "小票与报销/\(item.id)"
            transaction(item.id, from: row)
            transaction(item.paidTransactionID, from: row)
        }
        for capture in captures {
            for id in capture.transactionIDs ?? [] { transaction(id, from: "随手记/\(capture.id)") }
        }
        book(business?.businessBookID, from: "生意账本")
        for id in business?.accountSides?.keys.sorted() ?? [] { account(id, from: "账户归属") }
        for method in business?.paymentMethods ?? [] where !method.accountID.isEmpty {
            account(method.accountID, from: "收款方式/\(method.id)")
        }
        for (index, item) in (business?.capital?.items ?? []).enumerated() {
            for id in item.txIDs ?? [] { transaction(id, from: "本钱/\(index)") }
        }
        return issues
    }
}
