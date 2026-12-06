import Darwin
import Foundation

struct KernelOptions: Codable {
    enum LogLevel: String, CaseIterable, Codable { case silent, error, warning, info, debug }
    enum ProcessMode: String, CaseIterable, Codable { case strict, off, always }
    static let localAuthExemptions = ["127.0.0.1/32", "::1/128"]

    var mixedPort: Int?
    var socksPort = 0
    var httpPort = 0
    var redirPort = 0
    var controlPort: Int?
    var accessToken: String?
    var ipv6 = true
    var allowLAN = false
    var allowedNetworks = ["0.0.0.0/0", "::/0"]
    var blockedNetworks: [String] = []
    var authentication: [String]?
    var skipAuthPrefixes: [String]?
    var unifiedDelay: Bool?
    var tcpConcurrent: Bool?
    var storeSelected: Bool?
    var storeFakeIP: Bool?
    var logLevel: LogLevel?
    var processMode: ProcessMode?

    var explicitPorts: Set<Int> {
        Set([mixedPort ?? 0, socksPort, httpPort, redirPort, controlPort ?? 0].filter { $0 > 0 })
    }

    func proxyPort(defaultMixed: Int) -> Int {
        let mixed = mixedPort ?? defaultMixed
        return mixed > 0 ? mixed : httpPort
    }

    func listeners(defaultMixed: Int, apiPort: Int) throws -> [String: Int] {
        let ports = ["mixed-port": mixedPort ?? defaultMixed, "socks-port": socksPort,
                     "port": httpPort, "redir-port": redirPort]
        let enabled = ports.values.filter { $0 > 0 }
        guard ports.values.allSatisfy({ (0...65535).contains($0) }), (1...65535).contains(apiPort) else {
            throw AppError(T("Enter a valid port number."))
        }
        guard Set(enabled + [apiPort]).count == enabled.count + 1 else {
            throw AppError(T("Each enabled listener needs a different port."))
        }
        guard (allowedNetworks + blockedNetworks + (skipAuthPrefixes ?? [])).allSatisfy(NetworkAddress.isCIDR) else {
            throw AppError(T("Enter LAN networks in CIDR notation."))
        }
        let users = (authentication ?? []).map { $0.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false) }
        guard users.allSatisfy({ $0.count == 2 && !$0[0].isEmpty && !$0[1].isEmpty }),
              Set(users.compactMap(\.first)).count == users.count else {
            throw AppError(T("Enter a unique username and password for each LAN account."))
        }
        if let accessToken {
            guard !accessToken.isEmpty && accessToken.utf8.allSatisfy({ (33...126).contains($0) }) else {
                throw AppError(T("Enter an access token without spaces, or leave it blank to generate one."))
            }
        }
        return ports
    }

    func applyBehavior(to map: inout Configuration.Mapping) {
        if let authentication { map["authentication"] = authentication }
        if let skipAuthPrefixes {
            map["skip-auth-prefixes"] = Self.localAuthExemptions + skipAuthPrefixes.filter { !Self.localAuthExemptions.contains($0) }
        }
        if let unifiedDelay { map["unified-delay"] = unifiedDelay }
        if let tcpConcurrent { map["tcp-concurrent"] = tcpConcurrent }
        if let processMode { map["find-process-mode"] = processMode.rawValue }
        if storeSelected != nil || storeFakeIP != nil {
            var profile = map["profile"] as? Configuration.Mapping ?? [:]
            if let storeSelected { profile["store-selected"] = storeSelected }
            if let storeFakeIP { profile["store-fake-ip"] = storeFakeIP }
            map["profile"] = profile
        }
        map["log-level"] = logLevel?.rawValue ?? map["log-level"] ?? "info"
    }
}

struct GeoDataOptions: Codable, Equatable {
    private static let baseURL = "https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/"
    var geoIP = Self.baseURL + "geoip.dat"
    var geoSite = Self.baseURL + "geosite.dat"
    var mmdb = Self.baseURL + "geoip.metadb"
    var asn = Self.baseURL + "GeoLite2-ASN.mmdb"
    var datMode = false
    var autoUpdate = false
    var updateIntervalHours: Int?

    init(_ effective: Configuration.Mapping = [:]) {
        let urls = effective["geox-url"] as? Configuration.Mapping ?? [:]
        geoIP = urls["geoip"] as? String ?? geoIP
        geoSite = urls["geosite"] as? String ?? geoSite
        mmdb = urls["mmdb"] as? String ?? mmdb
        asn = urls["asn"] as? String ?? asn
        datMode = effective["geodata-mode"] as? Bool ?? datMode
        autoUpdate = effective["geo-auto-update"] as? Bool ?? autoUpdate
        updateIntervalHours = effective["geo-update-interval"] as? Int
    }

