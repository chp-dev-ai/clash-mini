import Foundation
import XCTest
@testable import ClashMin

final class TrafficUsageTests: XCTestCase {
    @MainActor
    func testBreakdownsPersistAndPauseSkipsExistingTraffic() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let usage = TrafficUsage(directory: directory)
        let now = Date()
        let sample = try XCTUnwrap(ConnectionEntry([
            "id": "fixture", "upload": Int64(30), "download": Int64(70), "chains": ["node"],
            "metadata": ["sourceIP": "192.0.2.8", "host": "fixture.test", "process": "Fixture"]
        ]))
        try usage.observeConnections([sample], at: now)
        try usage.observeConnections([sample], at: now)
        try usage.setRecording(false)
        try usage.observeConnections([sample], at: now)
        try usage.setRecording(true)
        try usage.observeConnections([sample], at: now)
        try usage.flush()
        let stored = TrafficUsage(directory: directory)
        let names: [(UsageDimension, String)] = [(.device, "192.0.2.8"), (.domain, "fixture.test"),
                                                   (.proxy, "node"), (.process, "Fixture")]
        for (dimension, name) in names {
            let summary = stored.summary(.hour, at: now, dimension: dimension, selected: name)
            XCTAssertEqual(summary.sessions, 1)
            XCTAssertEqual(summary.breakdown.first?.name, name)
            XCTAssertEqual(summary.breakdown.first?.volume.total, 100)
            XCTAssertEqual(summary.selectedBuckets?.map(\.total).reduce(0, +), 100)
        }
    }

    @MainActor
    func testHistorySurvivesRestartWithoutCountingPausedTraffic() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let usage = TrafficUsage(directory: directory)
        let now = Date()

        try usage.observe(TrafficVolume(upload: 20, download: 40), at: now)
        try usage.observe(TrafficVolume(upload: 32, download: 48), at: now)
        try usage.setRecording(false)
        try usage.observe(TrafficVolume(upload: 300, download: 600), at: now)
        try usage.setRecording(true)
        try usage.observe(TrafficVolume(upload: 310, download: 650), at: now)

        usage.beginCoreSession()
        try usage.observe(TrafficVolume(upload: 5, download: 7), at: now)
        try usage.flush()
        let reopened = TrafficUsage(directory: directory)
        XCTAssertEqual(reopened.summary(.day, at: now).total, TrafficVolume(upload: 47, download: 105))

        try usage.clear()
        try usage.observe(TrafficVolume(upload: 6, download: 10), at: now)
        XCTAssertEqual(usage.summary(.day, at: now).total, TrafficVolume(upload: 1, download: 3))
        try usage.observe(TrafficVolume(upload: 6, download: 10), at: now.addingTimeInterval(31 * 86_400))
        XCTAssertEqual(usage.summary(.month, at: now.addingTimeInterval(31 * 86_400)).total, TrafficVolume())
    }
}
