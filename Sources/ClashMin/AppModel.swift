import AppKit
import CryptoKit
import Darwin
import Foundation

enum Page: String, CaseIterable {
    case profiles, proxies, rules, resources, overrides, connections, kernel, dns, sniff, settings, logs, network, usage, system, tun

    var title: String {
        switch self {
        case .profiles: return T("Profiles & Subscriptions")
        case .proxies: return T("Proxy Groups")
        case .rules: return T("Routing Rules")
        case .resources: return T("External Resources")
        case .overrides: return T("Overrides")
        case .connections: return T("Connections")
        case .kernel: return T("Core Settings")
        case .dns: return T("DNS Override")
        case .sniff: return T("Sniffer Override")
        case .settings: return T("App Settings")
        case .logs: return T("Logs")
        case .network: return T("Network Information")
        case .usage: return T("Usage")
        case .system: return T("System Proxy")
        case .tun: return T("TUN")
        }
    }
}

struct LogEntry {
    let id = UUID()
    private static let startupLine = #/^time="([^"]+)"\s+level=([a-z]+)\s+msg=(.*)$/#
    let time: Date
    let level: String
    let text: String

    init(level: String, text: String, time: Date = Date()) {
        self.level = level
        self.text = text
        self.time = time
    }

    init(coreLine: String, receivedAt: Date = Date()) {
        guard let fields = coreLine.wholeMatch(of: Self.startupLine) else {
            self.init(level: "info", text: coreLine, time: receivedAt)
            return
        }
        let timestamp = String(fields.1)
        let time = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(timestamp))
            ?? (try? Date.ISO8601FormatStyle().parse(timestamp)) ?? receivedAt
        let quoted = String(fields.3)
        let message = (try? JSONDecoder().decode(String.self, from: Data(quoted.utf8)))
            ?? (quoted.hasPrefix("\"") && quoted.hasSuffix("\"") ? String(quoted.dropFirst().dropLast()) : quoted)
        self.init(level: String(fields.2), text: message, time: time)
    }
}

enum LogLevelFilter: String, CaseIterable {
    case all, debug, info, warning, error

    var title: String { T(self == .all ? "All Levels" : rawValue.capitalized) }

    func includes(_ level: String) -> Bool {
        if self == .all { return true }
        let levels = Self.allCases
        let name = level.lowercased()
        guard let rank = levels.firstIndex(of: self),
              let entry = Self(rawValue: name == "warn" ? "warning" : name),
              let entryRank = levels.firstIndex(of: entry) else { return false }
        return entryRank >= rank
    }
}

enum ProxyLatency: Sendable {
    case untested, testing, measured(Int), failed
}

struct ProxyNodeDetails {
    let protocolName: String
    let supportsUDP: Bool
    var latency: ProxyLatency

    init(_ proxy: [String: Any]?) {
        protocolName = proxy?["type"] as? String ?? ""
        supportsUDP = proxy?["udp"] as? Bool == true
        if let history = proxy?["history"] as? [[String: Any]], let delay = history.last?["delay"] as? Int {
            latency = delay > 0 ? .measured(delay) : .failed
        } else {
            latency = .untested
        }
    }
}

struct ProxyGroupSummary {
    let members: [String]
    var selected: String?
    let type: String
    let hidden: Bool
    var isAutomatic: Bool { type == "URLTest" || type == "Fallback" }

    init?(_ proxy: [String: Any]) {
        guard let members = proxy["all"] as? [String] else { return nil }
        self.members = members
        selected = proxy["now"] as? String
        type = proxy["type"] as? String ?? ""
        hidden = proxy["hidden"] as? Bool == true
    }
}

@MainActor
final class AppModel {
    private struct ProviderNode {
        let provider: String
        let details: ProxyNodeDetails
    }

    private let store: ConfigurationStore
    let core: Mihomo
    let usage: TrafficUsage
    let systemProxy = SystemProxy()
    private let physicalDNSObserver = PhysicalDNSObserver()
    private var physicalDNSRefresh: Task<Void, Never>?
    private var appliedRuntime = ""
    private(set) var settings: Settings
    private(set) var runtime = "" {
        didSet {
            guard runtime != oldValue else { return }
            let configuration = try? Configuration.mapping(runtime)
            let profile = configuration?["profile"] as? Configuration.Mapping
            runtimeStoresSelected = profile?["store-selected"] as? Bool
            let groups = configuration?["proxy-groups"] as? [[String: Any]] ?? []
            configuredGroups = groups.compactMap { $0["name"] as? String }
            groupTestSettings.removeAll()
            for group in groups {
                guard let name = group["name"] as? String else { continue }
                groupTestSettings[name] = (group["url"] as? String, group["use"] as? [String] ?? [])
            }
            measuredLatencies.removeAll()
        }
    }
    private var configuredGroups: [String] = []
    private var sessionGlobalSelections: [UUID?: String] = [:]
    private var groupTestSettings: [String: (url: String?, providers: [String])] = [:]
    private var runtimeStoresSelected: Bool?
    private(set) var tun = false
    private(set) var busy = false
    private(set) var transitioning = false
    private(set) var coreReady = false
    private(set) var notice = ""
    private(set) var isError = false
    private(set) var memory: Int64 = 0
    private(set) var up: Int64 = 0
    private(set) var down: Int64 = 0
    private(set) var version = ""
    private(set) var logs: [LogEntry] = []
    private(set) var proxyNames: Set<String> = []
    private(set) var proxyGroups: [String: ProxyGroupSummary] = [:]
    private var nodeDetails: [String: ProxyNodeDetails] = [:]
    var proxyDetailsLoaded: Bool { loaded.contains(.proxies) }
    private var providerNodes: [String: [ProviderNode]] = [:]
    private var measuredLatencies: [String: [String: ProxyLatency]] = [:]
    private struct ProxyTest: Hashable {
        let group: String
        let node: String?
    }
    private var testingProxyNodes: [String: Set<String>] = [:]
    private var proxyTestTasks: [ProxyTest: Task<Void, Never>] = [:]
    private var changingRouting = false
    private var pendingProxyMode: (mode: String, onError: (() -> Void)?)?
    private var pendingProxySelections: [String: (node: String, onError: (() -> Void)?)] = [:]
    private var proxySelectionRevision = 0
    private(set) var rules: [RoutingRule] = []
    private(set) var ruleCount = 0
    private var ruleRequest = 0
    var rulePageVisible = true
    private(set) var geoDataUpdate: GeoDataUpdate?
    private(set) var coreUpdate: CoreUpdate?
    private(set) var connectionActivity = ConnectionActivity()
    private var connectionRequest = 0
    private var appliedConnectionRequest = 0
    private var logStream: Task<Void, Never>?
    private var trafficStream: Task<Void, Never>?
    private var memoryStream: Task<Void, Never>?
    private var usageSampling: Task<Void, Never>?
    private var statusMenuOpen = false
    private var windowMinimized = false
    private var polling: Task<Void, Never>?
    private var subscriptionTimer: Task<Void, Never>?
    private var subscriptionRefresh: Task<Void, Never>?
    private var applyingSubscriptionRefresh = false
    private var subscriptionRefreshError: String?
    private var subscriptionAttempts: [UUID: Date] = [:]
    private var visiblePage: Page?
    private var miniWindowVisible = false
    private var loaded = Set<Page>()
    private var pageGeneration = 0
    private var refreshGeneration = 0
    enum Update {
        case state, proxies, proxySelection, traffic, memory, logs, rules, connections
    }

    var update: ((Update) -> Void)?

    init(folder: URL, executable: URL) throws {
        store = ConfigurationStore(directory: folder)
        try store.prepare()
        usage = TrafficUsage(directory: folder)
        let working = folder.appendingPathComponent("core", isDirectory: true)
        try ConfigurationStore(directory: working).prepare()
        let fileManager = FileManager.default
        for name in ["country.mmdb", "geoip.metadb", "geoip.dat", "geosite.dat", "ASN.mmdb"] {
            let destination = working.appendingPathComponent(name)
            if !fileManager.fileExists(atPath: destination.path),
               let source = Bundle.main.resourceURL?.appendingPathComponent("GeoData").appendingPathComponent(name),
               fileManager.fileExists(atPath: source.path) {
                try fileManager.copyItem(at: source, to: destination)
            }
        }
        var stored = try store.load()
        if stored.migrateProfileRuleOverrides() { try store.save(stored) }
        core = try Mihomo(executable: executable, directory: working,
                          reservedPorts: stored.kernelOptions?.explicitPorts ?? [])
        settings = stored
        core.onLog = { [weak self] message in
            guard let self, !self.running else { return }
            let log = LogEntry(coreLine: message)
            self.addLog(log.level, log.text, time: log.time)
        }
        core.onExit = { [weak self] status in
            guard let self else { return }
            self.coreReady = false
            self.cancelProxyTest()
            self.tun = false
            self.up = 0
            self.down = 0
            self.connectionActivity.endSession()
            if self.transitioning { return }
            self.stopStreams()
            let message = L("内核已退出（\(status)）。", "The core exited (\(status)).")
            self.addLog("error", message)
            self.notice = message
            self.isError = true
            do { try self.systemProxy.restore() }
            catch { self.notice += " " + error.localizedDescription }
            self.update?(.state)
        }
        systemProxy.observe { [weak self] in self?.update?(.state) }
        physicalDNSObserver.start { [weak self] in self?.schedulePhysicalDNSRefresh() }
    }