    func configuration() throws -> Configuration.Mapping {
        let urls = ["geoip": geoIP, "geosite": geoSite, "mmdb": mmdb, "asn": asn]
        guard urls.values.allSatisfy({ value in
            guard let url = URLComponents(string: value), let scheme = url.scheme?.lowercased() else { return false }
            return ["https", "http"].contains(scheme) && !(url.host ?? "").isEmpty
        }) else { throw AppError(T("Enter an HTTP or HTTPS URL for each database.")) }
        let interval = updateIntervalHours ?? 24
        guard (1...8760).contains(interval) else { throw AppError(T("Enter a GeoData update interval from 1 to 8760 hours.")) }
        return ["geox-url": urls, "geodata-mode": datMode, "geo-auto-update": autoUpdate, "geo-update-interval": interval]
    }
}

struct DNSOptions: Codable {
    enum Mapping: String, Codable, CaseIterable { case fakeIP = "fake-ip", realIP = "redir-host", normal }
    enum Filter: String, Codable, CaseIterable { case blacklist, whitelist, rule }

    var enabled = true
    var mapping = Mapping.fakeIP
    var range = "198.18.0.1/16"
    var filter = Filter.blacklist
    var domains = ["+.lan", "+.local"]
    var nameservers = ["https://1.1.1.1/dns-query"]
    var automaticProtection = true
    var advanced: Advanced?

    struct Advanced: Codable {
        var ipv6: Bool
        var respectRules: Bool
        var useSystemHosts: Bool
        var useHosts: Bool
        var usePolicy: Bool
        var defaultServers: [String]
        var proxyServers: [String]
        var directServers: [String]
        var fallbackServers: [String]
        var policy: [String: [String]]
        var hosts: [String: [String]]
        var fallbackGeoIP: Bool
        var fallbackCountry: String
        var fallbackNetworks: [String]
        var fallbackDomains: [String]

        init(_ dns: Configuration.Mapping = [:], hosts: Configuration.Mapping = [:]) {
            ipv6 = dns["ipv6"] as? Bool ?? false
            respectRules = dns["respect-rules"] as? Bool ?? false
            useSystemHosts = dns["use-system-hosts"] as? Bool ?? true
            useHosts = dns["use-hosts"] as? Bool ?? true
            defaultServers = dns["default-nameserver"] as? [String] ?? []
            proxyServers = dns["proxy-server-nameserver"] as? [String] ?? []
            directServers = dns["direct-nameserver"] as? [String] ?? []
            fallbackServers = dns["fallback"] as? [String] ?? []
            policy = Self.listMap(dns["nameserver-policy"] as? Configuration.Mapping ?? [:])
            usePolicy = !policy.isEmpty
            self.hosts = Self.listMap(hosts)
            let filter = dns["fallback-filter"] as? Configuration.Mapping ?? [:]
            fallbackGeoIP = filter["geoip"] as? Bool ?? true
            fallbackCountry = filter["geoip-code"] as? String ?? "CN"
            fallbackNetworks = filter["ipcidr"] as? [String] ?? []
            fallbackDomains = filter["domain"] as? [String] ?? []
        }

        private static func listMap(_ values: Configuration.Mapping) -> [String: [String]] {
            values.compactMapValues { value in (value as? [String]) ?? (value as? String).map { [$0] } }
        }

        static func yamlMap(_ values: [String: [String]]) -> Configuration.Mapping {
            values.mapValues { list -> Any in list.count == 1 ? (list.first ?? "") : list }
        }

        func apply(to dns: inout Configuration.Mapping, enabled: Bool) throws {
            guard !enabled || !respectRules || !proxyServers.isEmpty else {
                throw AppError(T("Configure a proxy-node DNS server before following routing rules."))
            }
            guard fallbackNetworks.allSatisfy(NetworkAddress.isCIDR) else {
                throw AppError(T("Enter fallback networks in CIDR notation."))
            }
            let country = fallbackCountry.isEmpty ? "CN" : fallbackCountry.uppercased()
            guard country.utf8.count == 2, country.utf8.allSatisfy({ (65...90).contains($0) }) else {
                throw AppError(T("Enter a two-letter GeoIP country code."))
            }
            dns["ipv6"] = ipv6
            dns["respect-rules"] = respectRules
            dns["use-system-hosts"] = useSystemHosts
            dns["use-hosts"] = useHosts
            if !defaultServers.isEmpty { dns["default-nameserver"] = defaultServers }
            else { dns.removeValue(forKey: "default-nameserver") }
            dns["proxy-server-nameserver"] = proxyServers
            dns["direct-nameserver"] = directServers
            dns["fallback"] = fallbackServers
            dns["nameserver-policy"] = usePolicy ? Self.yamlMap(policy) : [:]
            var filter = dns["fallback-filter"] as? Configuration.Mapping ?? [:]
            filter["geoip"] = fallbackGeoIP
            filter["geoip-code"] = country
            filter["ipcidr"] = fallbackNetworks
            filter["domain"] = fallbackDomains
            dns["fallback-filter"] = filter
        }
    }

