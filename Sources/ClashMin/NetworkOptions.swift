import Darwin
import Foundation
import JavaScriptCore

struct SystemProxyOptions: Codable, Equatable {
    enum Mode: String, Codable, CaseIterable { case manual, pac }

    static let defaultBypass = ["127.0.0.1", "localhost", "::1", "192.168.0.0/16", "10.0.0.0/8",
                                "172.16.0.0/12", "*.local", "<local>"]
    var host = "127.0.0.1"
    var mode = Mode.manual
    var bypass = Self.defaultBypass
    var customPAC: String?

    func validated() throws -> Self {
        var options = self
        options.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if options.host.isEmpty { options.host = "127.0.0.1" }
        if options.host.hasPrefix("["), options.host.hasSuffix("]") {
            options.host = String(options.host.dropFirst().dropLast())
        }
        guard NetworkAddress.isIP(options.host, family: AF_INET6) ||
            options.host.range(of: #"^[a-zA-Z0-9](?:[a-zA-Z0-9.-]*[a-zA-Z0-9])?\.?$"#, options: .regularExpression) != nil else {
            throw AppError(T("Enter a valid proxy hostname or IP address."))
        }
        guard bypass.allSatisfy({ value in
            if value == "<local>" { return true }
            if value.contains("/") { return NetworkAddress.isCIDR(value) }
            return NetworkAddress.isIP(value, family: AF_INET6) ||
                value.range(of: #"^[a-zA-Z0-9.*?-]+$"#, options: .regularExpression) != nil
        }) else {
            throw AppError(T("Enter valid proxy bypass hostnames, patterns or CIDRs."))
        }
        if let customPAC {
            guard customPAC.utf8.count <= 65_536, customPAC.contains("FindProxyForURL"),
                  let context = JSGlobalContextCreate(nil),
                  let script = JSStringCreateWithUTF8CString(customPAC) else {
                throw AppError(T("Enter a PAC script with a FindProxyForURL function."))
            }
            defer {
                JSStringRelease(script)
                JSGlobalContextRelease(context)
            }
            guard JSCheckScriptSyntax(context, script, nil, 1, nil) else {
                throw AppError(T("Enter a PAC script with a FindProxyForURL function."))
            }
        }
        return options
    }

    func pacScript(port: Int) throws -> String {
        if let customPAC {
            return customPAC.replacingOccurrences(of: "%mixed-port%", with: String(port))
                .replacingOccurrences(of: "%proxy-host%", with: pacHost)
        }
        return try generatedPAC(port: String(port), host: pacHost)
    }

    func editablePAC() throws -> String {
        if let customPAC { return customPAC }
        return try generatedPAC(port: "%mixed-port%", host: "%proxy-host%")
    }

    private var pacHost: String { host.contains(":") ? "[\(host)]" : host }

    private func generatedPAC(port: String, host: String) throws -> String {
        let proxy = String(decoding: try JSONEncoder().encode("PROXY \(host):\(port)"), as: UTF8.self)
        var rules: [String] = []
        var needsIPv6Matching = false
        for value in bypass {
            if value == "<local>" {
                rules.append("(host.indexOf(':') === -1 && isPlainHostName(host))")
            } else if let (address, length) = NetworkAddress.cidr(value)
                        ?? NetworkAddress.ipv6Words(value).map({ _ in (value, 128) }) {
                if NetworkAddress.isIP(address, family: AF_INET) {
                    let mask = length == 0 ? 0 : UInt32.max << (32 - length)
                    let dotted = [24, 16, 8, 0].map { String((mask >> $0) & 255) }.joined(separator: ".")
                    rules.append("isInNet(host, \"\(address)\", \"\(dotted)\")")
                } else if let words = NetworkAddress.ipv6Words(address) {
                    needsIPv6Matching = true
                    let hexWords = words.map { String($0) }.joined(separator: ",")
                    rules.append("matchesIPv6(host, [\(hexWords)], \(length))")
                }
            } else {
                let pattern = String(decoding: try JSONEncoder().encode(value.lowercased()), as: UTF8.self)
                rules.append("shExpMatch(host, \(pattern))")
            }
        }
        let matchIPv6 = needsIPv6Matching ? Self.pacIPv6Matcher + "\n" : ""
        return matchIPv6 + """
            function FindProxyForURL(url, host) {
                host = host.toLowerCase().replace(/^\\[|\\]$/g, '');
                if (\((["false"] + rules).joined(separator: " || "))) return "DIRECT";
                return \(proxy);
            }
            """
    }

    // CFNetwork's PAC engine can lack isInNetEx. Check IPv6 literals directly.
    private static let pacIPv6Matcher = """
        function matchesIPv6(host, network, bits) {
            host = host.split('%')[0];
            if (host.indexOf(':') === -1) return false;
            if (host.indexOf('.') !== -1) {
                var lastColon = host.lastIndexOf(':');
                var ipv4 = host.slice(lastColon + 1).split('.').map(Number);
                if (ipv4.length !== 4 || ipv4.some(function(n) { return !(n >= 0 && n <= 255 && n % 1 === 0); })) return false;
                host = host.slice(0, lastColon + 1) + (ipv4[0] * 256 + ipv4[1]).toString(16)
                    + ':' + (ipv4[2] * 256 + ipv4[3]).toString(16);
            }
            var halves = host.split('::');
            var left = halves[0] ? halves[0].split(':') : [];
            var right = halves[1] ? halves[1].split(':') : [];
            if (halves.length === 2 && left.length + right.length < 8) {
                while (left.length + right.length < 8) left.push('0');
            } else if (halves.length !== 1 || left.length !== 8) {
                return false;
            }
            var address = left.concat(right);
            for (var i = 0; i < 8; i++) {
                if (!/^[0-9a-f]{1,4}$/.test(address[i])) return false;
                var width = Math.min(16, bits - i * 16);
                if (width > 0 && (parseInt(address[i], 16) >>> (16 - width)) !== (network[i] >>> (16 - width))) return false;
            }
            return true;
        }
        """
}

struct TunnelOptions: Codable {
    enum Stack: String, Codable, CaseIterable { case gvisor, mixed, system, mips }
    enum DNSMode: String, Codable, CaseIterable {
        case disabled, native, hijack