    var running: Bool { core.running && coreReady }
    var proxyOptions: SystemProxyOptions { settings.systemProxyOptions ?? SystemProxyOptions() }
    var tunnelOptions: TunnelOptions {
        settings.tunnelOptions ?? TunnelOptions(configuredDNSRuntimeOptions["tun"] as? Configuration.Mapping ?? [:])
    }
    private var runtimeOptions: Configuration.Mapping { (try? Configuration.mapping(runtime)) ?? [:] }
    private var configuredDNSRuntimeOptions: Configuration.Mapping {
        guard settings.usesSystemDNS else { return runtimeOptions }
        var draft = settings
        draft.useSystemDNSInDirectMode = false
        guard let yaml = try? Configuration.runtime(draft, apiPort: core.apiPort, mixedPort: core.mixedPort,
                                                     secret: core.secret, tun: tun,
                                                     systemProxy: proxyEnabled) else { return runtimeOptions }
        return (try? Configuration.mapping(yaml)) ?? runtimeOptions
    }
    var kernelOptions: KernelOptions {
        let inherited = runtimeOptions
        var options = settings.kernelOptions ?? KernelOptions()
        if settings.kernelOptions == nil {
            options.ipv6 = inherited["ipv6"] as? Bool ?? options.ipv6
            options.allowedNetworks = inherited["lan-allowed-ips"] as? [String] ?? options.allowedNetworks
            options.blockedNetworks = inherited["lan-disallowed-ips"] as? [String] ?? options.blockedNetworks
        }
        let profile = inherited["profile"] as? Configuration.Mapping ?? [:]
        options.authentication = options.authentication ?? inherited["authentication"] as? [String]
        options.skipAuthPrefixes = options.skipAuthPrefixes ?? inherited["skip-auth-prefixes"] as? [String]
        options.unifiedDelay = options.unifiedDelay ?? inherited["unified-delay"] as? Bool
        options.tcpConcurrent = options.tcpConcurrent ?? inherited["tcp-concurrent"] as? Bool
        options.storeSelected = options.storeSelected ?? profile["store-selected"] as? Bool
        options.storeFakeIP = options.storeFakeIP ?? profile["store-fake-ip"] as? Bool
        options.logLevel = options.logLevel ?? (inherited["log-level"] as? String).flatMap(KernelOptions.LogLevel.init(rawValue:))
        options.processMode = options.processMode ?? (inherited["find-process-mode"] as? String).flatMap(KernelOptions.ProcessMode.init(rawValue:))
        return options
    }
    var geoDataOptions: GeoDataOptions { settings.geoDataOptions ?? GeoDataOptions(runtimeOptions) }
    var dnsOptions: DNSOptions {
        let runtime = configuredDNSRuntimeOptions
        let effective = runtime["dns"] as? Configuration.Mapping ?? [:]
        var options = settings.dnsOptions ?? DNSOptions(effective)
        options.advanced = options.advanced ?? DNSOptions.Advanced(effective, hosts: runtime["hosts"] as? Configuration.Mapping ?? [:])
        return options
    }
    var snifferOptions: SnifferOptions {
        settings.snifferOptions ?? SnifferOptions(runtimeOptions["sniffer"] as? Configuration.Mapping ?? [:])
    }
    var kernelProxyPort: Int { (settings.kernelOptions ?? KernelOptions()).proxyPort(defaultMixed: core.mixedPort) }
    var proxyEnabled: Bool { kernelProxyPort > 0 && systemProxy.isEnabled(port: kernelProxyPort, options: proxyOptions) }
    var canToggleSystemProxy: Bool { !busy && (systemProxy.hasChanges || proxyEnabled || (running && kernelProxyPort > 0)) }
    var canToggleTUN: Bool { !busy }
    var canChangeProxyMode: Bool { !busy || changingRouting || applyingSubscriptionRefresh }
    var canSelectProxyNodes: Bool { (running || applyingSubscriptionRefresh) && canChangeProxyMode }
    var canTestProxyNodes: Bool {
        running && canChangeProxyMode && !applyingSubscriptionRefresh && proxyDetailsLoaded
    }
    func canTestProxyGroup(_ group: String) -> Bool {
        guard canTestProxyNodes, proxyTestTasks[ProxyTest(group: group, node: nil)] == nil else { return false }
        return proxyGroups[group]?.members.contains { testingProxyNodes[group]?.contains($0) != true } == true
    }
    var canRefreshSubscriptions: Bool { !busy && subscriptionRefresh == nil }
    var statusMessage: String {
        if !notice.isEmpty { return notice }
        if subscriptionRefresh != nil { return T("Refreshing subscription…") }
        return subscriptionRefreshError ?? ""
    }
    var statusIsError: Bool { notice.isEmpty ? subscriptionRefreshError != nil : isError }
    private var storesProxySelections: Bool { (settings.kernelOptions?.storeSelected ?? runtimeStoresSelected) != false }

    var proxyGroupNames: [String] {
        let available = proxyGroups.filter { !$0.value.hidden }.keys
        let global = settings.mode == "global" && available.contains("GLOBAL") ? ["GLOBAL"] : []
        let remainder = available.filter { $0 != "GLOBAL" && !configuredGroups.contains($0) }.sorted()
        var seen = Set<String>()
        return (global + configuredGroups.filter { $0 != "GLOBAL" && available.contains($0) } + remainder)
            .filter { seen.insert($0).inserted }
    }

    var currentProxyPath: [String] {
        let names = proxyGroupNames
        let primary = if settings.mode == "global", proxyGroups["GLOBAL"] != nil {
            "GLOBAL"
        } else {
            Self.nodeSelectionGroup(in: names) ?? names.first { proxyGroups[$0]?.type == "Selector" } ?? names.first
        }
        guard let primary else { return [] }
        var path = [primary]
        var visited: Set<String> = [primary]
        var name = primary
        while let group = proxyGroups[name], group.type == "Selector" || group.isAutomatic,
              let selected = group.selected, !selected.isEmpty, visited.insert(selected).inserted {
            path.append(selected)
            name = selected
        }
        return path
    }

    private static func nodeSelectionGroup(in names: [String]) -> String? {
        names.first { $0 == "节点选择" }
            ?? names.first { $0.trimmingCharacters(in: CharacterSet.alphanumerics.inverted) == "节点选择" }
    }

    static func defaultTUNGlobalSelection(groups: [String], global: ProxyGroupSummary,
                                          explicitSelection: String?) -> String? {
        guard !groups.contains("GLOBAL"), global.type == "Selector", global.selected == "DIRECT",
              explicitSelection.map({ !global.members.contains($0) }) ?? true else { return nil }
        return nodeSelectionGroup(in: groups.filter { global.members.contains($0) })
    }

    func proxyNodeDetails(_ node: String, in group: String) -> ProxyNodeDetails {
        var details = providerNode(node, in: group)?.details ?? nodeDetails[node] ?? ProxyNodeDetails(nil)
        if testingProxyNodes[group]?.contains(node) == true {
            details.latency = .testing
        } else if let measured = measuredLatencies[group]?[node] {
            details.latency = measured
        }
        return details
    }

    private func providerNode(_ name: String, in group: String) -> ProviderNode? {
        guard !proxyNames.contains(name), let candidates = providerNodes[name] else { return nil }
        for provider in groupTestSettings[group]?.providers ?? [] {
            if let candidate = candidates.first(where: { $0.provider == provider }) { return candidate }
        }
        return candidates.first
    }

    func addLog(_ level: String, _ text: String, time: Date = Date()) {
        let normalized = level.lowercased()
        let standardLevel = normalized == "warn" ? "warning" : normalized == "fatal" ? "error" : normalized
        logs.append(LogEntry(level: standardLevel, text: String(text.prefix(1200)), time: time))
        if logs.count > 300 { logs.removeFirst(logs.count - 300) }
        update?(.logs)
    }

    func clearLogs() {
        logs.removeAll()
        update?(.logs)
    }

    func perform(_ note: String = "", publishing change: Update = .state,
                 operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        subscriptionRefreshError = nil
        isError = false
        notice = note
        update?(change)
        Task {
            do {
                try await operation()
                notice = ""
            } catch {
                notice = error.localizedDescription
                isError = true
                addLog("error", notice)
            }
            busy = false
            update?(change)
        }
    }

    func editProfile(_ operation: () async throws -> Void) async throws {
        guard !busy else { throw AppError(T("Another operation is in progress. Try again shortly.")) }
        busy = true
        update?(.state)
        defer {
            busy = false
            update?(.state)
        }
        try await operation()
    }

    private func file(named name: String) -> URL { core.directory.appendingPathComponent(name) }

    func commit(_ draft: Settings, tun nextTun: Bool? = nil, persist: Bool = true,
                togglingTUN: Bool = false) async throws {
        try await commit(draft, tun: nextTun, persist: persist, togglingTUN: togglingTUN,
                         validatedRuntime: nil)
    }

