import Foundation
import CryptoKit
import Yams

enum AppLanguage: String, CaseIterable {
    case system, simplifiedChinese = "zh-Hans", english = "en"

    private static let preferenceKey = "clashMinInterfaceLanguage"
    private static let chineseBundle = localizedBundle("zh-Hans")
    private static let englishBundle = localizedBundle("en")

    static var preference: AppLanguage {
        get { UserDefaults.standard.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .system }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: preferenceKey) }
    }

    static var bundle: Bundle {
        switch preference {
        case .system: return .main
        case .simplifiedChinese: return chineseBundle ?? .main
        case .english: return englishBundle ?? .main
        }
    }

    static var chinese: Bool {
        if preference != .system { return preference == .simplifiedChinese }
        let language = Bundle.main.preferredLocalizations.first
        return (language == nil || language == "en" && Bundle.main.bundleIdentifier == nil
                ? Locale.preferredLanguages.first : language)?.hasPrefix("zh") == true
    }

    static var formattingLocale: Locale {
        guard preference != .system else { return .current }
        var components = Locale.Components(locale: .current)
        components.languageComponents.languageCode = Locale.LanguageCode(chinese ? "zh" : "en")
        components.languageComponents.script = chinese ? Locale.Script("Hans") : nil
        return Locale(components: components)
    }

    private static func localizedBundle(_ language: String) -> Bundle? {
        Bundle.main.url(forResource: language, withExtension: "lproj").flatMap(Bundle.init(url:))
    }
}

func L(_ zh: String, _ en: String) -> String { AppLanguage.chinese ? zh : en }

func T(_ key: String) -> String { AppLanguage.bundle.localizedString(forKey: key, value: key, table: nil) }

struct AppError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct SubscriptionUsage: Codable {
    var used: Int64
    var total: Int64?
    var expires: Date?

    static func formatBytes(_ bytes: Int64, locale: Locale = AppLanguage.formattingLocale) -> String {
        let units = ["B", "KB", "MB", "GB", "TB", "PB", "EB"]
        var size = Double(max(0, bytes))
        var unit = 0
        while size >= 1024 && unit < units.count - 1 {
            size /= 1024
            unit += 1
        }
        return size.formatted(.number.precision(.fractionLength(0...(unit == 0 ? 0 : 2))).locale(locale)) + " " + units[unit]
    }

    init?(_ header: String?) {
        guard let header else { return nil }
        var fields: [String: Int64] = [:]
        for item in header.split(separator: ";") {
            let pair = item.split(separator: "=", maxSplits: 1)
            if pair.count == 2, let number = Int64(pair[1].trimmingCharacters(in: .whitespaces)), number >= 0 {
                fields[pair[0].trimmingCharacters(in: .whitespaces).lowercased()] = number
            }
        }
        guard !fields.isEmpty else { return nil }
        let (sum, overflow) = (fields["upload"] ?? 0).addingReportingOverflow(fields["download"] ?? 0)
        used = overflow ? .max : sum
        total = fields["total"].flatMap { $0 > 0 ? $0 : nil }
        expires = fields["expire"].flatMap { $0 > 0 ? Date(timeIntervalSince1970: Double($0)) : nil }
    }
}

struct Profile: Codable, Identifiable {
    var id = UUID()
    var name: String
    var source: URL?
    var yaml: String
    var updated = Date()
    var usage: SubscriptionUsage?
    var ruleYAML: String?
    var overrideIDs: [UUID] = []
    var subscriptionOptions: SubscriptionOptions?
    var subscriptionHomepage: URL?
    var advertisedUpdateMinutes: Int?
    var tunnels: [ProfileTunnel]?

    var homepage: URL? { subscriptionOptions?.homepage ?? subscriptionHomepage }
    func updateIntervalMinutes(defaultFrequency: SubscriptionUpdateFrequency? = nil) -> Int {
        let options = subscriptionOptions ?? SubscriptionOptions()
        if options.fixedInterval { return max(1, options.intervalMinutes) }
        return max(1, defaultFrequency?.rawValue ?? advertisedUpdateMinutes ?? options.intervalMinutes)
    }
}

