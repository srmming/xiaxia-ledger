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
}