    private func commit(_ draft: Settings, tun nextTun: Bool? = nil, systemProxy nextSystemProxy: Bool? = nil, persist: Bool = true,
                        togglingTUN: Bool = false, validatedRuntime: String?) async throws {
        var proposed = draft
        let autoDisabledDNS = proposed.dns && Configuration.requiresDNSProtection(proposed)
        if autoDisabledDNS { proposed.dns = false }
        let targetTun = nextTun ?? tun
        if targetTun, proxyEnabled || systemProxy.hasChanges {
            throw AppError(T("Turn off System Proxy before enabling TUN."))
        }
        let proposedProxyPort = (proposed.kernelOptions ?? KernelOptions()).proxyPort(defaultMixed: core.mixedPort)
        if proposedProxyPort != kernelProxyPort && (proxyEnabled || systemProxy.hasChanges) {
            throw AppError(T("Turn off System Proxy before changing its proxy port."))
        }
        let previousController = core.controller
        let controller = core.controller(for: proposed.kernelOptions)
        let ports = try (proposed.kernelOptions ?? KernelOptions()).listeners(defaultMixed: core.mixedPort,
                                                                             apiPort: controller.port)
        let keepsSelections = validatedRuntime != nil || nextSystemProxy != nil || togglingTUN
        let previousSelections = keepsSelections
            ? proxyGroups.filter { $0.value.type == "Selector" }.compactMapValues(\.selected) : nil
        let configuredRuntime = try validatedRuntime ?? Configuration.runtime(
            proposed, apiPort: controller.port, mixedPort: core.mixedPort, secret: controller.secret, tun: targetTun,
            systemProxy: nextSystemProxy ?? proxyEnabled
        )
        let yaml = try Configuration.applyingPhysicalDNS(to: configuredRuntime) { NetworkDetails.physicalDNSUpstreams() }
        let candidate = file(named: "candidate-\(UUID().uuidString).yaml")
        let active = file(named: "active.yaml")
        let oldRuntime = appliedRuntime
        try Data(yaml.utf8).write(to: candidate, options: [.atomic])
        defer { try? FileManager.default.removeItem(at: candidate) }
        let wasRunning = running
        let wasPrivileged = core.privileged
        let needsPrivileges = (targetTun || wasPrivileged) && geteuid() != 0
        let oldMap = (try? Configuration.mapping(oldRuntime)) ?? [:]
        let newMap = try Configuration.mapping(yaml)
        let onlyTUNChanged = togglingTUN && Configuration.differOnlyInTUNEnable(oldMap, newMap)
        if !onlyTUNChanged && (validatedRuntime == nil || configuredRuntime != yaml) {
            try await core.validate(candidate)
        }
        let oldGeoAuto = oldMap["geo-auto-update"] as? Bool ?? false
        let newGeoAuto = newMap["geo-auto-update"] as? Bool ?? false
        // Mihomo registers the GeoData updater at process startup.
        let geoScheduleChanged = oldGeoAuto != newGeoAuto || (newGeoAuto &&
            oldMap["geo-update-interval"] as? Int != newMap["geo-update-interval"] as? Int)
        let replaceProcess = !wasRunning || wasPrivileged != needsPrivileges
            || previousController != controller || geoScheduleChanged
        let hotPatch = onlyTUNChanged && !replaceProcess
        let elevatedSession = replaceProcess && needsPrivileges
            ? try await core.prepareTUN(candidate) : nil
        if !hotPatch { cancelProxyTest() }
        if replaceProcess {
            coreReady = false
            stopStreams()
            do { try await core.stop() }
            catch {
                elevatedSession?.stop()
                tun = false
                throw error
            }
            if tun && !targetTun {
                tun = false
                update?(.state)
            }
        }
        var defaultGlobalSelection: String?
        do {
            if replaceProcess {
                core.controller = controller
                if wasPrivileged && !targetTun {
                    try await core.startAfterTUN(candidate)
                } else {
                    try await core.start(candidate, elevatedSession: elevatedSession)
                }
                coreReady = true
            } else if hotPatch {
                try await core.get("/configs", method: "PATCH", body: ["tun": ["enable": targetTun]])
            } else {
                try await core.apply(yaml)
            }

            // Mihomo accepts the YAML even when creating an OS listener fails.
            let effective = try await core.get("/configs")
            guard ports.allSatisfy({ effective[$0.key] as? Int == $0.value }) else {
                throw AppError(T("Mihomo could not open one or more configured ports."))
            }
            let tunnelActive = (effective["tun"] as? [String: Any])?["enable"] as? Bool ?? false
            guard tunnelActive == targetTun else {
                throw AppError(T("Mihomo could not apply the requested TUN state. Check live diagnostics."))
            }
            guard (effective["mode"] as? String)?.lowercased() == proposed.mode else {
                throw AppError(T("Mihomo did not apply the requested proxy mode."))
            }
            if targetTun, proposed.mode == "global" {
                let groups = (newMap["proxy-groups"] as? [Configuration.Mapping])?.compactMap { $0["name"] as? String } ?? []
                if Self.nodeSelectionGroup(in: groups) != nil, !groups.contains("GLOBAL"),
                   let global = ProxyGroupSummary(try await core.get("/proxies/GLOBAL")) {
                    let profile = newMap["profile"] as? Configuration.Mapping
                    let saved = profile?["store-selected"] as? Bool == false
                        ? nil : proposed.selectedNodes[selectionKey("GLOBAL", for: proposed)]
                    let explicit = sessionGlobalSelections[proposed.active] ?? saved
                    if let selection = Self.defaultTUNGlobalSelection(groups: groups, global: global, explicitSelection: explicit) {
                        defaultGlobalSelection = selection
                        try await core.get("/proxies/GLOBAL", method: "PUT", body: ["name": selection])
                        guard try await core.get("/proxies/GLOBAL")["now"] as? String == selection else {
                            throw AppError(T("Mihomo did not apply the requested proxy mode."))
                        }
                    }
                }
            }
            try Data(yaml.utf8).write(to: active, options: [.atomic])
            if persist || autoDisabledDNS { try store.save(proposed) }
        } catch {
            if defaultGlobalSelection != nil {
                _ = try? await core.get("/proxies/GLOBAL", method: "PUT", body: ["name": "DIRECT"])
            }
            if replaceProcess {
                coreReady = false
                try? await core.stop()
                core.controller = previousController
                if wasRunning {
                    await restoreCoreAfterFailedSwitch(using: oldRuntime, previousWasPrivileged: wasPrivileged)
                }
            } else if !oldRuntime.isEmpty {
                do {
                    try Data(oldRuntime.utf8).write(to: active, options: [.atomic])
                    if hotPatch {
                        try await core.get("/configs", method: "PATCH", body: ["tun": ["enable": tun]])
                    } else {
                        try await core.apply(oldRuntime)
                    }
                    let restored = try await core.get("/configs")
                    guard ["mixed-port", "port", "socks-port", "redir-port"].allSatisfy({
                        restored[$0] as? Int == oldMap[$0] as? Int
                    }), (restored["tun"] as? Configuration.Mapping)?["enable"] as? Bool == tun else {
                        throw AppError(T("Mihomo could not restore the previous ports."))
                    }
                } catch {
                    coreReady = false
                    stopStreams()
                    try? await core.stop()
                    await restoreCoreAfterFailedSwitch(using: oldRuntime, previousWasPrivileged: wasPrivileged)
                }
            }
            if let previousSelections, running {
                await refresh(.proxies, force: true)
                await restoreSelections(keeping: previousSelections)
            }
            throw error
        }
        runtime = configuredRuntime
        appliedRuntime = yaml
        if settings.active != proposed.active {
            geoDataUpdate = nil
            measuredLatencies.removeAll()
        }
        settings = proposed
        if autoDisabledDNS { addLog("warning", T("DNS Override was turned off to preserve the profile DNS policy.")) }
        tun = targetTun
        if hotPatch {
            if let defaultGlobalSelection { proxyGroups["GLOBAL"]?.selected = defaultGlobalSelection }
            return
        }
        discardPageData()
        loaded.removeAll()
        refreshGeneration += 1
        if let readyVersion = core.readyVersion { version = readyVersion }
        if replaceProcess { startStreams() }
        async let refreshedRules: Void = refresh(.rules, force: true)
        await refresh(.proxies, force: true)
        var selectionsToKeep = previousSelections
        if let defaultGlobalSelection { selectionsToKeep?["GLOBAL"] = defaultGlobalSelection }
        await restoreSelections(keeping: selectionsToKeep)
        await refreshedRules
    }

    private func restoreCoreAfterFailedSwitch(using previousRuntime: String, previousWasPrivileged: Bool) async {
        do {
            let rollback = previousWasPrivileged
                ? try Configuration.runtime(settings, apiPort: core.apiPort, mixedPort: core.mixedPort,
                                            secret: core.secret, tun: false)
                : previousRuntime
            let active = file(named: "active.yaml")
            try Data(rollback.utf8).write(to: active, options: [.atomic])
            try await core.start(active)
            coreReady = true
            tun = false
            if previousWasPrivileged { runtime = rollback }
            appliedRuntime = rollback
            startStreams()
            await refresh(.proxies, force: true)
            await restoreSelections()
        } catch {
            tun = false
            try? systemProxy.restore()
            addLog("error", T("Could not restore the previous Mihomo session.") + " " + error.localizedDescription)
        }
    }

    func start() async throws {
        defer { scheduleSubscriptionUpdates(onLaunch: true) }
        guard settings.restoreTUNOnLaunch == true else {
            try await commit(settings, persist: false)
            return
        }
        do {
            try await commit(settings, tun: true, persist: false)
        } catch {
            let failure = String.localizedStringWithFormat(T("Could not restore TUN at startup. %@"),
                                                          error.localizedDescription)
            do {
                try await commit(settings, tun: false, persist: false)
            } catch {
                throw AppError(failure + "\n" + error.localizedDescription)
            }
            throw AppError(failure)
        }
    }

