import CryptoKit
import Darwin
import Foundation
import XCTest
@testable import ClashMin

final class ConfigurationTests: XCTestCase {
    func testOverrideAccessScopeFiltersRuntimeWithoutChangingMergeOrder() throws {
        let legacy = Override(name: "Shared override", yaml: "rules+: ['MATCH,Shared']", global: true)
        let system = Override(name: "System override", yaml: "rules+: ['MATCH,System']",
                              global: true, accessScope: .systemProxy)
        let tunnel = Override(name: "Tunnel override", yaml: "rules+: ['MATCH,Tunnel']", accessScope: .tun)
        var settings = Settings()
        let profile = Profile(name: "Fixture", yaml: "rules: ['MATCH,Original']", overrideIDs: [legacy.id, tunnel.id])
        settings.profiles = [profile]
        settings.active = profile.id
        settings.overrides = [legacy, system, tunnel]

        func rules(tun: Bool, systemProxy: Bool) throws -> [String] {
            let yaml = try Configuration.runtime(settings, apiPort: 19090, mixedPort: 17890, secret: "fixture",
                                                 tun: tun, systemProxy: systemProxy)
            return try XCTUnwrap(Configuration.mapping(yaml)["rules"] as? [String])
        }

        XCTAssertEqual(try rules(tun: false, systemProxy: false), ["MATCH,Original", "MATCH,Shared"])
        XCTAssertEqual(try rules(tun: false, systemProxy: true), ["MATCH,Original", "MATCH,Shared", "MATCH,System"])
        XCTAssertEqual(try rules(tun: true, systemProxy: false), ["MATCH,Original", "MATCH,Shared", "MATCH,Tunnel"])
        let encoded = try JSONEncoder().encode(settings)
        let restored = try JSONDecoder().decode(Settings.self, from: encoded)
        XCTAssertNil(restored.overrides[0].accessScope)
        XCTAssertEqual(restored.overrides[1].accessScope, .systemProxy)
        XCTAssertEqual(restored.overrides[2].accessScope, .tun)
    }

    func testDirectModeRemovesForcedDNSOutboundsFromTheEffectiveConfiguration() throws {
        var settings = Settings()
        let profile = Profile(name: "DNS fixture", yaml: """
            dns:
              enable: true
              respect-rules: true
              nameserver: ["https://1.1.1.1/dns-query#Proxy&h3=true"]
              nameserver-policy:
                "+.example.test": ["tls://1.1.1.1#Proxy", "tcp://1.0.0.1"]
              proxy-server-nameserver-policy:
                "resolver.test": "tls://1.1.1.1#DIRECT"
            rules: ["MATCH,DIRECT"]
            """)
        settings.profiles = [profile]
        settings.active = profile.id

        func dns(_ mode: String) throws -> Configuration.Mapping {
            settings.mode = mode
            let yaml = try Configuration.runtime(settings, apiPort: 19090, mixedPort: 17890, secret: "fixture", tun: true)
            return try XCTUnwrap(Configuration.mapping(yaml)["dns"] as? Configuration.Mapping)
        }

        let effective = try dns("direct")
        XCTAssertEqual(effective["respect-rules"] as? Bool, false)
        XCTAssertEqual(effective["nameserver"] as? [String], ["https://1.1.1.1/dns-query#h3=true"])
        XCTAssertEqual((effective["nameserver-policy"] as? [String: [String]])?["+.example.test"],
                       ["tls://1.1.1.1", "tcp://1.0.0.1"])
        XCTAssertEqual((effective["proxy-server-nameserver-policy"] as? [String: String])?["resolver.test"],
                       "tls://1.1.1.1")
        let restored = try dns("rule")
        XCTAssertEqual(restored["respect-rules"] as? Bool, true)
        XCTAssertEqual(restored["nameserver"] as? [String], ["https://1.1.1.1/dns-query#Proxy&h3=true"])
    }

    func testSubscriptionCapacityUsesBinaryUnits() throws {
        let usage = try XCTUnwrap(SubscriptionUsage("upload=20; download=30; total=214748364800"))
        XCTAssertEqual(usage.total, 214_748_364_800)
        XCTAssertEqual(SubscriptionUsage.formatBytes(try XCTUnwrap(usage.total), locale: Locale(identifier: "en_US")), "200 GB")
    }

    func testDisablingDNSPolicyReplacesInheritedPolicy() throws {
        var options = DNSOptions()
        var advanced = DNSOptions.Advanced(["nameserver-policy": ["+.example.test": "system"]])
        advanced.usePolicy = false
        options.advanced = advanced
        let output = try options.configuration(inherited: ["nameserver-policy": ["+.example.test": "system"]])
        XCTAssertEqual(output["nameserver-policy"] as? [String: String], [:])
    }