enum SubscriptionUpdateFrequency: Int, Codable, CaseIterable {
    case hourly = 60
    case everySixHours = 360
    case everyTwelveHours = 720
    case daily = 1440
    case weekly = 10080
}

enum OverrideAccessScope: String, Codable, CaseIterable {
    case both, systemProxy, tun

    var title: String {
        switch self {
        case .both: return T("All")
        case .systemProxy: return T("System Proxy")
        case .tun: return T("TUN")
        }
    }
}

struct Override: Codable, Identifiable {
    var id = UUID()
    var name: String
    var yaml: String
    var global = false
    var accessScope: OverrideAccessScope?
}

enum CoreUpdateProxy: String, Codable, CaseIterable {
    case none
    case localProxy
    case ghProxyCom
    case ghProxyOrg
    case ghProxyNet
    case ghFastTop

    var title: String {
        switch self {
        case .none: return T("No Proxy")
        case .localProxy: return T("Use Active Proxy")
        case .ghProxyCom: return "gh-proxy.com"
        case .ghProxyOrg: return "gh-proxy.org"
        case .ghProxyNet: return "ghproxy.net"
        case .ghFastTop: return "ghfast.top"
        }
    }

    var mirrorBaseURL: String? {
        switch self {
        case .none, .localProxy: return nil
        case .ghProxyCom: return "https://gh-proxy.com/"
        case .ghProxyOrg: return "https://gh-proxy.org/"
        case .ghProxyNet: return "https://ghproxy.net/"
        case .ghFastTop: return "https://ghfast.top/"
        }
    }
}

struct Settings: Codable {
    var profiles: [Profile] = []
    var active: UUID?
    var overrides: [Override] = []
    var dns = false
    var sniff = false
    var mode = "rule"
    var selectedNodes: [String: String] = [:]
    var systemProxyOptions: SystemProxyOptions?
    var tunnelOptions: TunnelOptions?
    var restoreTUNOnLaunch: Bool?
    var kernelOptions: KernelOptions?
    var geoDataOptions: GeoDataOptions?
    var dnsOptions: DNSOptions?
    var snifferOptions: SnifferOptions?
    var confirmedProfileDNS: String?
    var showStatusMenu: Bool?
    var automaticSubscriptionUpdates: Bool? // Preserve the previously saved switch value.
    var subscriptionUpdateFrequency: SubscriptionUpdateFrequency?
    var useSystemDNSInDirectMode: Bool?
    var coreUpdateProxy: CoreUpdateProxy?

    var effectiveCoreUpdateProxy: CoreUpdateProxy { coreUpdateProxy ?? .none }

    var updatesSubscriptionsOnLaunch: Bool {
        get { automaticSubscriptionUpdates == true }
        set { automaticSubscriptionUpdates = newValue }
    }

    var current: Profile? { profiles.first { $0.id == active } }
    func effectiveOverrides(tun: Bool, systemProxy: Bool) -> [Override] {
        guard let profile = current else { return [] }
        let order = overrides.filter(\.global).map(\.id) + profile.overrideIDs
        var seen = Set<UUID>()
        return order.compactMap { id in
            guard seen.insert(id).inserted, let item = overrides.first(where: { $0.id == id }) else { return nil }
            switch item.accessScope ?? .both {
            case .both: return item
            case .systemProxy: return systemProxy && !tun ? item : nil
            case .tun: return tun ? item : nil
            }
        }
    }
    var usesSystemDNS: Bool { mode == "direct" && useSystemDNSInDirectMode == true }
    var tunnelSetsSystemDNS: Bool { !usesSystemDNS && tunnelOptions?.configuresSystemDNS == true }