    private func schedulePhysicalDNSRefresh() {
        guard tun, running, physicalDNSRefresh == nil else { return }
        physicalDNSRefresh = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            while !Task.isCancelled, self?.busy == true {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard !Task.isCancelled, let self else { return }
            self.physicalDNSRefresh = nil
            guard self.tun, self.running,
                  let next = try? Configuration.applyingPhysicalDNS(to: self.runtime, upstreams: {
                      NetworkDetails.physicalDNSUpstreams()
                  }), next != self.appliedRuntime else { return }
            self.perform { try await self.commit(self.settings, persist: false, validatedRuntime: self.runtime) }
        }
    }

    func restart() async throws {
        transitioning = true
        coreReady = false
        cancelProxyTest()
        stopStreams()
        update?(.state)
        defer { transitioning = false }
        do {
            try await core.stop()
            try await commit(settings, persist: false)
        } catch {
            tun = false
            try? systemProxy.restore()
            throw error
        }
    }

    func setMode(_ value: String) async throws {
        let enteringDirect = value == "direct" && settings.mode != value
        var new = settings
        new.mode = value
        try await commit(new)
        if enteringDirect {
            let active = try await core.get("/connections")["connections"] as? [[String: Any]] ?? []
            let proxied = active.compactMap { connection -> String? in
                guard let outbound = (connection["chains"] as? [String])?.first, outbound != "DIRECT" else {
                    return nil
                }
                return connection["id"] as? String
            }
            if !proxied.isEmpty { try await disconnect(proxied) }
        }
    }

    func setSystemProxy() async throws {
        if proxyEnabled || systemProxy.hasChanges {
            let wasEnabled = proxyEnabled
            try systemProxy.restore()
            do { try await configureSystemProxyOverrides(false) }
            catch {
                if wasEnabled {
                    do { try await applySystemProxy(proxyOptions) }
                    catch let rollback { throw AppError(error.localizedDescription + "\n" + rollback.localizedDescription) }
                }
                throw error
            }
            return
        }
        guard running else { throw AppError(T("Start Mihomo first.")) }
        guard kernelProxyPort > 0 else { throw AppError(T("Enable a mixed or HTTP port to use System Proxy.")) }
        let previous = settings
        let wasUsingTUN = tun
        if geteuid() != 0 { _ = try await core.authorizeNetwork() }
        do {
            try await configureSystemProxyOverrides(true)
            try await applySystemProxy(proxyOptions)
            if wasUsingTUN { try clearTUNRestorePreference() }
        } catch {
            do {
                try systemProxy.restore()
                if wasUsingTUN, !tun { try await commit(previous, tun: true, togglingTUN: true) }
                else if !wasUsingTUN { try await configureSystemProxyOverrides(false) }
            } catch let rollback {
                throw AppError(error.localizedDescription + "\n" + rollback.localizedDescription)
            }
            throw error
        }
    }

    private func configureSystemProxyOverrides(_ enabled: Bool) async throws {
        let systemOverrides = settings.effectiveOverrides(tun: false, systemProxy: true)
        guard tun || (running && systemOverrides.contains { $0.accessScope == .systemProxy }) else { return }
        try await commit(settings, tun: false, systemProxy: enabled, persist: false,
                         togglingTUN: tun, validatedRuntime: nil)
    }

    private func applySystemProxy(_ options: SystemProxyOptions) async throws {
        guard kernelProxyPort > 0 else { throw AppError(T("Enable a mixed or HTTP port to use System Proxy.")) }
        let authorization = geteuid() == 0 ? nil : try await core.authorizeNetwork()
        try systemProxy.enable(port: kernelProxyPort, options: options, using: authorization)
        for _ in 0..<12 {
            if systemProxy.isEnabled(port: kernelProxyPort, options: options) { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw AppError(T("The system proxy did not become active."))
    }

    func saveSystemProxyOptions(_ draft: SystemProxyOptions) async throws {
        guard !busy else { throw AppError(T("Working…")) }
        let options = try draft.validated()
        let previous = proxyOptions
        let wasEnabled = proxyEnabled
        var next = settings
        next.systemProxyOptions = options
        busy = true
        notice = ""
        isError = false
        update?(.state)
        defer {
            busy = false
            update?(.state)
        }
        do {
            if wasEnabled {
                guard !tun else { throw AppError(T("Turn off TUN before enabling System Proxy.")) }
                try await applySystemProxy(options)
            } else if systemProxy.hasChanges {
                try systemProxy.restore()
                try await configureSystemProxyOverrides(false)
            }
            try store.save(next)
            settings = next
        } catch {
            if wasEnabled, !tun, systemProxy.hasChanges {
                do { try await applySystemProxy(previous) }
                catch let rollback { throw AppError(error.localizedDescription + "\n" + rollback.localizedDescription) }
            }
            throw error
        }
    }

    func setTUN() async throws {
        let enabled = !tun
        var next = settings
        next.restoreTUNOnLaunch = enabled
        let wasUsingSystemProxy = enabled && proxyEnabled
        if enabled, systemProxy.hasChanges || wasUsingSystemProxy, geteuid() != 0 {
            _ = try await core.authorizeNetwork()
        }
        do {
            if enabled, systemProxy.hasChanges || wasUsingSystemProxy {
                try systemProxy.restore()
                for _ in 0..<12 where proxyEnabled {
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
            }
            try await commit(next, tun: enabled, togglingTUN: true)
        } catch {
            if wasUsingSystemProxy, !tun, running, !proxyEnabled {
                do {
                    try await configureSystemProxyOverrides(true)
                    try await applySystemProxy(proxyOptions)
                }
                catch let rollback { throw AppError(error.localizedDescription + "\n" + rollback.localizedDescription) }
            }
            guard !enabled, !tun, !core.tunStillStopping else { throw error }
            try clearTUNRestorePreference()
            addLog(running ? "warning" : "error", error.localizedDescription)
        }
    }

    func clearTUNRestorePreference() throws {
        var next = settings
        next.restoreTUNOnLaunch = false
        try store.save(next)
        settings = next
    }

    func changeOverrideSwitch(_ page: Page) async throws {
        if page == .tun {
            try await setTUN()
            return
        }
        var value = settings
        if page == .dns {
            value.dns.toggle()
            value.confirmedProfileDNS = value.dns ? Configuration.profileDNSFingerprint(value.current) : nil
        }
        if page == .sniff { value.sniff.toggle() }
        try await commit(value)
    }

    func savePageOptions(_ edit: (inout Settings) -> Void) async throws {
        guard !busy else { throw AppError(T("Working…")) }
        busy = true
        notice = ""
        isError = false
        update?(.state)
        defer {
            busy = false
            update?(.state)
        }
        var next = settings
        edit(&next)
        try await commit(next)
    }

    func saveAppPreferences(_ edit: (inout Settings) -> Void) throws {
        var next = settings
        edit(&next)
        let frequencyChanged = next.subscriptionUpdateFrequency != settings.subscriptionUpdateFrequency
        try store.save(next)
        settings = next
        if frequencyChanged { scheduleSubscriptionUpdates() }
    }

    func importProfile(_ url: URL, remote: Bool) async throws {
        if remote {
            try await saveSubscription(id: nil, name: url.lastPathComponent.isEmpty ? (url.host ?? T("Remote subscription")) : url.lastPathComponent,
                                       source: url, options: SubscriptionOptions())
            return
        }
        let result = try await Self.read(url, remote: remote)
        var next = settings
        let name = url.lastPathComponent.isEmpty ? (url.host ?? "profile") : url.lastPathComponent
        let item = Profile(name: name, yaml: result.0)
        next.profiles.append(item)
        next.active = item.id
        try await commit(next)
    }

    func chooseProfile(_ id: UUID) async throws {
        var next = settings
        next.active = id
        try await commit(next)
    }

    func removeProfile(_ id: UUID) async throws {
        guard !busy else { throw AppError(T("Working…")) }
        guard settings.profiles.contains(where: { $0.id == id }) else {
            throw AppError(T("The profile is no longer available."))
        }
        if settings.active == id {
            try await savePageOptions { next in
                next.profiles.removeAll { $0.id == id }
                next.active = next.profiles.first?.id
            }
        } else {
            var next = settings
            next.profiles.removeAll { $0.id == id }
            try store.save(next)
            settings = next
        }
    }

    func renameProfile(_ id: UUID, to text: String) throws {
        guard !busy else { throw AppError(T("Working…")) }
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw AppError(T("Enter a profile name.")) }
        guard let index = settings.profiles.firstIndex(where: { $0.id == id }) else {
            throw AppError(T("The profile is no longer available."))
        }
        guard settings.profiles[index].name != name else { return }
        var next = settings
        next.profiles[index].name = name
        try store.save(next)
        settings = next
    }

    private func refreshProfile(_ id: UUID) async throws {
        guard let original = settings.profiles.first(where: { $0.id == id }), let url = original.source else { return }
        let options = original.subscriptionOptions ?? SubscriptionOptions()
        let result = try await SubscriptionDownload.fetch(url, options: options, proxyPort: running ? kernelProxyPort : 0)
        var validation: (runtime: String, error: Error?)?

        while true {
            while busy { try await Task.sleep(for: .milliseconds(25)) }
            try Task.checkCancellation()
            var next = settings
            guard let index = next.profiles.firstIndex(where: { $0.id == id }), next.profiles[index].source == url,
                  (next.profiles[index].subscriptionOptions ?? SubscriptionOptions()) == options,
                  next.profiles[index].yaml == original.yaml else { return }
            Self.applyDownload(result, to: &next.profiles[index])

            let isActive = next.active == id
            var checking = next
            checking.active = id
            if isActive && checking.dns && Configuration.requiresDNSProtection(checking) { checking.dns = false }
            let controller = core.controller(for: checking.kernelOptions)
            let yaml = try Configuration.runtime(checking, apiPort: controller.port, mixedPort: core.mixedPort,
                                                 secret: controller.secret, tun: isActive && tun,
                                                 systemProxy: isActive && proxyEnabled)
            if yaml != validation?.runtime {
                do {
                    try await validateProfileRuntime(yaml)
                    validation = (yaml, nil)
                } catch {
                    validation = (yaml, error)
                }
                continue
            }
            if let error = validation?.error { throw error }

            if isActive {
                // Only the live configuration transaction is exclusive. Routing clicks can queue during it.
                applyingSubscriptionRefresh = true
                busy = true
                update?(.state)
                defer {
                    applyingSubscriptionRefresh = false
                    busy = false
                    startPendingRoutingChanges()
                    update?(.state)
                }
                try await commit(next, validatedRuntime: yaml)
            } else {
                try store.save(next)
                settings = next
            }
            return
        }
    }

    func saveSubscription(id: UUID?, name: String, source: URL, options: SubscriptionOptions) async throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw AppError(T("Enter a profile name.")) }
        try options.validate()
        var next = settings
        if let id {
            guard let index = next.profiles.firstIndex(where: { $0.id == id && $0.source != nil }) else {
                throw AppError(T("The profile is no longer available."))
            }
            let changed = next.profiles[index].source != source
            next.profiles[index].name = name
            next.profiles[index].source = source
            next.profiles[index].subscriptionOptions = options
            if changed {
                let download = try await SubscriptionDownload.fetch(source, options: options, proxyPort: running ? kernelProxyPort : 0)
                Self.applyDownload(download, to: &next.profiles[index])
            }
            try await saveProfileCandidate(next, id: id, validate: changed)
        } else {
            let download = try await SubscriptionDownload.fetch(source, options: options, proxyPort: running ? kernelProxyPort : 0)
            var profile = Profile(name: name, source: source, yaml: download.yaml, subscriptionOptions: options)
            Self.applyDownload(download, to: &profile)
            next.profiles.append(profile)
            next.active = profile.id
            try await commit(next)
        }
        if let id { subscriptionAttempts.removeValue(forKey: id) }
    }

