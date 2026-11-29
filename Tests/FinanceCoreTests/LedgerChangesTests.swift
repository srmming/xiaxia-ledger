import FinanceCore
import Foundation
import XCTest

final class LedgerChangesTests: XCTestCase {
    func testChangesSinceSnapshotTracksNewIDsEvenWhenTimestampsMatch() {
        let time = Date(timeIntervalSince1970: 100)
        var ledger = Ledger.fresh
        ledger.changes = [ChangeRecord(kind: .add, summary: "旧流水", transactionIDs: [], author: "示例", createdAt: time)]
        let before = ledger.changes
        ledger.changes[0].undone = true
        let added = ChangeRecord(kind: .add, summary: "新流水", transactionIDs: [], author: "示例", createdAt: time)
        ledger.changes.append(added)

        XCTAssertEqual(ledger.changes(since: before), [added])
        XCTAssertTrue(ledger.changes(since: ledger.changes).isEmpty)
    }
}