    mutating func migrateProfileRuleOverrides() -> Bool {
        var migrated = false
        for index in profiles.indices {
            guard let yaml = profiles[index].ruleYAML, (try? Configuration.ruleList(yaml)) != nil else { continue }
            let override = Override(name: profiles[index].name + " · " + T("Rules"), yaml: yaml)
            overrides.append(override)
            profiles[index].overrideIDs.append(override.id)
            profiles[index].ruleYAML = nil
            migrated = true
        }
        return migrated
    }
}

struct ConfigurationStore {
    let directory: URL
    var database: URL { directory.appendingPathComponent("profiles.json") }

    func prepare() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    func load() throws -> Settings {
        guard FileManager.default.fileExists(atPath: database.path) else { return Settings() }
        return try JSONDecoder().decode(Settings.self, from: Data(contentsOf: database))
    }

    func save(_ settings: Settings) throws {
        let data = try JSONEncoder().encode(settings)
        try data.write(to: database, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: database.path)
    }
}

enum Configuration {
    typealias Mapping = [String: Any]

    static func mapping(_ yaml: String) throws -> Mapping {
        guard let map = try Yams.load(yaml: yaml) as? Mapping else {
            throw AppError(T("The YAML document must contain a top-level mapping."))
        }
        return map
    }

    static func ruleList(_ yaml: String) throws -> [String] {
        let map = try mapping(yaml)
        guard map.count == 1, let rules = map["rules"] as? [String] else {
            throw AppError(T("Enter YAML containing a rules list."))
        }
        return rules
    }

    static func merge(_ base: Mapping, _ patch: Mapping) -> Mapping {
        var result = base
        for rawKey in patch.keys.sorted() {
            guard let value = patch[rawKey] else { continue }
            // Mihomo uses `+.` as part of a domain wildcard, including in nameserver-policy keys.
            let prefix = rawKey.hasPrefix("+") && !rawKey.hasPrefix("+.")
            let suffix = rawKey.hasSuffix("+")
            let replace = rawKey.hasSuffix("!")
            var key = rawKey
            if prefix { key.removeFirst() }
            if (suffix || replace), !key.isEmpty { key.removeLast() }
            if key.hasPrefix("<"), key.hasSuffix(">"), key.count > 2 {
                key = String(key.dropFirst().dropLast())
            }
            if (prefix || suffix), let list = value as? [Any] {
                let old = result[key] as? [Any] ?? []
                result[key] = prefix ? list + old : old + list
            } else if !replace, let object = value as? Mapping {
                result[key] = merge(result[key] as? Mapping ?? [:], object)
            } else {
                result[key] = value
            }
        }
        return result
    }