    private static func applyDownload(_ result: SubscriptionDownload, to profile: inout Profile) {
        profile.yaml = result.yaml
        profile.usage = result.usage
        profile.subscriptionHomepage = result.homepage
        profile.advertisedUpdateMinutes = result.intervalMinutes
        profile.updated = Date()
    }

    func saveProfileYAML(_ yaml: String, id: UUID) async throws {
        var next = settings
        guard let index = next.profiles.firstIndex(where: { $0.id == id }) else { throw AppError(T("The profile is no longer available.")) }
        next.profiles[index].yaml = yaml
        try await saveProfileCandidate(next, id: id, validate: true)
    }

    func saveProfileTunnels(_ tunnels: [ProfileTunnel], id: UUID) async throws {
        var next = settings
        guard let index = next.profiles.firstIndex(where: { $0.id == id }) else { throw AppError(T("The profile is no longer available.")) }
        let options = next.kernelOptions ?? KernelOptions()
        let reserved = options.explicitPorts.union([options.mixedPort ?? core.mixedPort, options.controlPort ?? core.defaultController.port])
        var occupied = Set<String>()
        for tunnel in tunnels {
            try tunnel.validate()
            guard let port = ProfileTunnel.port(tunnel.address), !reserved.contains(port),
                  tunnel.networks.allSatisfy({ occupied.insert("\($0.rawValue) \(tunnel.address.lowercased())").inserted }) else {
                throw AppError(T("A tunnel listener conflicts with another configured port."))
            }
        }
        next.profiles[index].tunnels = tunnels
        try await saveProfileCandidate(next, id: id, validate: true)
    }

    private func saveProfileCandidate(_ next: Settings, id: UUID, validate: Bool) async throws {
        if validate, next.active == id {
            try await commit(next)
            return
        }
        if validate {
            var checking = next
            checking.active = id
            let text = try Configuration.runtime(checking, apiPort: core.apiPort, mixedPort: core.mixedPort, secret: core.secret, tun: false)
            try await validateProfileRuntime(text)
        }
        try store.save(next)
        settings = next
    }

    private func validateProfileRuntime(_ yaml: String) async throws {
        let temp = file(named: "validate-\(UUID()).yaml")
        try Data(yaml.utf8).write(to: temp, options: [.atomic])
        defer { try? FileManager.default.removeItem(at: temp) }
        try await core.validate(temp)
    }

    private enum SubscriptionRefreshTrigger {
        case manual, scheduled, launch
    }

