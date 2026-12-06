import Darwin
import Foundation

enum IPInfoProvider: String, CaseIterable {
    case ipSB, ipWho, ipAPI, internetData

    var title: String {
        switch self {
        case .ipSB: return "IP.SB"
        case .ipWho: return "ipwho.is"
        case .ipAPI: return "ipapi.is"
        case .internetData: return "InternetData"
        }
    }

    var endpoint: URL {
        let url: String
        switch self {
        case .ipSB: url = "https://api.ip.sb/geoip"
        case .ipWho: url = "https://ipwho.is/"
        case .ipAPI: url = "https://api.ipapi.is/"
        case .internetData: url = "https://api.internetdata.io/myip"
        }
        return URL(string: url)!
    }
}

struct PublicIPInfo {
    let address: String
    let country: String?
    let timeZone: String?
    let asn: String?
    let organization: String?

    init(_ data: [String: Any], provider: IPInfoProvider) throws {
        guard let ip = data["ip"] as? String, NetworkAddress.isIP(ip, family: AF_INET) || NetworkAddress.isIP(ip, family: AF_INET6) else {
            throw AppError(T("The IP service returned an invalid response."))
        }
        address = ip
        let location = data["location"] as? [String: Any] ?? [:]
        let connection = data["connection"] as? [String: Any] ?? [:]
        let network = data["asn"] as? [String: Any] ?? [:]
        let company = data["company"] as? [String: Any] ?? [:]
        let zone = data["timezone"] as? [String: Any] ?? [:]
        let number: Any?
        switch provider {
        case .ipSB:
            country = data["country"] as? String
            timeZone = data["timezone"] as? String
            number = data["asn"]
            organization = (data["asn_organization"] ?? data["organization"]) as? String
        case .ipWho:
            country = data["country"] as? String
            timeZone = zone["id"] as? String
            number = connection["asn"]
            organization = (connection["org"] ?? connection["isp"]) as? String
        case .ipAPI, .internetData:
            country = (location["country_name"] ?? location["country"]) as? String
            timeZone = location["timezone"] as? String
            number = network["asn"]
            organization = (company["name"] ?? network["org"] ?? network["name"]) as? String
        }
        if let number = number as? Int, number > 0 {
            asn = "AS\(number)"
        } else if let number = number as? String, !number.isEmpty {
            asn = number.hasPrefix("AS") ? number : "AS" + number
        } else {
            asn = nil
        }
    }
}

struct NetworkLatencyTarget: Codable, Equatable {
    let name: String
    let url: URL

    static let defaults = [
        Self(name: "Google", url: URL(string: "https://www.google.com/generate_204")!),
        Self(name: "Cloudflare", url: URL(string: "https://www.cloudflare.com/cdn-cgi/trace")!),
        Self(name: "GitHub", url: URL(string: "https://github.com/")!),
        Self(name: "OpenAI", url: URL(string: "https://openai.com/")!),
        Self(name: "Gemini", url: URL(string: "https://gemini.google.com/")!)
    ]

    var comparisonURL: URL {
        url.path.isEmpty ? url.appendingPathComponent("") : url
    }

    static func custom(name: String, address: String) throws -> Self {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty,
              let url = URL(string: address.contains("://") ? address : "https://" + address),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else {
            throw AppError(T("Enter a valid HTTP or HTTPS address."))
        }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return Self(name: name.isEmpty ? host : name, url: url)
    }
}

enum NetworkDiagnostics {
    private static func session(proxyPort: Int) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 8
        config.httpShouldSetCookies = false
        if proxyPort > 0 {
            config.connectionProxyDictionary = [
                "HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": proxyPort,
                "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": proxyPort,
                "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0
            ]
        }
        return URLSession(configuration: config)
    }

    static func publicIP(_ provider: IPInfoProvider, proxyPort: Int) async throws -> PublicIPInfo {
        let client = session(proxyPort: proxyPort)
        defer { client.finishTasksAndInvalidate() }
        let (data, response) = try await client.data(from: provider.endpoint)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else { throw HTTPError(code: http.statusCode) }
        let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        return try PublicIPInfo(fields, provider: provider)
    }

    static func measure(_ targets: [NetworkLatencyTarget], proxyPort: Int) async -> [URL: Int] {
        let client = session(proxyPort: proxyPort)
        defer { client.finishTasksAndInvalidate() }
        return await withTaskGroup(of: (URL, Int?).self) { group in
            for target in targets {
                group.addTask {
                    let clock = ContinuousClock()
                    let start = clock.now
                    var request = URLRequest(url: target.url, cachePolicy: .reloadIgnoringLocalCacheData)
                    request.httpMethod = "HEAD"
                    guard let (_, response) = try? await client.data(for: request),
                          let status = (response as? HTTPURLResponse)?.statusCode, status < 400 || status == 405 else {
                        return (target.url, nil)
                    }
                    let elapsed = (clock.now - start).components
                    return (target.url, max(1, Int(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000)))
                }
            }
            var result: [URL: Int] = [:]
            for await (url, time) in group { result[url] = time }
            return result
        }
    }
}

final class TopologyNode: NSObject {
    enum Kind: Int, CaseIterable {
        case group, proxy, rule, client, port

        var title: String {
            switch self {
            case .group: return T("Proxy Group")
            case .proxy: return T("Proxy Node")
            case .rule: return T("Rule")
            case .client: return T("Source IP")
            case .port: return T("Source Port")
            }
        }
    }

    let path: [String]
    let kind: Kind
    let name: String
    var children: [TopologyNode] = []
    var count = 0
    var traffic = TrafficVolume()

    init(path: [String], kind: Kind, name: String) {
        self.path = path
        self.kind = kind
        self.name = name
    }
}

struct NetworkTopology {
    let roots: [TopologyNode]
    let counts: [Int]
    let traffic: TrafficVolume

    init(_ connections: [ConnectionEntry]) {
        var nodes: [[String]: TopologyNode] = [:]
        var roots: [TopologyNode] = []
        var names = Array(repeating: Set<String>(), count: TopologyNode.Kind.allCases.count)
        var traffic = TrafficVolume()
        for connection in connections {
            let labels = [connection.proxyGroup, connection.proxyNode, connection.rule,
                          connection.sourceIP, connection.sourcePort]
            let volume = TrafficVolume(upload: connection.uploaded, download: connection.downloaded)
            traffic.add(volume)
            var path: [String] = []
            var parent: TopologyNode?
            for (kind, label) in zip(TopologyNode.Kind.allCases, labels) {
                if !label.isEmpty { names[kind.rawValue].insert(label) }
                path.append(label)
                let node: TopologyNode
                if let existing = nodes[path] {
                    node = existing
                } else {
                    node = TopologyNode(path: path, kind: kind, name: label.isEmpty ? "—" : label)
                    nodes[path] = node
                    if let parent { parent.children.append(node) }
                    else { roots.append(node) }
                }
                node.count += 1
                node.traffic.add(volume)
                parent = node
            }
        }
        let order: (TopologyNode, TopologyNode) -> Bool = { lhs, rhs in
            lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        self.roots = roots.sorted(by: order)
        counts = names.map(\.count)
        self.traffic = traffic
        for node in nodes.values { node.children.sort(by: order) }
    }
}