    static func runtime(_ settings: Settings, apiPort: Int, mixedPort: Int, secret: String,
                        tun: Bool, systemProxy: Bool = false) throws -> String {
        var map: Mapping = ["rules": ["MATCH,DIRECT"]]
        if let profile = settings.current {
            map = try mapping(profile.yaml)
            for item in settings.effectiveOverrides(tun: tun, systemProxy: systemProxy) {
                map = try merge(map, mapping(item.yaml))
            }
            if let rules = profile.ruleYAML { map["rules"] = try ruleList(rules) }
            if let tunnels = profile.tunnels {
                for tunnel in tunnels { try tunnel.validate() }
                map["tunnels"] = tunnels.map(\.yaml)
            }
        }
        if settings.dns && !requiresDNSProtection(settings) {
            let inherited = map["dns"] as? Mapping ?? [:]
            if let dns = settings.dnsOptions {
                map["dns"] = try dns.configuration(inherited: inherited)
                if let advanced = dns.advanced, advanced.useHosts {
                    map["hosts"] = DNSOptions.Advanced.yamlMap(advanced.hosts)
                }
            } else {
                map["dns"] = merge(inherited, ["enable": true, "nameserver": ["https://1.1.1.1/dns-query"]])
            }
        } else {
            _ = try settings.dnsOptions?.configuration()
        }
        if settings.sniff {
            let inherited = map["sniffer"] as? Mapping ?? [:]
            if let options = settings.snifferOptions {
                map["sniffer"] = try options.configuration(inherited: inherited)
            } else {
                let sniffer: Mapping = ["enable": true, "sniff": ["HTTP": ["ports": [80, "8080-8880"]], "TLS": ["ports": [443, 8443]], "QUIC": ["ports": [443, 8443]]]]
                map["sniffer"] = merge(inherited, sniffer)
            }
        } else if let options = settings.snifferOptions {
            _ = try options.configuration(inherited: [:])
        }
        var tunConfig = map["tun"] as? Mapping ?? [:]
        if let options = settings.tunnelOptions {
            try options.validate()
            tunConfig.merge(options.configuration) { _, edited in edited }
            tunConfig["dns-mode"] = settings.tunnelSetsSystemDNS
                ? (options.dnsMode == .disabled ? TunnelOptions.DNSMode.native.rawValue : options.dnsMode.rawValue)
                : TunnelOptions.DNSMode.disabled.rawValue
            if tun, settings.tunnelSetsSystemDNS {
                map["dns"] = merge(map["dns"] as? Mapping ?? [:], ["enable": true])
            }
        } else {
            if tunConfig["auto-route"] == nil { tunConfig["auto-route"] = true }
            if tunConfig["auto-detect-interface"] == nil { tunConfig["auto-detect-interface"] = true }
        }
        if settings.usesSystemDNS {
            map["dns"] = merge(map["dns"] as? Mapping ?? [:], ["enable": false])
            tunConfig["dns-mode"] = TunnelOptions.DNSMode.disabled.rawValue
            tunConfig["dns-hijack"] = [String]()
        } else if settings.mode == "direct", let dns = map["dns"] as? Mapping {
            map["dns"] = directDNSConfiguration(dns)
        }
        tunConfig["enable"] = tun
        map["tun"] = tunConfig
        for key in ["external-controller-unix", "external-controller-pipe", "external-controller-tls", "external-controller-cors", "external-doh-server", "external-ui", "external-ui-url", "external-ui-name", "listeners"] {
            map.removeValue(forKey: key)
        }
        if let geo = settings.geoDataOptions { map = merge(map, try geo.configuration()) }
        let kernel = settings.kernelOptions ?? KernelOptions()
        let ports = try kernel.listeners(defaultMixed: mixedPort, apiPort: apiPort)
        for (key, port) in ports { map[key] = port }
        map["tproxy-port"] = 0
        map["external-controller"] = "127.0.0.1:\(apiPort)"
        map["secret"] = secret
        if map["find-process-mode"] == nil { map["find-process-mode"] = "always" }
        map["allow-lan"] = kernel.allowLAN
        map["bind-address"] = kernel.allowLAN ? "*" : "127.0.0.1"
        if settings.kernelOptions != nil {
            map["ipv6"] = kernel.ipv6
            map["lan-allowed-ips"] = kernel.allowedNetworks
            map["lan-disallowed-ips"] = kernel.blockedNetworks
        }
        kernel.applyBehavior(to: &map)
        map["mode"] = settings.mode
        return try Yams.dump(object: map, allowUnicode: true, sortKeys: true)
    }

    private static func directDNSConfiguration(_ inherited: Mapping) -> Mapping {
        func directServer(_ value: String) -> String {
            let parts = value.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { return value }
            // Mihomo treats bare fragment components as a forced outbound.
            let options = parts[1].split(separator: "&").filter { $0.contains("=") }
            return options.isEmpty ? String(parts[0]) : parts[0] + "#" + options.joined(separator: "&")
        }

        func directServers(_ value: Any) -> Any {
            if let list = value as? [String] { return list.map(directServer) }
            if let server = value as? String { return directServer(server) }
            return value
        }

        var dns = inherited
        dns["respect-rules"] = false
        for key in ["default-nameserver", "nameserver", "fallback", "direct-nameserver", "proxy-server-nameserver"] {
            if let servers = dns[key] { dns[key] = directServers(servers) }
        }
        for key in ["nameserver-policy", "proxy-server-nameserver-policy"] {
            if let policies = dns[key] as? Mapping { dns[key] = policies.mapValues(directServers) }
        }
        return dns
    }

