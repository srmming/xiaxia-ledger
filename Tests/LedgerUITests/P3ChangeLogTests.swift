#if os(iOS)
import FinanceCore
import XCTest
@testable import LedgerUI

@MainActor
final class P3ChangeLogTests: XCTestCase {
    func testPhoneLogUndoesOnlyTheSelectedRecordInAnAccountEdit() throws {
        let model = try modelWithAccount()
        let state = P3State(model: model)
        let before = model.ledger.changes.count
        XCTAssertTrue(state.change("测试修改") {
            try $0.editAccount("测试现金", newName: "测试钱包", balance: Money(cents: 5_000), secret: false)
        })
        let records = Array(model.ledger.changes.dropFirst(before))
        let opened = try XCTUnwrap(records.first { $0.kind == .opening })
        let renamed = try XCTUnwrap(records.first { $0.kind == .account && $0.summary.contains("改账户") })
        state.undo(change: opened.id)
        XCTAssertEqual(model.ledger.accounts.first?.name, "测试钱包")
        XCTAssertFalse(try XCTUnwrap(model.ledger.changes.first { $0.id == renamed.id }).undone)
        XCTAssertEqual(model.ledger.transactions.first?.amount, Money(cents: 2_000))
        state.undo()
        XCTAssertEqual(model.ledger.accounts.first?.name, "测试现金")
    }

    func testPhoneLogUsesPersistedRecordsAfterRelaunchAndHidesConflictingUndo() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SQLiteLedgerStore(url: dir.appendingPathComponent("ledger.sqlite"))
        let writer = try modelWithAccount(store: store)
        var account = try XCTUnwrap(writer.ledger.accounts.first)
        account.name = "测试钱包"
        let first = try writer.edit { try $0.updateAccount(account, author: "测试") }
        account.name = "测试卡包"
        let second = try writer.edit { try $0.updateAccount(account, author: "测试") }

        let reader = LedgerModel(store: store)
        let state = P3State(model: reader)
        XCTAssertFalse(state.canUndo(first.id))
        XCTAssertTrue(state.canUndo(second.id))
        state.undo(change: second.id)
        XCTAssertEqual(try store.load().accounts.first?.name, "测试钱包")
        XCTAssertTrue(state.canUndo(first.id))
    }

    private func modelWithAccount(store: any LedgerStore = InMemoryLedgerStore(.fresh)) throws -> LedgerModel {
        let model = LedgerModel(store: store)
        try model.edit {
            try $0.createAccount(Account(id: "cash", name: "测试现金", kind: .cash),
                                 openingBalance: Money(cents: 2_000), author: "测试")
        }
        return model
    }
}
#endif
