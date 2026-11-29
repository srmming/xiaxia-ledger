import Foundation

/// 私有临时文件里只有本次记账的用户原话和这轮专用作者，供 CLI 与 MCP 共同使用。
public struct ChatWriteGuard: Codable, Sendable {
    public struct Pending: Codable, Sendable {
        public let originalText: String
        public let item: String
        public let amount: Money
        public let accountID: String
        public let date: LocalDate
        public let side: TrialBook.Side

        public init(originalText: String, item: String, amount: Money, accountID: String, date: LocalDate, side: TrialBook.Side) {
            self.originalText = originalText
            self.item = item
            self.amount = amount
            self.accountID = accountID
            self.date = date
            self.side = side
        }

        public var groundedAmount: Money? {
            guard amount.cents != Int64.min,
                  QuickPhrase.statedAmounts(in: originalText) == [amount.magnitude] else { return nil }
            return amount
        }

        public func matches(_ tx: Transaction, in ledger: Ledger) -> Bool {
            groundedAmount == tx.amount && accountID == tx.accountID && date == tx.date
                && side == ledger.chatSide(of: tx) && MemorySearch.key(item) == MemorySearch.key(tx.description)
        }
    }

    /// MCP 已解析并校验的整项写入。确认重复时复用同一项操作。
    public struct EntryWrite: Hashable, Codable, Sendable {
        public enum Kind: Hashable, Codable, Sendable {
            case entry(oneOff: Bool?)
            case recurring(Recurring.Frequency, until: LocalDate?)
        }

        public let transaction: Transaction
        public let kind: Kind
        public let routeReason: String?

        public init(transaction: Transaction, kind: Kind, routeReason: String?) {
            self.transaction = transaction
            self.kind = kind
            self.routeReason = routeReason
        }

        public func apply(to ledger: inout Ledger, author: String) throws -> ChangeRecord {
            let change: ChangeRecord
            switch kind {
            case .entry(let oneOff):
                change = try ledger.addTransaction(transaction, author: author)
                if transaction.amount < .zero, let oneOff {
                    _ = try? ledger.markOneOff([transaction.id], oneOff: oneOff, author: author)
                }
            case .recurring(let frequency, let until):
                change = try ledger.addRecurring(transaction, frequency: frequency, until: until, author: author)
            }
            return ledger.describeRoute(change, reason: routeReason)
        }
    }

    /// 保存检查拒绝的实际流水。通过每轮私有目录交还 app，不从模型的自然语言猜测。
    public struct BlockedDuplicate: Codable, Sendable, LocalizedError {
        public let write: EntryWrite
        public let existingID: UUID

        public init(write: EntryWrite, existingID: UUID) {
            self.write = write
            self.existingID = existingID
        }

        public var errorDescription: String? { "同一天已有同金额、同用途的流水，可能重复。请先问用户是否仍要记上。" }

        public static func file(for guardFile: URL) -> URL { guardFile.appendingPathExtension("duplicate") }
    }

    public let messages: [String]
    public let author: String
    public let pending: Pending?

    public init(messages: [String], author: String, pending: Pending? = nil) {
        self.messages = messages
        self.author = author
        self.pending = pending
    }

    public var allowedAmounts: Set<Money> {
        messages.reduce(into: []) { result, message in
            result.formUnion(QuickPhrase.statedAmounts(in: message))
        }
    }

    public func allowsNewCategory(_ name: String) -> Bool {
        let create = #"(?:新建|新增|添加|创建|加个|加一个).{0,8}分类|\b(?:add|create|crear|crea|anade|anadir)(?: \w+){0,4} (?:category|categoria)\b"#
        return messages.contains { message in
            let words = QuickPhrase.affirmativeClauses(in: message)
            return MemorySearch.key(words).range(of: create, options: .regularExpression) != nil
                && QuickPhrase.mentions(name, in: words)
        }
    }
}