    static func applyingPhysicalDNS(to yaml: String, upstreams: () -> [String]) throws -> String {
        var config = try mapping(yaml)
        guard let tun = config["tun"] as? Mapping, tun["enable"] as? Bool == true,
              let mode = tun["dns-mode"] as? String, mode == "native" || mode == "hijack",
              var dns = config["dns"] as? Mapping, dns["enable"] as? Bool == true else { return yaml }

        var replacement: [String]?
        var changed = false
        func replace(_ value: Any, bootstrap: Bool = false) -> Any {
            guard let values = value as? [String] ?? (value as? String).map({ [$0] }),
                  values.contains(where: { $0 == "system" || $0 == "system://" }) else { return value }
            if replacement == nil {
                let physical = upstreams()
                replacement = physical.isEmpty ? ["rcode://server_failure"] : physical
            }
            guard let replacement else { return value }
            // Mihomo accepts only literal IP endpoints and system in default-nameserver.
            let servers = bootstrap ? replacement.filter { $0.hasPrefix("udp://") && !$0.contains("%25") } : replacement
            guard !servers.isEmpty else { return value }
            changed = true
            let merged = values.flatMap { $0 == "system" || $0 == "system://" ? servers : [$0] }
            if value is String, merged.count == 1 { return merged[0] }
            return merged
        }

        for key in ["default-nameserver", "nameserver", "fallback", "direct-nameserver", "proxy-server-nameserver"] {
            if let value = dns[key] { dns[key] = replace(value, bootstrap: key == "default-nameserver") }
        }
        for key in ["nameserver-policy", "proxy-server-nameserver-policy"] {
            if let policy = dns[key] as? Mapping { dns[key] = policy.mapValues { replace($0) } }
        }
        guard changed else { return yaml }
        config["dns"] = dns
        return try Yams.dump(object: config, allowUnicode: true, sortKeys: true)
    }

    static func differOnlyInTUNEnable(_ previous: Mapping, _ candidate: Mapping) -> Bool {
        var normalized = previous
        guard var previousTUN = previous["tun"] as? Mapping,
              let candidateTUN = candidate["tun"] as? Mapping,
              let enabled = candidateTUN["enable"] as? Bool else { return false }
        previousTUN["enable"] = enabled
        normalized["tun"] = previousTUN
        return NSDictionary(dictionary: normalized).isEqual(to: candidate)
    }

    static func profileDNSFingerprint(_ profile: Profile?) -> String? {
        guard let profile, let dns = (try? mapping(profile.yaml))?["dns"] as? Mapping else { return nil }
        var protected: Mapping = [:]
        for key in ["proxy-server-nameserver", "proxy-server-nameserver-policy", "nameserver-policy"] {
            if let text = dns[key] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                protected[key] = text
            } else if let entries = dns[key] as? [Any], !entries.isEmpty {
                protected[key] = entries
            } else if let entries = dns[key] as? Mapping, !entries.isEmpty {
                protected[key] = entries
            }
        }
        guard !protected.isEmpty, let text = try? Yams.dump(object: protected, sortKeys: true) else { return nil }
        return SHA256.hash(data: Data((profile.id.uuidString + text).utf8)).description
    }

    static func requiresDNSProtection(_ settings: Settings) -> Bool {
        guard settings.dnsOptions?.automaticProtection ?? true,
              let fingerprint = profileDNSFingerprint(settings.current) else { return false }
        return fingerprint != settings.confirmedProfileDNS
    }

    static func publicRuntime(_ yaml: String) throws -> String {
        var map = try mapping(yaml)
        map.removeValue(forKey: "secret")
        map.removeValue(forKey: "authentication")
        return try Yams.dump(object: map, allowUnicode: true, sortKeys: true)
    }
}
