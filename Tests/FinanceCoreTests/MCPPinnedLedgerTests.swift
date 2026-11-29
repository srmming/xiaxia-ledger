#if os(macOS)
import FinanceCore
import Foundation
import XCTest

final class MCPPinnedLedgerTests: XCTestCase {
    func testLedgerOptionOverridesEnvironmentForContextAndWrites() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pinned = SQLiteLedgerStore(url: folder.appendingPathComponent(#"演示 "2"\book.sqlite"#))
        let inherited = JSONFileLedgerStore(url: folder.appendingPathComponent("other.json"))
        var ledger = Ledger.fresh
        ledger.accounts = [Account(id: "fixture", name: "示例账户", kind: .cash)]
        try pinned.save(ledger)
        try inherited.save(.fresh)

        let fin = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("fin")
        let process = Process()
        process.executableURL = fin
        process.arguments = ["mcp", "--ledger", pinned.url.path]
        process.environment = ["XIAXIA_LEDGER_PATH": inherited.url.path, "XIAXIA_SELFTEST": "1"]
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        let calls: [(String, [String: String])] = [
            ("where", [:]),
            ("context", [:]),
            ("add_transaction", ["amount": "-1,25", "description": "示例午饭", "account": "fixture", "book": "personal"]),
            ("remember", ["title": "示例记忆", "text": "这是测试", "kind": "rule"]),
        ]
        try process.run()
        for (id, call) in calls.enumerated() {
            let request: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": "tools/call",
                                          "params": ["name": call.0, "arguments": call.1]]
            try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: request) + Data([10]))
        }
        try input.fileHandleForWriting.close()
        let lines = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n")
        let stderr = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, stderr)
        XCTAssertEqual(lines.count, calls.count)
        let replies = try lines.map { line in
            let response = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            let result = try XCTUnwrap(response["result"] as? [String: Any])
            let content = try XCTUnwrap(result["content"] as? [[String: String]])
            let text = try XCTUnwrap(content.first?["text"])
            XCTAssertEqual(result["isError"] as? Bool, false, text)
            return text
        }
        XCTAssertEqual(replies.first, pinned.url.path)
        if replies.count == calls.count {
            let context = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(replies[1].utf8)) as? [String: Any])
            XCTAssertEqual(context["ledgerPath"] as? String, pinned.url.path)
            XCTAssertEqual((context["accounts"] as? [[String: Any]])?.first?["id"] as? String, "fixture")
        }
        let saved = try pinned.load()
        XCTAssertEqual(saved.transactions.map(\.description), ["示例午饭"])
        XCTAssertEqual(saved.memories.map(\.title), ["示例记忆"])
        let untouched = try inherited.load()
        XCTAssertTrue(untouched.transactions.isEmpty && untouched.memories.isEmpty && untouched.changes.isEmpty)
    }
}
#endif
