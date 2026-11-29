#if os(macOS)
import FinanceCore
import Foundation
import XCTest

final class MCPPinnedLedgerTests: XCTestCase {
    func testChatGuardChecksUserAmountsAndPinsTheLegacyMigration() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pinned = SQLiteLedgerStore(url: folder.appendingPathComponent("active.sqlite"))
        let legacy = JSONFileLedgerStore(url: folder.appendingPathComponent("old/legacy.json"))
        let other = JSONFileLedgerStore(url: folder.appendingPathComponent("other.json"))
        var ledger = Ledger.fresh
        ledger.accounts = [.init(id: "demo", name: "Demo Cash", kind: .cash)]
        ledger.books.append(.init(id: "shop", name: "Fixture shop", kind: .business))
        ledger.profile.categories = [CustomCategory(name: "餐饮", income: false)]
        let original = Transaction(date: LocalDate(year: 2026, month: 11, day: 28), amount: Money(cents: -9900),
                                   description: "Existing fixture", accountID: "demo", bookID: "personal")
        ledger.transactions = [original]
        try legacy.save(ledger)
        try other.save(.fresh)
        let guardFile = folder.appendingPathComponent("turn.json")
        let author = "Codex · fixture-turn"
        let pending: [String: Any] = ["originalText": "Dry cleaning 18", "item": "Dry cleaning", "amount": ["cents": -1800],
                                      "accountID": "demo", "date": "2026-11-28", "side": "life"]
        try JSONSerialization.data(withJSONObject: ["messages": ["Cash", "28/11 lunch 12,50", "新建分类「陶艺」", "record anyway"],
                                                     "pending": pending, "author": author]).write(to: guardFile)

        let process = Process()
        process.executableURL = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("fin")
        let pin = try XCTUnwrap(ChatLedgerPin(store: MigratingStore(primary: pinned, legacy: legacy)))
        process.arguments = ["mcp", "--ledger", pin.path, "--legacy-ledger", try XCTUnwrap(pin.legacyPath), "--chat-guard", guardFile.path]
        process.environment = ["XIAXIA_LEDGER_PATH": other.url.path, "XIAXIA_SELFTEST": "1"]
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        var calls: [(tool: String, arguments: [String: Any], rejected: Bool)] = [("context", [:], false)]
        calls += ["-28", "-12", "-1", "-12.5"].map {
            ("add_transaction", ["amount": $0, "description": "午饭", "category": "午饭", "account": "demo", "book": "personal"], $0 != "-12.5")
        }
        calls += [
            ("add_transaction", ["amount": "-12.5", "description": "午饭外卖", "account": "demo", "book": "personal"], true),
            ("add_debt", ["amount": "11", "counterparty": "fixture", "direction": "i_owe"], true),
            ("add_goal", ["target": "99", "name": "fixture"], true),
            ("duplicate_transaction", ["id": original.id.uuidString], true),
            ("add_category", ["name": "午饭"], true),
            ("categorize", ["ids": [original.id.uuidString], "category": "餐饮"], false),
            ("add_category", ["name": "陶艺"], false),
            ("import_rows", ["account": "demo", "rows": [["amount": "88", "date": "2026-11-28", "description": "fixture"]]], true),
            ("add_transaction", ["amount": "-18", "description": "Unrelated", "date": "2026-11-28", "account": "demo", "book": "personal"], true),
            ("add_transaction", ["amount": "-18", "description": "Dry cleaning", "date": "2026-11-28", "account": "demo", "book": "shop"], true),
            ("add_transaction", ["amount": "-18", "description": "Dry cleaning", "date": "2026-11-28", "account": "demo", "book": "personal"], false),
        ]
        try process.run()
        for (id, call) in calls.enumerated() {
            let request: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": "tools/call",
                                          "params": ["name": call.tool, "arguments": call.arguments]]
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
            return try XCTUnwrap(response["result"] as? [String: Any])
        }
        for (reply, call) in zip(replies, calls) {
            XCTAssertEqual(reply["isError"] as? Bool, call.rejected, "\(call.tool) \(call.arguments)")
        }
        XCTAssertTrue(lines.first?.contains("Demo Cash") == true)
        let saved = try pinned.load()
        XCTAssertEqual(saved.transactions.map(\.amount), [original.amount, Money(cents: -1250), Money(cents: -1800)])
        XCTAssertEqual(saved.transactions.map(\.category), ["餐饮", "餐饮", nil])
        XCTAssertEqual(saved.profile.categories.map(\.name), ["餐饮", "陶艺"])
        XCTAssertEqual(saved.changes.map(\.author), [author, author, author, author])
        XCTAssertEqual(try legacy.load().transactions, [original])
        XCTAssertTrue(try other.load().transactions.isEmpty)
    }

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
