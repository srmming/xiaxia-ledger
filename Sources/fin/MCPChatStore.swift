import FinanceCore
import Foundation

/// 所有聊天工具共用写入检查。检查参数里的金额，也检查复制、退款、导入等从账本算出的新流水金额。
// 每次 tools/call 新建，stdio 在同一个线程按顺序调用 load 和 save。
final class MCPChatStore: LedgerStore, @unchecked Sendable {
    let base: any LedgerStore
    private let allowed: Set<Money>
    private let pending: ChatWriteGuard.Pending?
    private let tool: String
    private var before: Ledger?

    init(base: any LedgerStore, turn: ChatWriteGuard, tool: String, arguments: [String: Any]) throws {
        self.base = base
        self.tool = tool
        allowed = turn.allowedAmounts
        pending = tool == "add_transaction" ? turn.pending : nil
        if tool == "add_category",
           !((arguments["name"] as? String).map(turn.allowsNewCategory) ?? false) {
            throw ToolError(message: "聊天记账请用已有分类。用户明确要求新建时才添加。")
        }
        // 两个只读工具可以用假设的金额来计算。
        if tool != "reconcile", tool != "plan_goal" { try check(arguments) }
    }

    private func require(_ amount: Money?, allowPending: Bool = false) throws {
        guard let amount, amount.cents != Int64.min,
              allowed.contains(amount.magnitude) || (allowPending && pending?.groundedAmount == amount) else {
            throw ToolError(message: "这笔金额没出现在本轮用户原话里，请先请用户确认具体金额。")
        }
    }

    private func check(_ arguments: [String: Any]) throws {
        let keys: Set<String> = ["amount", "opening_balance", "total", "recovered_before", "target", "per_month", "fee", "bank_amount", "original"]
        for (key, value) in arguments where keys.contains(key) {
            let text = (value as? String) ?? (value as? NSNumber)?.stringValue ?? ""
            let literal = key == "original" ? text.split(separator: " ").dropLast().joined(separator: " ") : text
            try require(Money(parsing: literal), allowPending: key == "amount")
        }
        for row in arguments["rows"] as? [[String: Any]] ?? [] { try check(row) }
        for part in arguments["parts"] as? [[String: Any]] ?? [] { try check(part) }
    }

    func load() throws -> Ledger {
        let ledger = try base.load()
        before = ledger
        return ledger
    }

    func save(_ ledger: Ledger) throws { try save(ledger, entryWrite: nil) }

    func save(_ ledger: Ledger, entryWrite: ChatWriteGuard.EntryWrite?) throws {
        // 撤销恢复已经存在过的值。其它工具新写的流水金额必须能从这轮原话核对。
        if tool != "undo" {
            guard let before else { throw ToolError(message: "尚未读取要修改的账本。") }
            let original = Dictionary(before.transactions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var candidates = before.transactions
            for tx in ledger.transactions {
                let isNew = original[tx.id] == nil
                let matchesPending = isNew && pending?.matches(tx, in: ledger) == true
                if isNew, tx.amount.cents != .min, pending?.groundedAmount?.magnitude == tx.amount.magnitude, !matchesPending {
                    throw ToolError(message: "这笔流水和用户确认的项目、金额、账户、日期或账本不一致。")
                }
                if original[tx.id]?.amount != tx.amount { try require(tx.amount, allowPending: matchesPending) }
                if tx.flow == nil, !tx.isTransfer, let category = tx.category, original[tx.id]?.category != category,
                   !before.isChatCategory(category, income: tx.amount.isIncome, bookID: tx.bookID) {
                    throw ToolError(message: "请选择账本里已有的分类。")
                }
                if let amount = tx.original?.amount, original[tx.id]?.original?.amount != amount { try require(amount) }
                if isNew {
                    if let existing = ledger.duplicateChatTransaction(for: tx, in: candidates) {
                        if let entryWrite, entryWrite.transaction.id == tx.id {
                            throw ChatWriteGuard.BlockedDuplicate(write: entryWrite, existingID: existing.id)
                        }
                        throw ToolError(message: "同一天已有同金额、同用途的流水，可能重复。请先问用户是否仍要记上。")
                    }
                    candidates.append(tx)
                }
            }
        }
        try base.save(ledger)
    }
}

extension MCPTools {
    static func fileStore(_ store: any LedgerStore) -> any LedgerStore {
        (store as? MCPChatStore)?.base ?? store
    }
}