    private func scheduleSubscriptionUpdates(onLaunch: Bool = false) {
        subscriptionTimer?.cancel()
        subscriptionTimer = Task { [weak self] in
            guard !Task.isCancelled else { return }
            self?.checkSubscriptionUpdates(onLaunch: onLaunch)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, self != nil else { return }
                self?.checkSubscriptionUpdates()
            }
        }
    }

    func checkSubscriptionUpdates(onLaunch: Bool = false) {
        guard canRefreshSubscriptions else { return }
        let trigger: SubscriptionRefreshTrigger = onLaunch && settings.updatesSubscriptionsOnLaunch ? .launch : .scheduled
        let now = Date()
        let eligible = settings.profiles.filter { shouldAutomaticallyRefresh($0, at: now, trigger: trigger) }
        refreshSubscriptions(eligible, trigger: trigger)
    }

    private func shouldAutomaticallyRefresh(_ profile: Profile, at now: Date, trigger: SubscriptionRefreshTrigger) -> Bool {
        let options = profile.subscriptionOptions ?? SubscriptionOptions()
        guard profile.source != nil, options.automatic, !options.useProxy || running else { return false }
        let interval = TimeInterval(profile.updateIntervalMinutes(defaultFrequency: settings.subscriptionUpdateFrequency)) * 60
        return (trigger == .launch || now.timeIntervalSince(profile.updated) >= interval) &&
            now.timeIntervalSince(subscriptionAttempts[profile.id] ?? .distantPast) >= min(interval, 900)
    }

    func refreshSubscriptions(_ id: UUID? = nil) {
        guard canRefreshSubscriptions else { return }
        refreshSubscriptions(settings.profiles.filter { $0.source != nil && (id == nil || $0.id == id) })
    }

    private func refreshSubscriptions(_ profiles: [Profile], trigger: SubscriptionRefreshTrigger = .manual) {
        guard !profiles.isEmpty else { return }
        let ordered = profiles.filter { $0.id != settings.active } + profiles.filter { $0.id == settings.active }
        notice = ""
        isError = false
        subscriptionRefreshError = nil
        subscriptionRefresh = Task { [weak self] in
            guard let self else { return }
            defer {
                subscriptionRefresh = nil
                update?(.state)
            }
            var failures: [String] = []
            for profile in ordered {
                guard !Task.isCancelled else { return }
                if trigger != .manual {
                    let now = Date()
                    guard let current = settings.profiles.first(where: { $0.id == profile.id }),
                          shouldAutomaticallyRefresh(current, at: now, trigger: trigger) else { continue }
                    subscriptionAttempts[profile.id] = now
                }
                do { try await refreshProfile(profile.id) }
                catch {
                    guard !Task.isCancelled else { return }
                    failures.append(String.localizedStringWithFormat(T("%@ — %@"), profile.name, error.localizedDescription))
                }
            }
            if !failures.isEmpty {
                let message = failures.joined(separator: "\n")
                subscriptionRefreshError = message
                addLog("error", message)
            }
        }
        update?(.state)
    }

    func saveOverride(_ item: Override) async throws {
        _ = try Configuration.mapping(item.yaml)
        var next = settings
        if let index = next.overrides.firstIndex(where: { $0.id == item.id }) { next.overrides[index] = item }
        else { next.overrides.append(item) }
        try await commit(next)
    }

    func importOverride(_ url: URL, remote: Bool) async throws {
        let (yaml, _) = try await Self.read(url, remote: remote)
        let name = url.lastPathComponent.isEmpty ? "override.yaml" : url.lastPathComponent
        try await saveOverride(Override(name: name, yaml: yaml))
    }

    func removeOverride(_ id: UUID) async throws {
        var next = settings
        next.overrides.removeAll { $0.id == id }
        for index in next.profiles.indices { next.profiles[index].overrideIDs.removeAll { $0 == id } }
        try await commit(next)
    }

    func moveOverride(_ id: UUID, by offset: Int) async throws {
        var next = settings
        guard let from = next.overrides.firstIndex(where: { $0.id == id }), next.overrides.indices.contains(from + offset) else { return }
        next.overrides.swapAt(from, from + offset)
        try await commit(next)
    }

    func saveBindings(profile: UUID, bindings: [UUID]) async throws {
        var next = settings
        guard let index = next.profiles.firstIndex(where: { $0.id == profile }) else { return }
        next.profiles[index].overrideIDs = bindings
        try await commit(next)
    }

    func selectProxyMode(_ mode: String, onError: (() -> Void)? = nil) {
        guard canChangeProxyMode, busy || settings.mode != mode else { return }
        pendingProxyMode = (mode, onError)
        startPendingRoutingChanges()
    }

    func selectNode(group: String, node: String, onError: (() -> Void)? = nil) {
        guard canSelectProxyNodes, let proxy = proxyGroups[group],
              proxy.type == "Selector" || proxy.isAutomatic,
              proxy.members.contains(node) else { return }
        if !busy, proxy.selected == node { return }
        pendingProxySelections[group] = (node, onError)
        startPendingRoutingChanges()
    }

    private func startPendingRoutingChanges() {
        guard !busy, pendingProxyMode != nil || !pendingProxySelections.isEmpty else { return }
        changingRouting = true
        perform(T("Working…"), publishing: pendingProxyMode == nil ? .proxySelection : .state) {
            defer { self.changingRouting = false }
            var modeError: Error?
            var failures: [String: Error] = [:]
            while true {
                if let selection = self.pendingProxyMode {
                    self.pendingProxyMode = nil
                    do {
                        if self.settings.mode != selection.mode { try await self.setMode(selection.mode) }
                        modeError = nil
                    } catch {
                        if self.pendingProxyMode == nil { selection.onError?() }
                        modeError = error
                    }
                    continue
                }
                guard let (group, selection) = self.pendingProxySelections.first else { break }
                self.pendingProxySelections.removeValue(forKey: group)
                do {
                    try await self.applyProxySelection(group: group, node: selection.node)
                    failures.removeValue(forKey: group)
                } catch {
                    if self.pendingProxySelections[group] == nil { selection.onError?() }
                    failures[group] = error
                }
            }
            if let error = modeError ?? failures.values.first { throw error }
        }
    }

    private func applyProxySelection(group: String, node: String) async throws {
        guard running else { throw AppError(T("Start Mihomo first.")) }
        let path = "/proxies/" + Mihomo.segment(group)
        let previous = proxyGroups[group]?.selected
        guard previous != node else { return }
        try await core.get(path, method: "PUT", body: ["name": node])
        if storesProxySelections, proxyGroups[group]?.type == "Selector" {
            var next = settings
            next.selectedNodes[selectionKey(group)] = node
            do { try store.save(next) }
            catch {
                if let previous { _ = try? await core.get(path, method: "PUT", body: ["name": previous]) }
                await refresh(.proxies, force: true)
                throw error
            }
            settings = next
        }
        proxySelectionRevision += 1
        if group == "GLOBAL" { sessionGlobalSelections[settings.active] = node }
        proxyGroups[group]?.selected = node
    }

    func testProxyGroup(_ group: String) {
        guard canTestProxyGroup(group), let members = proxyGroups[group]?.members else { return }
        let nodes = Set(members).subtracting(testingProxyNodes[group] ?? []).sorted()
        startProxyTest(ProxyTest(group: group, node: nil), nodes: nodes)
    }

    func testProxyNode(_ node: String, in group: String) {
        guard canTestProxyNodes, proxyGroups[group]?.members.contains(node) == true,
              testingProxyNodes[group]?.contains(node) != true else { return }
        startProxyTest(ProxyTest(group: group, node: node), nodes: [node])
    }

    private func startProxyTest(_ test: ProxyTest, nodes: [String]) {
        guard !nodes.isEmpty else { return }
        let group = test.group

        var query = URLComponents()
        let configuredURL = groupTestSettings[group]?.url
        let testURL = configuredURL.flatMap { $0.isEmpty ? nil : $0 } ?? "https://captive.apple.com/hotspot-detect.html"
        query.queryItems = [
            URLQueryItem(name: "url", value: testURL),
            URLQueryItem(name: "timeout", value: "5000")
        ]
        guard let encodedQuery = query.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B") else { return }

        let requests = nodes.map { node in
            let segment = Mihomo.segment(node)
            let path = providerNode(node, in: group).map {
                "/providers/proxies/" + Mihomo.segment($0.provider) + "/" + segment + "/healthcheck"
            } ?? "/proxies/" + segment + "/delay"
            return (node: node, path: path + "?" + encodedQuery)
        }
        testingProxyNodes[group, default: []].formUnion(nodes)
        proxyTestTasks[test] = Task {
            await runProxyTests(requests, for: test, groupDelayQuery: encodedQuery)
        }
        update?(.proxies)
    }

    private func runProxyTests(_ requests: [(node: String, path: String)], for test: ProxyTest,
                               groupDelayQuery: String) async {
        let group = test.group
        let batchSize = 8
        for start in stride(from: 0, to: requests.count, by: batchSize) {
            guard running, !Task.isCancelled else { break }
            let batch = requests[start..<min(start + batchSize, requests.count)]
            await withTaskGroup(of: (String, ProxyLatency).self) { tasks in
                for request in batch {
                    tasks.addTask { [core] in
                        let delay = await core.proxyDelay(at: request.path) ?? 0
                        return (request.node, delay > 0 ? .measured(delay) : .failed)
                    }
                }
                for await (node, result) in tasks where !Task.isCancelled {
                    measuredLatencies[group, default: [:]][node] = result
                    testingProxyNodes[group]?.remove(node)
                }
            }
            guard !Task.isCancelled else { return }
            if start + batchSize < requests.count { update?(.proxies) }
        }
        guard !Task.isCancelled else { return }
        var selectionChanged = false
        if test.node == nil, running, proxyGroups[group]?.isAutomatic == true {
            let groupSegment = Mihomo.segment(group)
            _ = try? await core.get("/proxies/" + groupSegment, method: "DELETE", timeout: 2)
            _ = try? await core.get("/group/" + groupSegment + "/delay?" + groupDelayQuery, timeout: 10)
            guard !Task.isCancelled else { return }
            if let proxy = try? await core.get("/proxies/" + groupSegment, timeout: 2),
               let selected = proxy["now"] as? String,
               proxyGroups[group]?.selected != selected {
                proxyGroups[group]?.selected = selected
                selectionChanged = true
            }
        }
        if testingProxyNodes[group]?.isEmpty == true { testingProxyNodes[group] = nil }
        proxyTestTasks[test] = nil
        if selectionChanged { update?(.proxySelection) }
        update?(.proxies)
    }

    private func cancelProxyTest() {
        for task in proxyTestTasks.values { task.cancel() }
        proxyTestTasks.removeAll()
        testingProxyNodes.removeAll()
    }

    private func selectionKey(_ group: String, for settings: Settings? = nil) -> String {
        ((settings ?? self.settings).active?.uuidString ?? "-") + "/" + group
    }

    private func restoreSelections(keeping current: [String: String]? = nil) async {
        let persistSelections = storesProxySelections
        guard persistSelections || current != nil else { return }
        var changed = false
        for (group, proxy) in proxyGroups {
            guard proxy.type == "Selector",
                  let node = current?[group] ?? (persistSelections ? settings.selectedNodes[selectionKey(group)] : nil),
                  proxy.members.contains(node), proxy.selected != node else { continue }
            if (try? await core.get("/proxies/" + Mihomo.segment(group), method: "PUT", body: ["name": node])) != nil {
                changed = true
            }
        }
        if changed { await refresh(.proxies, force: true) }
    }

    enum GeoDataUpdate {
        case updating, succeeded(Date), failed(String)
    }

    enum CoreUpdate {
        case updating, upToDate(String), succeeded(String), failed(String)
    }

    func setCoreUpdateProxy(_ proxy: CoreUpdateProxy) async throws {
        var next = settings
        next.coreUpdateProxy = proxy == .none ? nil : proxy
        settings = next
        try store.save(next)
        update?(.state)
    }

    func updateCore() async throws {
        coreUpdate = .updating
        update?(.state)
        do {
            let proxy = settings.effectiveCoreUpdateProxy
            let session = try coreUpdateSession(for: proxy)
            defer { session.invalidateAndCancel() }
            #if arch(arm64)
            let arch = "arm64"
            #elseif arch(x86_64)
            let arch = "amd64"
            #else
            throw AppError(T("Unsupported macOS CPU architecture."))
            #endif
            let release = try await fetchLatestMihomoRelease(arch: arch, mirror: proxy.mirrorBaseURL, session: session)
            let currentVersion: String
            if !version.isEmpty {
                currentVersion = version
            } else {
                currentVersion = (try? await Self.readBinaryVersion(core.executable)) ?? ""
            }
            if currentVersion == release.tag {
                coreUpdate = .upToDate(release.tag)
                return
            }
            let assetName = "mihomo-darwin-\(arch)-\(release.tag).gz"
            let rawDownloadURL = "https://github.com/MetaCubeX/mihomo/releases/download/\(release.tag)/\(assetName)"
            let downloadURLString = (proxy.mirrorBaseURL ?? "") + rawDownloadURL
            guard let downloadURL = URL(string: downloadURLString) else {
                throw AppError(T("Invalid Mihomo download URL."))
            }
            var request = URLRequest(url: downloadURL)
            request.timeoutInterval = 180
            request.setValue("clash-min/1.0", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), !data.isEmpty else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                throw AppError(String.localizedStringWithFormat(T("Failed to download Mihomo (%lld)."), Int64(code)))
            }
            if let expectedDigest = release.sha256 {
                let actualDigest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                guard actualDigest.caseInsensitiveCompare(expectedDigest) == .orderedSame else {
                    throw AppError(T("Downloaded Mihomo checksum verification failed."))
                }
            }
            let managed = store.directory.appendingPathComponent("mihomo")
            let activeConfig = file(named: "active.yaml")
            let activeConfigPath = FileManager.default.fileExists(atPath: activeConfig.path) ? activeConfig : nil
            let coreDir = core.directory
            try await Task.detached {
                try Self.stageAndInstallMihomo(archiveData: data, expectedTag: release.tag,
                                               coreDirectory: coreDir, activeConfig: activeConfigPath,
                                               destination: managed)
            }.value
            let wasRunning = running
            core.executable = managed
            core.revokeNetworkAuthorization()
            if wasRunning {
                try await restart()
            } else {
                version = release.tag
            }
            coreUpdate = .succeeded(release.tag)
        } catch {
            coreUpdate = .failed(error.localizedDescription)
            throw error
        }
    }

    private func coreUpdateSession(for proxy: CoreUpdateProxy) throws -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 180
        switch proxy {
        case .localProxy:
            guard running else {
                throw AppError(T("Start the core before updating through the active proxy."))
            }
            let options = kernelOptions
            if options.mixedPort != 0 {
                let port = options.mixedPort ?? core.mixedPort
                config.connectionProxyDictionary = [
                    kCFNetworkProxiesHTTPEnable as String: 1,
                    kCFNetworkProxiesHTTPProxy as String: "127.0.0.1",
                    kCFNetworkProxiesHTTPPort as String: port,
                    kCFNetworkProxiesHTTPSEnable as String: 1,
                    kCFNetworkProxiesHTTPSProxy as String: "127.0.0.1",
                    kCFNetworkProxiesHTTPSPort as String: port
                ]
            } else if options.httpPort != 0 {
                let port = options.httpPort
                config.connectionProxyDictionary = [
                    kCFNetworkProxiesHTTPEnable as String: 1,
                    kCFNetworkProxiesHTTPProxy as String: "127.0.0.1",
                    kCFNetworkProxiesHTTPPort as String: port,
                    kCFNetworkProxiesHTTPSEnable as String: 1,
                    kCFNetworkProxiesHTTPSProxy as String: "127.0.0.1",
                    kCFNetworkProxiesHTTPSPort as String: port
                ]
            } else if options.socksPort != 0 {
                let port = options.socksPort
                config.connectionProxyDictionary = [
                    kCFNetworkProxiesSOCKSEnable as String: 1,
                    kCFNetworkProxiesSOCKSProxy as String: "127.0.0.1",
                    kCFNetworkProxiesSOCKSPort as String: port
                ]
            } else {
                throw AppError(T("Enable a proxy port before updating through the active proxy."))
            }
        default:
            config.connectionProxyDictionary = [:]
        }
        return URLSession(configuration: config)
    }

    private func fetchLatestMihomoRelease(arch: String, mirror: String?,
                                          session: URLSession) async throws -> (tag: String, sha256: String?) {
        let prefix = mirror ?? ""
        let apiURL = URL(string: prefix + "https://api.github.com/repos/MetaCubeX/mihomo/releases/latest")
        let webURL = URL(string: prefix + "https://github.com/MetaCubeX/mihomo/releases/latest")

        func tryWebRelease() async -> String? {
            guard let webURL else { return nil }
            var req = URLRequest(url: webURL)
            req.httpMethod = "HEAD"
            req.timeoutInterval = 20
            req.setValue("clash-min/1.0", forHTTPHeaderField: "User-Agent")
            guard let (_, resp) = try? await session.data(for: req),
                  let finalURL = (resp as? HTTPURLResponse)?.url else { return nil }
            let tag = finalURL.lastPathComponent
            return Self.isValidReleaseTag(tag) ? tag : nil
        }

        func tryAPIRelease() async -> (String, String?)? {
            guard let apiURL else { return nil }
            var req = URLRequest(url: apiURL)
            req.timeoutInterval = 20
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.setValue("clash-min/1.0", forHTTPHeaderField: "User-Agent")
            guard let (data, resp) = try? await session.data(for: req),
                  let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String, Self.isValidReleaseTag(tag) else { return nil }
            let expectedAsset = "mihomo-darwin-\(arch)-\(tag).gz"
            var sha256: String?
            if let assets = json["assets"] as? [[String: Any]],
               let asset = assets.first(where: { ($0["name"] as? String) == expectedAsset }),
               let rawDigest = asset["digest"] as? String,
               rawDigest.hasPrefix("sha256:") {
                sha256 = String(rawDigest.dropFirst("sha256:".count))
            }
            return (tag, sha256)
        }

        if mirror != nil {
            if let api = await tryAPIRelease() { return api }
            if let web = await tryWebRelease() { return (web, nil) }
        } else {
            if let web = await tryWebRelease() { return (web, nil) }
            if let api = await tryAPIRelease() { return api }
        }
        throw AppError(T("Could not check the latest Mihomo version."))
    }

    nonisolated private static func isValidReleaseTag(_ tag: String) -> Bool {
        tag.range(of: "^v[0-9]+\\.[0-9]+\\.[0-9]+$", options: .regularExpression) != nil
    }

    private static func readBinaryVersion(_ binary: URL) async throws -> String {
        try await Task.detached {
            let process = Process()
            process.executableURL = binary
            process.arguments = ["-v"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return "" }
            let text = String(decoding: data, as: UTF8.self)
            for token in text.split(whereSeparator: \.isWhitespace) {
                let value = String(token)
                if isValidReleaseTag(value) { return value }
            }
            return ""
        }.value
    }

    nonisolated private static func stageAndInstallMihomo(archiveData: Data, expectedTag: String,
                                                          coreDirectory: URL, activeConfig: URL?,
                                                          destination: URL) throws {
        let fileManager = FileManager.default
        let stagingDir = destination.deletingLastPathComponent()
            .appendingPathComponent(".mihomo-update-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: stagingDir) }

        let archiveURL = stagingDir.appendingPathComponent("mihomo.gz")
        let binaryURL = stagingDir.appendingPathComponent("mihomo")
        try archiveData.write(to: archiveURL, options: .atomic)

        try runTool("/usr/bin/gzip", arguments: ["-dc", archiveURL.path], outputFile: binaryURL)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binaryURL.path)
        try runTool("/usr/bin/codesign", arguments: ["--force", "--sign", "-", binaryURL.path])

        let versionOutput = try runTool(binaryURL.path, arguments: ["-v"])
        guard versionOutput.contains("Mihomo"), versionOutput.contains(expectedTag) else {
            throw AppError(T("Downloaded binary is not the expected Mihomo release."))
        }
        if let activeConfig {
            _ = try runTool(binaryURL.path, arguments: ["-t", "-d", coreDirectory.path, "-f", activeConfig.path])
        }

        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: binaryURL)
        } else {
            try fileManager.moveItem(at: binaryURL, to: destination)
        }
    }

    @discardableResult
    nonisolated private static func runTool(_ path: String, arguments: [String], outputFile: URL? = nil) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        if let outputFile {
            FileManager.default.createFile(atPath: outputFile.path, contents: nil, attributes: [.posixPermissions: 0o755])
            process.standardOutput = try FileHandle(forWritingTo: outputFile)
            process.standardError = pipe
        } else {
            process.standardOutput = pipe
            process.standardError = pipe
        }
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if outputFile != nil { try? (process.standardOutput as? FileHandle)?.close() }
        let output = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            let detail = output.trimmingCharacters(in: .whitespacesAndNewlines)
            throw AppError(detail.isEmpty ? T("Failed to verify the downloaded Mihomo binary.") : String(detail.suffix(800)))
        }
        return output
    }

    func updateGeoData(using options: GeoDataOptions) async throws {
        geoDataUpdate = .updating
        update?(.state)
        do {
            if options != geoDataOptions {
                var next = settings
                next.geoDataOptions = options
                try await commit(next)
            }
            try await core.get("/configs/geo", method: "POST", timeout: 180)
            geoDataUpdate = .succeeded(Date())
        } catch {
            geoDataUpdate = .failed(error.localizedDescription)
            throw error
        }
    }

    func show(_ page: Page?, mini: Bool = false) {
        visiblePage = page
        miniWindowVisible = mini
        if page == nil {
            windowMinimized = false
            discardPageData()
        }
        refreshTelemetry()
        pageGeneration += 1
        let generation = pageGeneration
        polling?.cancel()
        polling = nil
        guard let page else { return }
        let samplesConnections = page == .connections || page == .network
        let samplesRules = page == .rules
        let samplesProxySelection = page == .proxies
        polling = Task {
            await refresh(page, force: samplesConnections || samplesRules)
            while !Task.isCancelled && (samplesConnections || samplesRules || samplesProxySelection) {
                try? await Task.sleep(for: samplesConnections ? .milliseconds(1_500) : .seconds(2))
                guard !Task.isCancelled, generation == pageGeneration else { return }
                if samplesProxySelection {
                    await refreshCurrentAutomaticProxies()
                } else if !samplesRules || (!busy && rulePageVisible) {
                    await refresh(page, force: true)
                }
            }
        }
    }

    private func refreshCurrentAutomaticProxies() async {
        guard running, !busy, !windowMinimized, settings.mode != "direct" else { return }
        let generation = refreshGeneration
        let revision = proxySelectionRevision
        let names = currentProxyPath.filter { proxyGroups[$0]?.isAutomatic == true }
        var selections: [String: String] = [:]
        for name in names {
            if let proxy = try? await core.get("/proxies/" + Mihomo.segment(name), timeout: 2),
               let selected = proxy["now"] as? String {
                selections[name] = selected
            }
            guard !Task.isCancelled, !busy, generation == refreshGeneration,
                  revision == proxySelectionRevision else { return }
        }
        var changed = false
        for (name, selected) in selections where proxyGroups[name]?.selected != selected {
            proxyGroups[name]?.selected = selected
            changed = true
        }
        if changed { update?(.proxySelection) }
    }

    private func discardPageData() {
        rules.removeAll()
        nodeDetails.removeAll()
        providerNodes.removeAll()
        loaded.remove(.rules)
        loaded.remove(.proxies)
    }

    private func readRules() async throws -> [[String: Any]] {
        guard let response = try await core.get("/rules")["rules"] as? [[String: Any]] else {
            throw AppError(T("Mihomo returned an invalid rule list."))
        }
        return response
    }

    func setRuleEnabled(_ id: RoutingRule.ID, enabled: Bool) async throws {
        guard running, rules.contains(where: { $0.id == id && $0.statistics != nil }) else {
            throw AppError(T("This rule is no longer available. Refresh the rule list and try again."))
        }
        ruleRequest += 1
        let request = ruleRequest
        let generation = refreshGeneration
        try await core.get("/rules/disable", method: "PATCH", body: [String(id.index): !enabled])
        let updated = try await readRules().compactMap(RoutingRule.init)
        if visiblePage == .rules, generation == refreshGeneration, request == ruleRequest {
            rules = updated
        }
        guard updated.first(where: { $0.id == id })?.statistics?.enabled == enabled else {
            throw AppError(T("Mihomo did not confirm the rule change."))
        }
    }

    func refresh(_ page: Page, force: Bool = false) async {
        guard running, force || !loaded.contains(page) else { return }
        let generation = refreshGeneration
        do {
            switch page {
            case .proxies:
                let selectionRevision = proxySelectionRevision
                let value = try await core.get("/proxies")["proxies"] as? [String: [String: Any]] ?? [:]
                guard !Task.isCancelled, generation == refreshGeneration else { return }
                var groups = value.compactMapValues(ProxyGroupSummary.init)
                let names = Set(value.keys)
                let detailsPage = pageGeneration
                if visiblePage == .proxies {
                    let missing = Set(groups.values.flatMap(\.members)).subtracting(names)
                    var providers: [String: [ProviderNode]] = [:]
                    if !missing.isEmpty,
                       let providerData = try? await core.get("/providers/proxies")["providers"] as? [String: [String: Any]] {
                        for provider in providerData.keys.sorted() {
                            for proxy in providerData[provider]?["proxies"] as? [[String: Any]] ?? [] {
                                guard let name = proxy["name"] as? String, missing.contains(name) else { continue }
                                providers[name, default: []].append(ProviderNode(provider: provider, details: ProxyNodeDetails(proxy)))
                            }
                        }
                    }
                    guard !Task.isCancelled, generation == refreshGeneration else { return }
                    if pageGeneration == detailsPage {
                        nodeDetails = value.mapValues { ProxyNodeDetails($0) }
                        providerNodes = providers
                        loaded.insert(page)
                    }
                }
                // The list response can predate a selection confirmed while details were loading.
                if selectionRevision != proxySelectionRevision {
                    for (name, group) in proxyGroups where group.type == "Selector" {
                        if groups[name]?.type == "Selector" { groups[name]?.selected = group.selected }
                    }
                }
                proxyGroups = groups
                proxyNames = names
                update?(.state)
                return
            case .rules:
                ruleRequest += 1
                let request = ruleRequest
                let value = try await readRules()
                guard !Task.isCancelled, generation == refreshGeneration, request == ruleRequest else { return }
                let oldCount = ruleCount
                if visiblePage == .rules {
                    rules = value.compactMap(RoutingRule.init)
                    ruleCount = rules.count
                    loaded.insert(page)
                } else {
                    ruleCount = value.count
                }
                update?(oldCount != ruleCount ? .state : .rules)
                return
            case .connections, .network:
                connectionRequest += 1
                let request = connectionRequest
                let value = try await core.get("/connections")
                guard !Task.isCancelled, generation == refreshGeneration, request > appliedConnectionRequest else { return }
                appliedConnectionRequest = request
                connectionActivity.sample(value, at: ProcessInfo.processInfo.systemUptime)
                do { try usage.observeConnections(connectionActivity.active) }
                catch { addLog("error", T("Could not save usage history.") + " " + error.localizedDescription) }
                update?(.connections)
                return
            default: return
            }
        } catch {
            guard !Task.isCancelled else { return }
            addLog("error", error.localizedDescription)
        }
    }

    func disconnect(_ ids: [String]?) async throws {
        do {
            if let ids {
                for id in ids {
                    do { try await core.get("/connections/\(Mihomo.segment(id))", method: "DELETE") }
                    catch let error as HTTPError where error.code == 404 { continue }
                }
            } else {
                try await core.get("/connections", method: "DELETE")
            }
        } catch {
            await refresh(.connections, force: true)
            throw error
        }
        await refresh(.connections, force: true)
    }

    func clearConnectionHistory(_ ids: Set<String>?) {
        connectionActivity.clearHistory(ids: ids)
        update?(.connections)
    }

    func setStatusMenuOpen(_ open: Bool) {
        statusMenuOpen = open
        refreshTelemetry()
    }

    func setWindowMinimized(_ minimized: Bool) {
        windowMinimized = minimized
        refreshTelemetry()
    }

    func setUsageRecording(_ enabled: Bool) throws {
        try usage.setRecording(enabled)
        refreshTelemetry()
    }

    private func startStreams() {
        stopStreams()
        usage.beginCoreSession()
        logStream = maintainStream("/logs?level=debug") { model, message in
            model.addLog(message["type"] as? String ?? "info", message["payload"] as? String ?? "")
        }
        refreshTelemetry()
    }

    private func refreshTelemetry() {
        guard logStream != nil, running else { return }
        let showsWindow = (visiblePage != nil || miniWindowVisible) && !windowMinimized
        if showsWindow || statusMenuOpen || usage.recording {
            if trafficStream == nil {
                trafficStream = maintainStream("/traffic") { model, message in
                    model.up = message["up"] as? Int64 ?? 0
                    model.down = message["down"] as? Int64 ?? 0
                    if let upload = message["upTotal"] as? Int64, let download = message["downTotal"] as? Int64 {
                        do { try model.usage.observe(TrafficVolume(upload: upload, download: download)) }
                        catch { model.addLog("error", T("Could not save usage history.") + " " + error.localizedDescription) }
                    }
                    model.update?(.traffic)
                }
            }
        } else if let trafficStream {
            trafficStream.cancel()
            self.trafficStream = nil
            up = 0
            down = 0
            usage.resetTrafficBaseline()
        }

        if showsWindow && visiblePage == .kernel {
            if memoryStream == nil {
                memoryStream = maintainStream("/memory") { model, message in
                    let memory = message["inuse"] as? Int64 ?? 0
                    guard model.memory != memory else { return }
                    model.memory = memory
                    model.update?(.memory)
                }
            }
        } else {
            memoryStream?.cancel()
            memoryStream = nil
            memory = 0
        }

        if usage.recording {
            if usageSampling == nil {
                usageSampling = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(3))
                        guard !Task.isCancelled, let self else { return }
                        if !self.busy, self.visiblePage != .connections, self.visiblePage != .network {
                            await self.refresh(.connections, force: true)
                        }
                    }
                }
            }
        } else {
            usageSampling?.cancel()
            usageSampling = nil
        }
    }

    private func maintainStream(_ path: String, accept: @escaping (AppModel, [String: Any]) -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled, let self, self.running {
                let stream = self.core.subscribe(path) { [weak self] payload in
                    if !Task.isCancelled, let self { accept(self, payload) }
                }
                await withTaskCancellationHandler {
                    await stream.value
                } onCancel: { stream.cancel() }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private func stopStreams() {
        logStream?.cancel()
        trafficStream?.cancel()
        memoryStream?.cancel()
        usageSampling?.cancel()
        logStream = nil
        trafficStream = nil
        memoryStream = nil
        usageSampling = nil
        memory = 0
    }

    func shutdown() throws {
        try systemProxy.restore()
        try? usage.flush()
        physicalDNSObserver.stop()
        physicalDNSRefresh?.cancel()
        stopStreams()
        polling?.cancel()
        cancelProxyTest()
        subscriptionRefresh?.cancel()
        subscriptionTimer?.cancel()
        core.stopNow()
    }

    static func read(_ url: URL, remote: Bool) async throws -> (String, SubscriptionUsage?) {
        let limit = 16 * 1024 * 1024
        let data: Data
        var usage: SubscriptionUsage?
        if remote {
            guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil else {
                throw AppError(T("Enter an HTTP or HTTPS URL."))
            }
            var request = URLRequest(url: url, timeoutInterval: 20)
            request.setValue("clash-min/1.0 (mihomo)", forHTTPHeaderField: "User-Agent")
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                throw HTTPError(code: (response as? HTTPURLResponse)?.statusCode ?? 500)
            }
            usage = SubscriptionUsage(http.value(forHTTPHeaderField: "subscription-userinfo"))
            var contents = Data()
            for try await byte in bytes {
                guard contents.count < limit else { throw AppError(T("The configuration exceeds 16 MB.")) }
                contents.append(byte)
            }
            data = contents
        } else {
            data = try await Task.detached {
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= limit else { throw AppError(T("The configuration exceeds 16 MB.")) }
                return try Data(contentsOf: url)
            }.value
        }
        guard data.count <= limit, let yaml = String(data: data, encoding: .utf8) else {
            throw AppError(T("The configuration must be UTF-8 YAML under 16 MB."))
        }
        _ = try Configuration.mapping(yaml)
        return (yaml, usage)
    }
}
