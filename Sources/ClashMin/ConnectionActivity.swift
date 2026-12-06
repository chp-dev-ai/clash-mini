import Foundation

struct ConnectionEntry: Equatable {
    let id: String
    let process: String
    let processPath: String
    let source: String
    let sourceIP: String
    let sourcePort: String
    let host: String
    let destination: String
    let transport: String
    let chains: [String]
    let rule: String
    let start: Date?
    private let reportedProcess: String
    private let reportedStart: String?
    let uploaded: Int64
    let downloaded: Int64
    var uploadRate: Int64 = 0
    var downloadRate: Int64 = 0

    init?(_ data: [String: Any], previous: Self? = nil) {
        guard let id = data["id"] as? String, !id.isEmpty else { return nil }
        self.id = id
        let metadata = data["metadata"] as? [String: Any] ?? [:]
        sourceIP = Self.firstString(metadata, ["sourceIP"])
        sourcePort = metadata["sourcePort"].map { String(describing: $0) } ?? ""
        let destinationHost = Self.firstString(metadata, ["host", "sniffHost", "destinationIP", "remoteDestination"])
        processPath = Self.firstString(metadata, ["processPath"])
        reportedProcess = Self.firstString(metadata, ["process"])
        if let previous, previous.processPath == processPath,
           previous.reportedProcess == reportedProcess, previous.sourceIP == sourceIP {
            process = previous.process
        } else {
            let bundleName = Self.appBundle(processPath)?.deletingPathExtension().lastPathComponent ?? ""
            let binaryName = (processPath as NSString).lastPathComponent
            process = [bundleName, reportedProcess, binaryName, sourceIP].first { !$0.isEmpty } ?? "—"
        }
        source = Self.endpoint(sourceIP, port: metadata["sourcePort"])
        host = destinationHost.isEmpty ? "—" : destinationHost
        destination = Self.endpoint(destinationHost, port: metadata["destinationPort"])
        let kind = Self.firstString(metadata, ["type"])
        let protocolName = Self.firstString(metadata, ["network"]).uppercased()
        transport = kind.isEmpty ? protocolName : protocolName.isEmpty ? kind : "\(kind) (\(protocolName))"
        chains = data["chains"] as? [String] ?? []
        rule = [data["rule"] as? String, data["rulePayload"] as? String].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: " · ")
        reportedStart = data["start"] as? String
        if let previous, previous.reportedStart == reportedStart {
            start = previous.start
        } else if let time = reportedStart {
            start = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(time))
                ?? (try? Date.ISO8601FormatStyle().parse(time))
        } else { start = nil }
        uploaded = max(0, data["upload"] as? Int64 ?? 0)
        downloaded = max(0, data["download"] as? Int64 ?? 0)
    }

    var title: String { "\(process) → \(host)" }
    var proxyNode: String { chains.first ?? "" }
    var proxyGroup: String { chains.dropFirst().first ?? proxyNode }

    static func appBundle(_ path: String) -> URL? {
        guard path.hasPrefix("/") else { return nil }
        var url = URL(fileURLWithPath: path)
        var bundle: URL?
        while url.path != "/" {
            if url.pathExtension.lowercased() == "app" { bundle = url }
            url.deleteLastPathComponent()
        }
        return bundle
    }

    func matches(_ pattern: String) -> Bool {
        [process, processPath, source, destination, transport, rule, chains.joined(separator: " ")]
            .contains { $0.localizedCaseInsensitiveContains(pattern) }
    }

    private static func firstString(_ data: [String: Any], _ keys: [String]) -> String {
        keys.lazy.compactMap { data[$0] as? String }.first { !$0.isEmpty } ?? ""
    }

    private static func endpoint(_ host: String, port: Any?) -> String {
        guard !host.isEmpty else { return "—" }
        guard let port = port.map({ String(describing: $0) }), !port.isEmpty, port != "0" else { return host }
        return (host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host) + ":" + port
    }
}

struct ConnectionActivity {
    private static let historyLimit = 200
    private(set) var active: [ConnectionEntry] = []
    private(set) var closed: [ConnectionEntry] = []
    private(set) var uploaded: Int64 = 0
    private(set) var downloaded: Int64 = 0
    private(set) var revision = 0
    private var sampledAt: TimeInterval?

    mutating func sample(_ data: [String: Any], at time: TimeInterval) {
        let previous = Dictionary(uniqueKeysWithValues: active.map { ($0.id, $0) })
        let elapsed = time - (sampledAt ?? time)
        sampledAt = time
        var seen = Set<String>()
        active = (data["connections"] as? [[String: Any]] ?? []).compactMap { raw in
            guard let id = raw["id"] as? String, !id.isEmpty, seen.insert(id).inserted else { return nil }
            let old = previous[id]
            guard var entry = ConnectionEntry(raw, previous: old) else { return nil }
            if let old, elapsed > 0 {
                entry.uploadRate = Self.rate(entry.uploaded - old.uploaded, elapsed)
                entry.downloadRate = Self.rate(entry.downloaded - old.downloaded, elapsed)
            }
            return entry
        }
        closed.removeAll { seen.contains($0.id) }
        recordClosed(previous.values.filter { !seen.contains($0.id) })
        uploaded = max(0, data["uploadTotal"] as? Int64 ?? 0)
        downloaded = max(0, data["downloadTotal"] as? Int64 ?? 0)
        revision &+= 1
    }

    mutating func endSession() {
        recordClosed(active)
        active = []
        uploaded = 0
        downloaded = 0
        sampledAt = nil
        revision &+= 1
    }

    mutating func clearHistory(ids: Set<String>?) {
        closed.removeAll { ids?.contains($0.id) ?? true }
        revision &+= 1
    }

    private mutating func recordClosed(_ entries: [ConnectionEntry]) {
        guard !entries.isEmpty else { return }
        let ended = entries.sorted { ($0.start ?? .distantPast) > ($1.start ?? .distantPast) }
        closed.insert(contentsOf: ended.map {
            var entry = $0
            entry.uploadRate = 0
            entry.downloadRate = 0
            return entry
        }, at: 0)
        if closed.count > Self.historyLimit { closed.removeLast(closed.count - Self.historyLimit) }
    }

    private static func rate(_ count: Int64, _ elapsed: TimeInterval) -> Int64 {
        guard count > 0 else { return 0 }
        let rate = Double(count) / elapsed
        return rate >= Double(Int64.max) ? .max : Int64(rate)
    }
}