        var title: String {
            switch self {
            case .disabled: return T("Disabled")
            case .native: return T("Use TUN as System DNS")
            case .hijack: return T("Use TUN DNS and Intercept Port 53")
            }
        }
    }

    var stack = Stack.mips
    var device = ""
    var dnsMode = DNSMode.disabled
    var automaticDNS: Bool?
    var strictRoute = false
    var autoRoute = true
    var autoDetectInterface = true
    var mtu = 1500
    var dnsHijack = ["any:53"]
    var excludedRoutes: [String] = []

    init(_ configuration: Configuration.Mapping = [:]) {
        stack = (configuration["stack"] as? String).flatMap(Stack.init(rawValue:)) ?? stack
        device = configuration["device"] as? String ?? device
        dnsMode = (configuration["dns-mode"] as? String).flatMap(DNSMode.init(rawValue:)) ?? dnsMode
        automaticDNS = configuration["dns-mode"].map { _ in dnsMode != .disabled }
        strictRoute = configuration["strict-route"] as? Bool ?? strictRoute
        autoRoute = configuration["auto-route"] as? Bool ?? autoRoute
        autoDetectInterface = configuration["auto-detect-interface"] as? Bool ?? autoDetectInterface
        mtu = configuration["mtu"] as? Int ?? mtu
        dnsHijack = configuration["dns-hijack"] as? [String] ?? dnsHijack
        excludedRoutes = configuration["route-exclude-address"] as? [String] ?? excludedRoutes
    }

    func validate() throws {
        if !device.isEmpty {
            guard device.hasPrefix("utun"), let number = UInt32(device.dropFirst(4)), number < UInt32.max else {
                throw AppError(T("Enter a TUN name such as utun1500 or leave it blank."))
            }
        }
        guard (1...65535).contains(mtu) else { throw AppError(T("Enter an MTU from 1 to 65535.")) }
        guard excludedRoutes.allSatisfy(NetworkAddress.isCIDR) else {
            throw AppError(T("Enter excluded networks in CIDR notation."))
        }
        guard dnsHijack.allSatisfy({ value in
            let address = value.contains("://") ? value : "udp://" + value
            guard let endpoint = URLComponents(string: address), let scheme = endpoint.scheme, let port = endpoint.port,
                  (1...65535).contains(port), let host = endpoint.host, !host.isEmpty else { return false }
            return ["udp", "tcp"].contains(scheme) &&
                endpoint.path.isEmpty && endpoint.query == nil && endpoint.user == nil && endpoint.fragment == nil
        }) else { throw AppError(T("Enter DNS interception targets as host:port.")) }
    }

    var configuration: Configuration.Mapping {
        ["stack": stack.rawValue, "device": device, "dns-mode": dnsMode.rawValue, "strict-route": strictRoute,
         "auto-route": autoRoute, "auto-detect-interface": autoDetectInterface, "mtu": mtu,
         "dns-hijack": dnsHijack, "route-exclude-address": excludedRoutes]
    }

    var configuresSystemDNS: Bool { automaticDNS ?? (dnsMode != .disabled) }
}

enum NetworkAddress {
    static func isIP(_ value: String, family: Int32) -> Bool {
        var address = in6_addr()
        return value.withCString { inet_pton(family, $0, &address) == 1 }
    }

    static func cidr(_ value: String) -> (String, Int)? {
        let pieces = value.split(separator: "/", omittingEmptySubsequences: false)
        guard pieces.count == 2, let size = Int(pieces[1]), size >= 0 else { return nil }
        let address = String(pieces[0])
        if size <= 32, isIP(address, family: AF_INET) { return (address, size) }
        if size <= 128, isIP(address, family: AF_INET6) { return (address, size) }
        return nil
    }

    static func isCIDR(_ value: String) -> Bool { cidr(value) != nil }

    static func ipv6Words(_ value: String) -> [UInt16]? {
        var address = in6_addr()
        guard value.withCString({ inet_pton(AF_INET6, $0, &address) == 1 }) else { return nil }
        return withUnsafeBytes(of: &address) { bytes in
            stride(from: 0, to: 16, by: 2).map { UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1]) }
        }
    }
}