    init(_ effective: Configuration.Mapping = [:]) {
        enabled = effective["enable"] as? Bool ?? enabled
        mapping = (effective["enhanced-mode"] as? String).flatMap(Mapping.init(rawValue:)) ?? mapping
        range = effective["fake-ip-range"] as? String ?? range
        filter = (effective["fake-ip-filter-mode"] as? String).flatMap(Filter.init(rawValue:)) ?? filter
        domains = effective["fake-ip-filter"] as? [String] ?? domains
        nameservers = effective["nameserver"] as? [String] ?? nameservers
    }

    func configuration(inherited: Configuration.Mapping = [:]) throws -> Configuration.Mapping {
        if mapping == .fakeIP {
            guard let (address, _) = NetworkAddress.cidr(range), NetworkAddress.isIP(address, family: AF_INET) else {
                throw AppError(T("Enter a valid IPv4 CIDR for the Fake IP range."))
            }
        }
        guard !enabled || !nameservers.isEmpty else { throw AppError(T("Enter at least one DNS server.")) }
        var dns = inherited
        dns["enable"] = enabled
        dns["enhanced-mode"] = mapping.rawValue
        dns["nameserver"] = nameservers
        if mapping == .fakeIP {
            dns["fake-ip-range"] = range
            dns["fake-ip-filter-mode"] = filter.rawValue
            dns["fake-ip-filter"] = domains
        }
        try advanced?.apply(to: &dns, enabled: enabled)
        return dns
    }
}

struct SnifferOptions: Codable {
    enum Transport: String, CaseIterable { case http = "HTTP", tls = "TLS", quic = "QUIC" }

    var enabled = true
    var overrideDestination = false
    var forceDNSMapping = true
    var parsePureIP = true
    var ports = ["HTTP": ["80", "8080-8880"], "TLS": ["443", "8443"], "QUIC": ["443", "8443"]]
    var skipDomains: [String] = []
    var forceDomains: [String] = []
    var skipSource: [String]?
    var skipDestination: [String]?

    init(_ effective: Configuration.Mapping = [:]) {
        enabled = effective["enable"] as? Bool ?? enabled
        overrideDestination = effective["override-destination"] as? Bool ?? overrideDestination
        forceDNSMapping = effective["force-dns-mapping"] as? Bool ?? forceDNSMapping
        parsePureIP = effective["parse-pure-ip"] as? Bool ?? parsePureIP
        skipDomains = effective["skip-domain"] as? [String] ?? skipDomains
        forceDomains = effective["force-domain"] as? [String] ?? forceDomains
        skipSource = effective["skip-src-address"] as? [String]
        skipDestination = effective["skip-dst-address"] as? [String]
        if let sniff = effective["sniff"] as? Configuration.Mapping {
            ports = [:]
            for transport in Transport.allCases {
                if let config = sniff[transport.rawValue] as? Configuration.Mapping, let items = config["ports"] as? [Any] {
                    ports[transport.rawValue] = items.compactMap { ($0 as? String) ?? ($0 as? Int).map(String.init) }
                }
            }
        }
    }

    func configuration(inherited: Configuration.Mapping) throws -> Configuration.Mapping {
        var sniff = inherited["sniff"] as? Configuration.Mapping ?? [:]
        for transport in Transport.allCases {
            let key = transport.rawValue
            let entries = ports[key] ?? []
            guard entries.allSatisfy(Self.validPortRange) else {
                throw AppError(T("Use ports from 1 to 65535 or ranges such as 8080-8880."))
            }
            if entries.isEmpty {
                sniff.removeValue(forKey: key)
            } else {
                var protocolSettings = sniff[key] as? Configuration.Mapping ?? [:]
                protocolSettings["ports"] = entries
                sniff[key] = protocolSettings
            }
        }
        var result = inherited
        result["enable"] = enabled
        result["override-destination"] = overrideDestination
        result["force-dns-mapping"] = forceDNSMapping
        result["parse-pure-ip"] = parsePureIP
        result["skip-domain"] = skipDomains
        result["force-domain"] = forceDomains
        guard ((skipSource ?? []) + (skipDestination ?? [])).allSatisfy(NetworkAddress.isCIDR) else {
            throw AppError(T("Enter sniffing exclusions in CIDR notation."))
        }
        if let skipSource { result["skip-src-address"] = skipSource }
        if let skipDestination { result["skip-dst-address"] = skipDestination }
        result["sniff"] = sniff
        return result
    }

    private static func validPortRange(_ value: String) -> Bool {
        let bounds = value.split(separator: "-", omittingEmptySubsequences: false)
        let ports = bounds.compactMap { Int($0) }
        guard (1...2).contains(bounds.count), ports.count == bounds.count,
              ports.allSatisfy({ (1...65535).contains($0) }) else { return false }
        return ports[0] <= ports[ports.count - 1]
    }
}
