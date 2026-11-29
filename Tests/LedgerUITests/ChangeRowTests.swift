import FinanceCore
import XCTest
@testable import LedgerUI

@MainActor
final class ChangeRowTests: XCTestCase {
    func testClassicChangeRowHidesUndoForAnEarlierEditOfTheSameField() throws {
        var ledger = Ledger.fresh
        try ledger.createAccount(Account(id: "cash", name: "测试现金", kind: .cash), author: "测试")
        var account = try XCTUnwrap(ledger.accounts.first)
        account.name = "测试钱包"
        let first = try ledger.updateAccount(account, author: "测试")
        account.name = "测试卡包"
        let second = try ledger.updateAccount(account, author: "测试")

        XCTAssertFalse(ChangeRow(change: first).canUndo(in: ledger))
        XCTAssertTrue(ChangeRow(change: second).canUndo(in: ledger))
        try ledger.undo(changeID: second.id, author: "测试")
        XCTAssertTrue(ChangeRow(change: first).canUndo(in: ledger))
        XCTAssertFalse(ChangeRow(change: second).canUndo(in: ledger))
    }
}
