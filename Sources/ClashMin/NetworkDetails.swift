import Darwin
import Foundation
import SystemConfiguration

struct NetworkDetails {
    var interface: String?
    var ipv4: String?
    var ipv6: String?
    var router: String?

    static func current() -> Self {
        let ipv4 = values("State:/Network/Global/IPv4")
        let ipv6 = values("State:/Network/Global/IPv6")
        let interface = (ipv4["PrimaryInterface"] ?? ipv6["PrimaryInterface"]) as? String
        var result = Self(interface: interface, router: (ipv4["Router"] ?? ipv6["Router"]) as? String)
        if let interface {
            let root = "State:/Network/Interface/\(interface)"
            result.ipv4 = (values(root + "/IPv4")["Addresses"] as? [String])?.first
            let addresses = values(root + "/IPv6")["Addresses"] as? [String] ?? []
            result.ipv6 = addresses.first { !$0.lowercased().hasPrefix("fe80:") } ?? addresses.first
        }
        return result
    }

    static func physicalDNSUpstreams(read: (String) -> [String: Any] = values) -> [String] {
        let primary = ["IPv4", "IPv6"].map { read("State:/Network/Global/" + $0) }
        let primaryServices = primary.compactMap { $0["PrimaryService"] as? String }
        let order = read("Setup:/Network/Global/IPv4")["ServiceOrder"] as? [String] ?? []
        var seen = Set<String>()
        for service in primaryServices + order where seen.insert(service).inserted {
            let setup = "Setup:/Network/Service/\(service)"
            let state = "State:/Network/Service/\(service)"
            let addresses = ["IPv4", "IPv6"].map { read(state + "/" + $0) }
            let interface = (read(setup + "/Interface")["DeviceName"] as? String)
                ?? primary.first { $0["PrimaryService"] as? String == service }?["PrimaryInterface"] as? String
                ?? addresses.compactMap { $0["InterfaceName"] as? String }.first
            guard let interface, interface.hasPrefix("en"), interface.count > 2,
                  interface.dropFirst(2).allSatisfy({ $0.isASCII && $0.isNumber }),
                  primaryServices.contains(service) || addresses.contains(where: {
                      ($0["Addresses"] as? [String])?.isEmpty == false
                  }) else { continue }
            for scope in [setup, state] {
                let servers = read(scope + "/DNS")["ServerAddresses"] as? [String] ?? []
                var unique = Set<String>()
                let upstreams = servers.compactMap { directDNSUpstream($0, interface: interface) }
                    .filter { unique.insert($0).inserted }
                if !upstreams.isEmpty { return upstreams }
            }
            if (addresses.first?["Addresses"] as? [String])?.isEmpty == false {
                return ["dhcp://" + interface]
            }
        }
        return []
    }

    private static func directDNSUpstream(_ server: String, interface: String) -> String? {
        let pieces = server.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
        guard let address = pieces.first.map(String.init) else { return nil }
        if pieces.count == 1, NetworkAddress.isIP(address, family: AF_INET) {
            guard !address.hasPrefix("127."), !address.hasPrefix("198.18."), !address.hasPrefix("198.19."),
                  address != "0.0.0.0" else { return nil }
            return "udp://\(address):53#DIRECT"
        }
        guard let words = NetworkAddress.ipv6Words(address), words[0] & 0xff00 != 0xff00,
              words.prefix(7).contains(where: { $0 != 0 }) || words[7] > 1 else { return nil }
        let scope = words[0] & 0xffc0 == 0xfe80 ? "%25" + interface : ""
        return "udp://[\(address)\(scope)]:53#DIRECT"
    }

    private static func values(_ key: String) -> [String: Any] {
        SCDynamicStoreCopyValue(nil, key as CFString) as? [String: Any] ?? [:]
    }
}

@MainActor
final class PhysicalDNSObserver {
    private var store: SCDynamicStore?
    private var handler: (() -> Void)?

    deinit {
        if let store { SCDynamicStoreSetDispatchQueue(store, nil) }
    }

    func start(_ handler: @escaping () -> Void) {
        self.handler = handler
        var context = SCDynamicStoreContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                            retain: nil, release: nil, copyDescription: nil)
        guard let observer = SCDynamicStoreCreate(nil, "Clash Mini Physical DNS" as CFString, { _, _, context in
            guard let context else { return }
            MainActor.assumeIsolated { Unmanaged<PhysicalDNSObserver>.fromOpaque(context).takeUnretainedValue().handler?() }
        }, &context),
              SCDynamicStoreSetNotificationKeys(observer,
                  ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6", "Setup:/Network/Global/IPv4"] as CFArray,
                  ["State:/Network/Service/[^/]+/(DNS|IPv4|IPv6)", "Setup:/Network/Service/[^/]+/(DNS|Interface)"] as CFArray),
              SCDynamicStoreSetDispatchQueue(observer, .main) else { return }
        store = observer
    }

    func stop() {
        if let store { SCDynamicStoreSetDispatchQueue(store, nil) }
        store = nil
        handler = nil
    }
}
