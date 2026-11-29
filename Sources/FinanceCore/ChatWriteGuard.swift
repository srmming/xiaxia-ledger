import Foundation

/// 私有临时文件里只有本次记账的用户原话和这轮专用作者，供 CLI 与 MCP 共同使用。
public struct ChatWriteGuard: Codable, Sendable {
    public struct Pending: Codable, Sendable {
        public let originalText: String
        public let item: String
        public let amount: Money
        public let accountID: String
        public let date: LocalDate

        public init(originalText: String, item: String, amount: Money, accountID: String, date: LocalDate) {
            self.originalText = originalText
            self.item = item
            self.amount = amount
            self.accountID = accountID
            self.date = date
        }

        public var groundedAmount: Money? {
            guard amount.cents != Int64.min,
                  QuickPhrase.statedAmounts(in: originalText) == [amount.magnitude] else { return nil }
            return amount
        }

        public func matches(_ tx: Transaction) -> Bool {
            groundedAmount == tx.amount && accountID == tx.accountID && date == tx.date
                && MemorySearch.key(item) == MemorySearch.key(tx.description)
        }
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

    public var allowsDuplicate: Bool { messages.contains(where: ChatEntryFlow.confirmedDuplicate) }

    public func allowsNewCategory(_ name: String) -> Bool {
        let create = #"(?:新建|新增|添加|创建|加个|加一个).{0,8}分类|\b(?:add|create|crear|crea|anade|anadir)(?: \w+){0,4} (?:category|categoria)\b"#
        return messages.contains { message in
            let words = QuickPhrase.affirmativeClauses(in: message)
            return MemorySearch.key(words).range(of: create, options: .regularExpression) != nil
                && QuickPhrase.mentions(name, in: words)
        }
    }
}
