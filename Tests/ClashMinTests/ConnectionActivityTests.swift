import Foundation
import XCTest
@testable import ClashMin

final class ConnectionActivityTests: XCTestCase {
    func testSamplesMeasureRatesAndCloseMissingConnections() {
        var activity = ConnectionActivity()
        activity.sample(["connections": [connection("a", download: 500)]], at: 20)
        XCTAssertEqual(activity.active.first?.downloadRate, 0)
        activity.sample(["connections": [connection("a", download: 3_500)],
                         "downloadTotal": Int64(5_000)], at: 22)
        XCTAssertEqual(activity.active.first?.downloadRate, 1_500)
        XCTAssertEqual(activity.downloaded, 5_000)

        activity.sample(["connections": []], at: 24)
        XCTAssertTrue(activity.active.isEmpty)
        XCTAssertEqual(activity.closed.map(\.id), ["a"])
        XCTAssertEqual(activity.closed.first?.downloaded, 3_500)
        XCTAssertEqual(activity.closed.first?.downloadRate, 0)
        activity.sample(["connections": [connection("a", download: 0)]], at: 26)
        XCTAssertTrue(activity.closed.isEmpty)
    }

    func testHistoryIsBoundedAndDeduplicatesActiveIDs() {
        var activity = ConnectionActivity()
        let entries = (0..<220).map { connection(String($0), download: 0) }
        activity.sample(["connections": entries + [entries[0]]], at: 1)
        XCTAssertEqual(activity.active.count, 220)
        activity.endSession()
        XCTAssertEqual(activity.closed.count, 200)
        let firstID = activity.closed[0].id
        activity.clearHistory(ids: [firstID])
        XCTAssertEqual(activity.closed.count, 199)
        XCTAssertFalse(activity.closed.contains { $0.id == firstID })
        activity.clearHistory(ids: nil)
        XCTAssertTrue(activity.closed.isEmpty)
    }

    private func connection(_ id: String, download: Int64) -> [String: Any] {
        ["id": id, "download": download, "metadata": ["host": "example.test"]]
    }
}
