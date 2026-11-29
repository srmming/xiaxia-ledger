import Foundation

/// 私有临时文件里只有本次记账的用户原话和这轮专用作者，供 CLI 与 MCP 共同使用。
public struct ChatWriteGuard: Codable, Sendable {
    public let messages: [String]
    public let author: String

    public init(messages: [String], author: String) {
        self.messages = messages
        self.author = author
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