    func testSubscriptionUpdateFrequencyRespectsFixedAndAdvertisedIntervals() {
        var profile = Profile(name: "Subscription", yaml: "rules: []", subscriptionOptions: SubscriptionOptions())
        profile.advertisedUpdateMinutes = 180
        XCTAssertEqual(profile.updateIntervalMinutes(), 180)
        XCTAssertEqual(profile.updateIntervalMinutes(defaultFrequency: .hourly), 60)

        profile.subscriptionOptions?.intervalMinutes = 300
        profile.subscriptionOptions?.fixedInterval = true
        XCTAssertEqual(profile.updateIntervalMinutes(defaultFrequency: .hourly), 300)
        profile.subscriptionOptions?.fixedInterval = false
        profile.advertisedUpdateMinutes = nil
        XCTAssertEqual(profile.updateIntervalMinutes(), 300)
    }

    @MainActor
    func testDisabledLaunchUpdatesStillRefreshDueSubscriptions() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ConfigurationStore(directory: folder)
        try store.prepare()
        defer { try? FileManager.default.removeItem(at: folder) }
        let profile = Profile(name: "Subscription", source: URL(string: "http://127.0.0.1:1/profile"),
                              yaml: "rules: []", updated: .distantPast)
        try store.save(Settings(profiles: [profile], subscriptionUpdateFrequency: .hourly))
        let model = try AppModel(folder: folder, executable: URL(fileURLWithPath: "/usr/bin/true"))
        defer { try? model.shutdown() }

