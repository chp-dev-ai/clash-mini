import Foundation
import XCTest
@testable import ClashMin

final class RoutingRuleTests: XCTestCase {
    @MainActor
    func testRuleSwitchUsesCoreIndexAndPublishesRealMatchStatistics() async throws {
        let corePath = ProcessInfo.processInfo.environment["CLASH_MIN_TEST_MIHOMO"]
            ?? "dist/Clash Mini.app/Contents/Resources/mihomo"
        guard FileManager.default.isExecutableFile(atPath: corePath) else {
            throw XCTSkip("Build the app first or set CLASH_MIN_TEST_MIHOMO to the official stable binary.")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = try AppModel(folder: folder, executable: URL(fileURLWithPath: corePath))
        defer {
            try? model.shutdown()
            try? FileManager.default.removeItem(at: folder)
        }
        let profile = Profile(name: "Rules fixture", yaml: """
            rules:
              - DOMAIN,unused.invalid,REJECT
              - DOMAIN,fixture.invalid,REJECT
              - MATCH,REJECT
            """)
        try await model.commit(Settings(profiles: [profile], active: profile.id))
        model.rulePageVisible = false
        model.show(.rules)
        defer { model.show(nil) }
        let deadline = ContinuousClock.now + .seconds(5)
        while model.rules.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let rule = try XCTUnwrap(model.rules.first(where: { $0.matches("fixture.invalid") }))
        XCTAssertEqual(rule.id.index, 1)
        XCTAssertNil(rule.statistics?.lastHit)

        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        probe.arguments = ["-q", "--silent", "--max-time", "2", "--noproxy", "", "--proxy",
                           "http://127.0.0.1:\(model.kernelProxyPort)", "http://fixture.invalid/"]
        probe.standardOutput = FileHandle.nullDevice
        probe.standardError = FileHandle.nullDevice
        try probe.run()
        await Task.detached { probe.waitUntilExit() }.value
        await model.refresh(.rules, force: true)
        let stats = try XCTUnwrap(model.rules[1].statistics)
        XCTAssertGreaterThan(stats.hits, 0)
        XCTAssertNotNil(stats.lastHit)
        XCTAssertEqual(stats.total, stats.hits + stats.misses)

        try await model.setRuleEnabled(rule.id, enabled: false)
        XCTAssertEqual(model.rules[1].statistics?.enabled, false)
        XCTAssertEqual(model.rules[0].statistics?.enabled, true)
        try await model.setRuleEnabled(rule.id, enabled: true)
        XCTAssertEqual(model.rules[1].statistics?.enabled, true)
        XCTAssertEqual(try ConfigurationStore(directory: folder).load().current?.yaml, profile.yaml)
        try await model.core.stop()
    }
}
