import Foundation

struct ProfileTunnel: Codable, Equatable {
    enum Transport: String, Codable, CaseIterable {
        case tcp, udp
    }

    var networks: [Transport]
    var address: String
    var target: String
    var proxy: String

    var yaml: [String: Any] {
        var result: [String: Any] = ["network": networks.map(\.rawValue), "address": address, "target": target]
        if !proxy.isEmpty { result["proxy"] = proxy }
        return result
    }

    func validate() throws {
        guard !networks.isEmpty, Set(networks).count == networks.count,
              Self.port(address) != nil, Self.port(target) != nil else {
            throw AppError(T("Choose TCP or UDP and enter valid host:port addresses."))
        }
    }

    static func port(_ value: String) -> Int? {
        guard !value.contains(where: { $0.isWhitespace }),
              let endpoint = URLComponents(string: "tcp://" + value),
              let host = endpoint.host, !host.isEmpty, let port = endpoint.port, (1...65535).contains(port),
              endpoint.user == nil, endpoint.password == nil, endpoint.path.isEmpty,
              endpoint.query == nil, endpoint.fragment == nil else { return nil }
        return port
    }

    static func fromYAML(_ document: [String: Any]) throws -> [Self] {
        guard let rows = document["tunnels"] else { return [] }
        guard let array = rows as? [Any] else { throw AppError(T("The subscription contains a tunnel this editor cannot read.")) }
        return try array.map { item in
            let transport: [String]
            let address: String
            let target: String
            let proxy: String
            if let short = item as? String {
                let parts = short.split(separator: ",", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                guard (3...4).contains(parts.count) else { throw AppError(T("The subscription contains a tunnel this editor cannot read.")) }
                transport = parts[0].split(separator: "/").map(String.init)
                address = parts[1]
                target = parts[2]
                proxy = parts.count == 4 ? parts[3] : ""
            } else if let fields = item as? [String: Any], Set(fields.keys).isSubset(of: ["network", "address", "target", "proxy"]) {
                transport = fields["network"] as? [String] ?? (fields["network"] as? String)?.split(separator: "/").map(String.init) ?? []
                address = fields["address"] as? String ?? ""
                target = fields["target"] as? String ?? ""
                proxy = fields["proxy"] as? String ?? ""
            } else {
                throw AppError(T("The subscription contains a tunnel this editor cannot read."))
            }
            let networks = transport.compactMap { Transport(rawValue: $0.lowercased()) }
            guard networks.count == transport.count else { throw AppError(T("The subscription contains a tunnel this editor cannot read.")) }
            let tunnel = Self(networks: networks, address: address, target: target, proxy: proxy)
            try tunnel.validate()
            return tunnel
        }
    }
}