        XCTAssertFalse(model.settings.updatesSubscriptionsOnLaunch)
        model.checkSubscriptionUpdates(onLaunch: true)
        XCTAssertFalse(model.canRefreshSubscriptions, "A due subscription still refreshes on the normal schedule.")
    }

    @MainActor
    func testLaunchUpdatesRefreshBeforeDueWithoutChangingFrequency() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ConfigurationStore(directory: folder)
        try store.prepare()
        defer { try? FileManager.default.removeItem(at: folder) }
        let profile = Profile(name: "Subscription", source: URL(string: "http://127.0.0.1:1/profile"), yaml: "rules: []")
        try store.save(Settings(profiles: [profile], subscriptionUpdateFrequency: .everySixHours))
        let model = try AppModel(folder: folder, executable: URL(fileURLWithPath: "/usr/bin/true"))
        defer { try? model.shutdown() }

        try model.saveAppPreferences { $0.updatesSubscriptionsOnLaunch = true }
        let saved = try store.load()
        XCTAssertTrue(saved.updatesSubscriptionsOnLaunch)
        XCTAssertEqual(saved.subscriptionUpdateFrequency, .everySixHours)
        model.checkSubscriptionUpdates()
        XCTAssertTrue(model.canRefreshSubscriptions, "The normal check must respect the saved interval.")
        model.checkSubscriptionUpdates(onLaunch: true)
        XCTAssertFalse(model.canRefreshSubscriptions, "The launch check may refresh a subscription before its due time.")
    }

    @MainActor
    func testManualSubscriptionRefreshWithLaunchUpdatesDisabled() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ConfigurationStore(directory: folder)
        try store.prepare()
        defer { try? FileManager.default.removeItem(at: folder) }
        let profile = Profile(name: "Subscription", source: URL(string: "http://127.0.0.1:1/profile"), yaml: "rules: []")
        try store.save(Settings(profiles: [profile], automaticSubscriptionUpdates: false))
        let model = try AppModel(folder: folder, executable: URL(fileURLWithPath: "/usr/bin/true"))
        defer { try? model.shutdown() }

        model.refreshSubscriptions(profile.id)
        XCTAssertFalse(model.canRefreshSubscriptions, "Manual refresh must still be available.")
    }

    func testTUNToggleOnlyUsesHotPatchWhenOtherConfigurationMatches() throws {
        var settings = Settings()
        settings.dns = true
        var options = TunnelOptions()
        options.automaticDNS = true
        settings.tunnelOptions = options
        func config(_ enabled: Bool) throws -> Configuration.Mapping {
            try Configuration.mapping(Configuration.runtime(settings, apiPort: 43210, mixedPort: 43211,
                                                            secret: "test", tun: enabled))
        }
        let disabled = try config(false)
        let enabled = try config(true)
        XCTAssertTrue(Configuration.differOnlyInTUNEnable(disabled, enabled))
        XCTAssertTrue(Configuration.differOnlyInTUNEnable(enabled, disabled))
        XCTAssertEqual((enabled["tun"] as? Configuration.Mapping)?["dns-mode"] as? String, "native")
        settings.dns = false
        XCTAssertFalse(try Configuration.differOnlyInTUNEnable(config(false), config(true)))
    }

    func testSystemDNSInDirectModeSuspendsDNSHijackingWithoutLosingSettings() throws {
        let profile = Profile(name: "Subscription", yaml: """
        dns:
          enable: true
          nameserver: [1.1.1.1]
        rules: ["MATCH,DIRECT"]
        """)
        var settings = Settings(profiles: [profile], active: profile.id)
        var tunnel = TunnelOptions()
        tunnel.automaticDNS = true
        tunnel.dnsHijack = ["any:53"]
        settings.tunnelOptions = tunnel
        settings.useSystemDNSInDirectMode = true

        func config() throws -> Configuration.Mapping {
            try Configuration.mapping(Configuration.runtime(settings, apiPort: 43210, mixedPort: 43211,
                                                           secret: "test", tun: true))
        }

        settings.mode = "direct"
        let direct = try config()
        XCTAssertFalse(settings.tunnelSetsSystemDNS)
        XCTAssertEqual((direct["dns"] as? Configuration.Mapping)?["enable"] as? Bool, false)
        XCTAssertEqual((direct["tun"] as? Configuration.Mapping)?["dns-hijack"] as? [String], [])

        settings.mode = "rule"
        let rule = try config()
        XCTAssertTrue(settings.tunnelSetsSystemDNS)
        XCTAssertEqual((rule["dns"] as? Configuration.Mapping)?["enable"] as? Bool, true)
        XCTAssertEqual((rule["tun"] as? Configuration.Mapping)?["dns-hijack"] as? [String], ["any:53"])
    }

    func testTUNSystemDNSUsesPhysicalUpstreamsOnlyInRunningConfiguration() throws {
        let configured = """
        tun:
          enable: true
          dns-mode: native
        dns:
          enable: true
          default-nameserver: [system]
          nameserver: [system, 'https://dns.example/dns-query#openAI']
          direct-nameserver: ['system://']
          nameserver-policy:
            '+.example.test': system
            '+.explicit.test': '223.5.5.5#DIRECT'
        rules: ['DOMAIN-SUFFIX,example.test,DIRECT', 'MATCH,openAI']
        """
        let upstreams = ["udp://192.168.31.1:53#DIRECT", "udp://[fe80::1%25en0]:53#DIRECT"]
        let result = try Configuration.mapping(Configuration.applyingPhysicalDNS(to: configured) { upstreams })
        let dns = try XCTUnwrap(result["dns"] as? Configuration.Mapping)
        let policy = try XCTUnwrap(dns["nameserver-policy"] as? Configuration.Mapping)
        XCTAssertEqual(dns["nameserver"] as? [String], upstreams + ["https://dns.example/dns-query#openAI"])
        XCTAssertEqual(dns["default-nameserver"] as? [String], [upstreams[0]])
        XCTAssertEqual(dns["direct-nameserver"] as? [String], upstreams)
        XCTAssertEqual(policy["+.example.test"] as? [String], upstreams)
        XCTAssertEqual(policy["+.explicit.test"] as? String, "223.5.5.5#DIRECT")
        XCTAssertEqual(result["rules"] as? [String], ["DOMAIN-SUFFIX,example.test,DIRECT", "MATCH,openAI"])

        let off = configured.replacingOccurrences(of: "enable: true\n  dns-mode", with: "enable: false\n  dns-mode")
        XCTAssertEqual(try Configuration.applyingPhysicalDNS(to: off) {
            XCTFail("Should not look up physical DNS with TUN off")
            return []
        }, off)
        let disabled = configured.replacingOccurrences(of: "dns-mode: native", with: "dns-mode: disabled")
        XCTAssertEqual(try Configuration.applyingPhysicalDNS(to: disabled) { upstreams }, disabled)
        let offline = try Configuration.mapping(Configuration.applyingPhysicalDNS(to: configured) { [] })
        let offlineDNS = try XCTUnwrap(offline["dns"] as? Configuration.Mapping)
        XCTAssertEqual(offlineDNS["default-nameserver"] as? [String], ["system"])
        let offlinePolicy = try XCTUnwrap(offlineDNS["nameserver-policy"] as? Configuration.Mapping)
        XCTAssertEqual(offlinePolicy["+.example.test"] as? String, "rcode://server_failure")
    }

    func testPhysicalDNSIgnoresTunnelAndFollowsTheCurrentNetworkService() {
        var data: [String: [String: Any]] = [
            "State:/Network/Global/IPv4": ["PrimaryService": "vpn", "PrimaryInterface": "utun4"],
            "State:/Network/Global/DNS": ["ServerAddresses": ["198.18.0.2"]],
            "Setup:/Network/Global/IPv4": ["ServiceOrder": ["wifi", "ethernet"]],
            "Setup:/Network/Service/wifi/Interface": ["DeviceName": "en0"],
            "State:/Network/Service/wifi/IPv4": ["Addresses": ["192.168.31.15"]],
            "State:/Network/Service/wifi/DNS": ["ServerAddresses": ["198.18.0.2", "192.168.31.1"]],
            "Setup:/Network/Service/ethernet/Interface": ["DeviceName": "en5"],
            "State:/Network/Service/ethernet/IPv4": ["Addresses": ["10.5.1.8"]],
            "Setup:/Network/Service/ethernet/DNS": ["ServerAddresses": ["10.5.1.53", "fe80::1"]]
        ]
        XCTAssertEqual(NetworkDetails.physicalDNSUpstreams { data[$0] ?? [:] },
                       ["udp://192.168.31.1:53#DIRECT"])
        data["State:/Network/Global/IPv4"] = ["PrimaryService": "ethernet", "PrimaryInterface": "en5"]
        XCTAssertEqual(NetworkDetails.physicalDNSUpstreams { data[$0] ?? [:] },
                       ["udp://10.5.1.53:53#DIRECT", "udp://[fe80::1%25en5]:53#DIRECT"])
        data.removeValue(forKey: "Setup:/Network/Service/ethernet/DNS")
        XCTAssertEqual(NetworkDetails.physicalDNSUpstreams { data[$0] ?? [:] }, ["dhcp://en5"])
    }

    func testLegacyRuleEditorDataBecomesAProfileOverrideWithoutChangingRules() throws {
        let override = Override(name: "Existing override", yaml: "rules: [\"MATCH,REJECT\"]", global: true)
        let profile = Profile(name: "Subscription", yaml: "rules: [\"MATCH,DIRECT\"]",
                              ruleYAML: "rules: [\"DOMAIN,test.invalid,REJECT\", \"MATCH,DIRECT\"]")
        var settings = Settings(profiles: [profile], active: profile.id, overrides: [override])
        let previous = try Configuration.runtime(settings, apiPort: 43210, mixedPort: 43211, secret: "test", tun: false)
        XCTAssertTrue(settings.migrateProfileRuleOverrides())
        XCTAssertNil(settings.current?.ruleYAML)
        XCTAssertEqual(settings.current?.overrideIDs, settings.overrides.last.map { [$0.id] })
        let migrated = try Configuration.runtime(settings, apiPort: 43210, mixedPort: 43211, secret: "test", tun: false)
        XCTAssertEqual(try Configuration.ruleList(profile.ruleYAML!), try Configuration.mapping(migrated)["rules"] as? [String])
        XCTAssertEqual(previous, migrated)
        XCTAssertFalse(settings.migrateProfileRuleOverrides())
    }

    func testRuntimeAppliesEachOverrideOnceAndKeepsControllerLocal() throws {
        let global = Override(name: "First", yaml: "+rules: [\"GEOIP,CN,DIRECT\"]\n", global: true)
        let local = Override(name: "Second", yaml: """
        rules+:
          - "MATCH,DIRECT"
        external-controller: 0.0.0.0:9090
        allow-lan: true
        external-controller-unix: /tmp/public.sock
        """)
        var settings = Settings()
        settings.overrides = [global, local]
        let profile = Profile(name: "test", yaml: "rules: []", overrideIDs: [global.id, local.id])
        settings.profiles = [profile]
        settings.active = profile.id
        let yaml = try Configuration.runtime(settings, apiPort: 43210, mixedPort: 43211, secret: "private", tun: false)
        let result = try Configuration.mapping(yaml)
        XCTAssertEqual(result["rules"] as? [String], ["GEOIP,CN,DIRECT", "MATCH,DIRECT"])
        XCTAssertEqual(result["external-controller"] as? String, "127.0.0.1:43210")
        XCTAssertEqual(result["allow-lan"] as? Bool, false)
        XCTAssertNil(result["external-controller-unix"])
        XCTAssertNil(try Configuration.mapping(Configuration.publicRuntime(yaml))["secret"])
    }

    func testInvalidRuleDraftCannotBeParsedAsRuleList() {
        XCTAssertThrowsError(try Configuration.ruleList("rules: [broken"))
        XCTAssertThrowsError(try Configuration.ruleList("rules: 42"))
        XCTAssertThrowsError(try Configuration.ruleList("rules: []\nport: 7890"))
    }

    func testRuntimePreservesDNSDomainWildcardKeysInOverrides() throws {
        let item = Override(name: "DNS", yaml: """
            dns:
              nameserver-policy:
                "+.example.com": ["https://1.1.1.1/dns-query#Proxy"]
                "+.example.org": "https://8.8.8.8/dns-query"
            """, global: true)
        let profile = Profile(name: "test", yaml: """
            dns:
              nameserver-policy:
                "+.example.com": ["https://9.9.9.9/dns-query"]
            rules: ["MATCH,DIRECT"]
            """)
        let settings = Settings(profiles: [profile], active: profile.id, overrides: [item])
        let runtime = try Configuration.runtime(settings, apiPort: 43210, mixedPort: 43211, secret: "test", tun: false)
        let dns = try XCTUnwrap(Configuration.mapping(runtime)["dns"] as? Configuration.Mapping)
        let policy = try XCTUnwrap(dns["nameserver-policy"] as? Configuration.Mapping)
        XCTAssertEqual(policy["+.example.com"] as? [String], ["https://1.1.1.1/dns-query#Proxy"])
        XCTAssertEqual(policy["+.example.org"] as? String, "https://8.8.8.8/dns-query")
        XCTAssertNil(policy[".example.com"])
        XCTAssertNil(policy[".example.org"])
    }

    @MainActor
    func testRejectedRulesKeepRunningCoreAndLastSavedProfile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let corePath = ProcessInfo.processInfo.environment["CLASH_MIN_TEST_MIHOMO"]
            ?? "dist/Clash Mini.app/Contents/Resources/mihomo"
        if !FileManager.default.isExecutableFile(atPath: corePath) {
            throw XCTSkip("Build the app first or set CLASH_MIN_TEST_MIHOMO to the official stable binary.")
        }
        let model = try AppModel(folder: root, executable: URL(fileURLWithPath: corePath))
        defer {
            try? model.shutdown()
            try? FileManager.default.removeItem(at: root)
        }
        var settings = Settings()
        let profile = Profile(name: "Local fixture", yaml: "rules:\n  - MATCH,DIRECT\n")
        settings.profiles = [profile]
        settings.active = profile.id
        try await model.commit(settings)
        XCTAssertTrue(model.running)
        let override = Override(name: "Rule fixture", yaml: "rules:\n  - DOMAIN,example.org,REJECT\n  - MATCH,DIRECT", global: true)
        try await model.saveOverride(override)
        let before = model.runtime
        let validRules = try Configuration.mapping(before)["rules"] as? [String]
        XCTAssertEqual(validRules?.first, "DOMAIN,example.org,REJECT")
        do {
            var invalid = override
            invalid.yaml = "rules:\n  - NONEXISTENT-RULE,bad,DIRECT"
            try await model.saveOverride(invalid)
            XCTFail("The core must reject unknown rules.")
        } catch {
            XCTAssertTrue(model.running)
            XCTAssertEqual(model.runtime, before)
            let response = try await model.core.get("/rules")
            let rows = response["rules"] as? [[String: Any]]
            XCTAssertEqual(rows?.first?["payload"] as? String, "example.org")
            XCTAssertEqual(try ConfigurationStore(directory: root).load().overrides.first?.yaml, override.yaml)
        }
    }

    @MainActor
    func testSlowTUNShutdownReleasesControllerAndRetriesOrdinaryCore() async throws {
        let corePath = ProcessInfo.processInfo.environment["CLASH_MIN_TEST_MIHOMO"]
            ?? "dist/Clash Mini.app/Contents/Resources/mihomo"
        guard FileManager.default.isExecutableFile(atPath: corePath) else {
            throw XCTSkip("Build the app first or set CLASH_MIN_TEST_MIHOMO to the official stable binary.")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try ConfigurationStore(directory: root).prepare()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = URL(fileURLWithPath: corePath)
        let launcher = root.appendingPathComponent("fixture-launcher")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("mihomo"), withDestinationURL: executable)
        try Data(#"""
        #!/bin/sh
        if [ ! -e "$2/first-start" ]; then
            /usr/bin/touch "$2/first-start"
            exit 1
        fi
        exec "$2/mihomo" "$@"
        """#.utf8).write(to: launcher)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: launcher.path)
        let core = try Mihomo(executable: launcher, directory: root)
        var exitStatuses: [Int32] = []
        core.onExit = { exitStatuses.append($0) }
        let lease = root.appendingPathComponent("fixture.lease")
        let config = root.appendingPathComponent("fixture.yaml")
        let yaml = try Configuration.runtime(Settings(), apiPort: core.apiPort, mixedPort: core.mixedPort,
                                             secret: core.secret, tun: false)
        try Data().write(to: lease)
        try Data(yaml.utf8).write(to: config)

        // Use a normal core under a lease-driven supervisor to reproduce the same port handoff without creating a system tunnel.
        let supervisor = Process()
        supervisor.executableURL = URL(fileURLWithPath: "/bin/sh")
        supervisor.arguments = ["-c", #"""
        while [ -e "$1" ] && [ ! -e "$1.start" ]; do /bin/sleep 0.05; done
        [ -e "$1" ] || exit 0
        "$2" -d "$3" -f "$4" &
        core=$!
        trap 'kill "$core" 2>/dev/null || true; wait "$core" 2>/dev/null || true' EXIT
        trap 'exit 1' TERM INT
        while [ -e "$1" ]; do /bin/sleep 0.05; done
        /bin/sleep 5.5
        """#, "tun-close-fixture", lease.path, executable.path, root.path, config.path]
        supervisor.standardOutput = FileHandle.nullDevice
        supervisor.standardError = FileHandle.nullDevice
        try supervisor.run()
        defer {
            core.stopNow()
            if supervisor.isRunning { supervisor.terminate() }
            supervisor.waitUntilExit()
        }

        try await core.start(config, elevatedSession: TUNSession(lease: lease, supervisor: supervisor.processIdentifier))
        try await core.stop()
        XCTAssertFalse(supervisor.isRunning)
        try await core.startAfterTUN(config)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("first-start").path))
        XCTAssertTrue(exitStatuses.isEmpty)
        XCTAssertTrue(core.running)
        XCTAssertFalse(core.privileged)
        let effective = try await core.get("/configs")
        XCTAssertEqual((effective["tun"] as? [String: Any])?["enable"] as? Bool, false)
        try await core.stop()
    }

    func testTUNAuthorizationReplyAcceptsAppleScriptAndShellSeparators() throws {
        for separator in ["\r", "\n", "\t", "\r\n"] {
            let reply = "1234\(separator)/private/var/tmp/clash-mini-tun.ABCDEFGH\n"
            let (pid, state) = try XCTUnwrap(TUNSession.parseSupervisorReply(reply))
            XCTAssertEqual(pid, 1234)
            XCTAssertEqual(state.path, "/private/var/tmp/clash-mini-tun.ABCDEFGH/state")
        }
        XCTAssertNil(TUNSession.parseSupervisorReply("1\t/private/var/tmp/clash-mini-tun.ABCDEFGH"))
        XCTAssertNil(TUNSession.parseSupervisorReply("1234\t/private/var/tmp/clash-mini-tun.ABCDEFGH/other"))
    }

    func testTUNSupervisorDetachesFromParentProcessGroupAndRestoresDefaultSignals() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let work = root.appendingPathComponent("work", isDirectory: true)
        let coreDir = work.appendingPathComponent("core", isDirectory: true)
        let usedDir = coreDir.appendingPathComponent("used", isDirectory: true)
        try FileManager.default.createDirectory(at: usedDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let lease = root.appendingPathComponent("session.lease")
        try Data().write(to: lease)

        let verifier = coreDir.appendingPathComponent("verify-request")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: verifier)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: verifier.path)

        let childInfo = root.appendingPathComponent("child-info")
        let dummyCore = root.appendingPathComponent("dummy-core")
        try Data("""
        #!/bin/sh
        trap 'exit 0' TERM
        printf '%s\\n' "$$" > "\(childInfo.path)"
        while true; do /bin/sleep 0.1; done
        """.utf8).write(to: dummyCore)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dummyCore.path)

        let previousTerm = signal(SIGTERM, SIG_IGN)
        let supervisor = TUNSession.spawnSupervisor(
            stableBinary: dummyCore.path, workPath: work.path,
            leasePath: lease.path, clientPID: String(getpid()), publicKey: "fixture-key"
        )
        signal(SIGTERM, previousTerm)

        let supervisorPID = try XCTUnwrap(supervisor)
        var reaped = false
        defer {
            if !reaped {
                var status: Int32 = 0
                if waitpid(supervisorPID, &status, WNOHANG) == 0 {
                    kill(supervisorPID, SIGKILL)
                    waitpid(supervisorPID, &status, 0)
                }
            }
        }

        XCTAssertEqual(getpgid(supervisorPID), supervisorPID, "Supervisor must start in its own process group.")
        XCTAssertNotEqual(getpgid(supervisorPID), getpgid(0), "Supervisor must detach from parent process group.")
        XCTAssertEqual(getsid(supervisorPID), supervisorPID, "Supervisor must lead its own session.")

        let token = UUID().uuidString
        try Data("sig\n\(token)\nrules: []\n".utf8).write(to: lease.appendingPathExtension("request"))
        try Data(token.utf8).write(to: lease.appendingPathExtension("start"))

        let startDeadline = Date().addingTimeInterval(5)
        var childPID: pid_t?
        while Date() < startDeadline {
            if let text = try? String(contentsOf: childInfo, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
               let parsed = pid_t(text), parsed > 1 {
                childPID = parsed
                break
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        let spawnedChild = try XCTUnwrap(childPID, "Supervisor should launch the core child.")
        XCTAssertEqual(getpgid(spawnedChild), supervisorPID, "Core child must share the detached supervisor process group.")
        XCTAssertNotEqual(getpgid(spawnedChild), getpgid(0), "Core child must not belong to the parent process group.")

        // Sending SIGTERM directly verifies POSIX_SPAWN_SETSIGDEF cleared the inherited SIG_IGN.
        XCTAssertEqual(kill(supervisorPID, SIGTERM), 0)
        let exitDeadline = Date().addingTimeInterval(5)
        var status: Int32 = 0
        while Date() < exitDeadline {
            if waitpid(supervisorPID, &status, WNOHANG) == supervisorPID {
                reaped = true
                break
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTAssertTrue(reaped, "Supervisor should trap SIGTERM and exit cleanly even when parent ignored SIGTERM.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: work.path), "Supervisor cleanup should remove the work directory.")
    }

    func testSignedSystemProxyRequestIsSessionBoundAndCannotBeUsedAsTUNConfiguration() throws {
        let key = Curve25519.Signing.PrivateKey()
        let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
        let options = SystemProxyOptions()
        let request = NetworkProxyRequest(id: UUID(), operation: .enable(port: 7890, options: options))
        var signed = try request.signed(using: key)
        let decoded = try XCTUnwrap(NetworkProxyRequest.decode(signed, publicKey: publicKey))
        XCTAssertEqual(decoded.id, request.id)
        guard case let .enable(port, receivedOptions) = decoded.operation else { return XCTFail("Expected an enable request.") }
        XCTAssertEqual(port, 7890)
        XCTAssertEqual(receivedOptions, options)
        XCTAssertNil(NetworkProxyRequest.decode(signed, publicKey: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()))

        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try signed.write(to: file)
        XCTAssertFalse(TUNSession.verifyRequest(publicKey: publicKey, file: file.path))
        signed[signed.index(before: signed.endIndex)] ^= 1
        XCTAssertNil(NetworkProxyRequest.decode(signed, publicKey: publicKey))
    }

    @MainActor
    func testStartupRestoresSavedTUNIntentAndFallsBackWithoutAuthorization() async throws {
        try XCTSkipIf(geteuid() == 0, "Run this check as a regular user.")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let corePath = ProcessInfo.processInfo.environment["CLASH_MIN_TEST_MIHOMO"]
            ?? "dist/Clash Mini.app/Contents/Resources/mihomo"
        guard FileManager.default.isExecutableFile(atPath: corePath) else {
            throw XCTSkip("Build the app first or set CLASH_MIN_TEST_MIHOMO to the official stable binary.")
        }
        let executable = URL(fileURLWithPath: corePath)
        let store = ConfigurationStore(directory: root)
        try store.prepare()
        defer { try? FileManager.default.removeItem(at: root) }
        var settings = Settings()
        settings.restoreTUNOnLaunch = true
        try store.save(settings)
        let model = try AppModel(folder: root, executable: executable)
        defer { try? model.shutdown() }

        do {
            try await model.start()
            XCTFail("Startup should attempt to authorize TUN and report the unbundled test executable.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains(T("TUN requires the signed Mihomo bundled with Clash Mini.")))
        }
        let effective = try await model.core.get("/configs")
        XCTAssertEqual((effective["tun"] as? [String: Any])?["enable"] as? Bool, false)
        XCTAssertTrue(model.running)
        XCTAssertFalse(model.tun)
        XCTAssertEqual(try store.load().restoreTUNOnLaunch, true)

        try model.clearTUNRestorePreference()
        XCTAssertEqual(try store.load().restoreTUNOnLaunch, false)
        try await model.core.stop()
        let relaunched = try AppModel(folder: root, executable: executable)
        defer { try? relaunched.shutdown() }
        try await relaunched.start()
        XCTAssertTrue(relaunched.running)
        XCTAssertFalse(relaunched.tun)
    }

    @MainActor
    func testCurrentModeGroupOrderAndOverridesUseTheEffectiveCoreConfiguration() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let corePath = ProcessInfo.processInfo.environment["CLASH_MIN_TEST_MIHOMO"]
            ?? "dist/Clash Mini.app/Contents/Resources/mihomo"
        guard FileManager.default.isExecutableFile(atPath: corePath) else {
            throw XCTSkip("Build the app first or set CLASH_MIN_TEST_MIHOMO to the official stable binary.")
        }
        let model = try AppModel(folder: root, executable: URL(fileURLWithPath: corePath))
        defer {
            try? model.shutdown()
            try? FileManager.default.removeItem(at: root)
        }
        var settings = Settings()
        let profile = Profile(name: "Local fixture", yaml: """
            proxy-groups:
              - name: Zebra
                type: select
                proxies: [DIRECT, REJECT]
              - name: Alpha
                type: select
                proxies: [DIRECT]
            rules: ["MATCH,Zebra"]
            """)
        settings.profiles = [profile]
        settings.active = profile.id
        try await model.commit(settings)
        XCTAssertEqual(model.proxyGroupNames, ["Zebra", "Alpha"])

        var fullRedraws = 0
        model.update = { if case .state = $0 { fullRedraws += 1 } }
        model.selectNode(group: "Zebra", node: "REJECT")
        model.selectNode(group: "Zebra", node: "DIRECT")
        model.selectNode(group: "Zebra", node: "REJECT")
        let deadline = ContinuousClock.now + .seconds(5)
        while model.busy && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(model.busy)
        XCTAssertEqual(model.proxyGroups["Zebra"]?.selected, "REJECT")
        let selectedProxy = try await model.core.get("/proxies/Zebra")
        XCTAssertEqual(selectedProxy["now"] as? String, "REJECT")
        XCTAssertEqual(fullRedraws, 0, "Switching nodes should not invalidate the entire window.")
        model.update = nil
        try await model.setMode("direct")
        XCTAssertEqual(model.proxyGroupNames, ["Zebra", "Alpha"])
        let directConfig = try await model.core.get("/configs")
        XCTAssertEqual(directConfig["mode"] as? String, "direct")
        try await model.changeOverrideSwitch(.dns)
        try await model.changeOverrideSwitch(.sniff)
        try await model.setMode("global")
        XCTAssertEqual(model.proxyGroupNames.first, "GLOBAL")
        XCTAssertEqual(model.proxyGroups["Zebra"]?.selected, "REJECT")
        XCTAssertEqual(model.settings.mode, "global")
        let runtime = try Configuration.mapping(model.runtime)
        XCTAssertEqual((runtime["dns"] as? [String: Any])?["enable"] as? Bool, true)
        XCTAssertEqual((runtime["sniffer"] as? [String: Any])?["enable"] as? Bool, true)
    }

    func testLogLevelIncludesMoreSevereEntries() {
        XCTAssertTrue(LogLevelFilter.info.includes("info"))
        XCTAssertTrue(LogLevelFilter.info.includes("warning"))
        XCTAssertTrue(LogLevelFilter.info.includes("error"))
        XCTAssertFalse(LogLevelFilter.info.includes("debug"))
        XCTAssertTrue(LogLevelFilter.warning.includes("warn"))
        XCTAssertFalse(LogLevelFilter.error.includes("warn"))
    }

    @MainActor
    func testTUNGlobalDefaultFollowsThePrimaryGroupWithoutOverridingExplicitSelections() throws {
        let primary = "🚀 节点选择"
        let groups = ["Regional", primary]
        let members = ["DIRECT", "Regional", primary]
        func selection(now: String = "DIRECT", from groups: [String],
                       explicit: String? = nil) throws -> String? {
            let global = try XCTUnwrap(ProxyGroupSummary(["all": members, "type": "Selector", "now": now]))
            return AppModel.defaultTUNGlobalSelection(groups: groups, global: global, explicitSelection: explicit)
        }
        XCTAssertEqual(try selection(from: groups), primary)
        XCTAssertEqual(try selection(from: groups, explicit: "Removed node"), primary)
        XCTAssertNil(try selection(from: groups, explicit: "DIRECT"))
        XCTAssertNil(try selection(now: "Regional", from: groups))
        XCTAssertNil(try selection(from: groups + ["GLOBAL"]))
        XCTAssertNil(try selection(from: ["Regional"]))
    }
}
