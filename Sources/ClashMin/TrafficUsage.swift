import Foundation

struct TrafficVolume: Codable, Equatable {
    var upload: Int64 = 0
    var download: Int64 = 0

    var total: Int64 { Self.sum(upload, download) }

    mutating func add(_ other: Self) {
        upload = Self.sum(upload, other.upload)
        download = Self.sum(download, other.download)
    }

    func delta(since previous: Self) -> Self {
        Self(upload: upload >= previous.upload ? upload - previous.upload : upload,
             download: download >= previous.download ? download - previous.download : download)
    }

    private static func sum(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (value, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? .max : value
    }
}

enum UsageRange: Int, CaseIterable {
    case hour, day, week, month

    var title: String {
        switch self {
        case .hour: return T("1 Hour")
        case .day: return T("24 Hours")
        case .week: return T("7 Days")
        case .month: return T("30 Days")
        }
    }

    var interval: Int {
        switch self {
        case .hour: return 300
        case .day: return 3600
        case .week, .month: return 86_400
        }
    }

    var count: Int {
        switch self {
        case .hour: return 12
        case .day: return 24
        case .week: return 7
        case .month: return 30
        }
    }
}

struct UsageSummary {
    let start: Date
    let buckets: [TrafficVolume]
    let sessions: Int
    let breakdown: [UsageBreakdown]
    let selectedBuckets: [TrafficVolume]?

    var total: TrafficVolume { buckets.reduce(into: TrafficVolume()) { $0.add($1) } }
}

enum UsageDimension: String, Codable, CaseIterable {
    case device, domain, proxy, process

    var title: String {
        switch self {
        case .device: return T("Devices")
        case .domain: return T("Domains")
        case .proxy: return T("Proxies")
        case .process: return T("Processes")
        }
    }

    func name(for entry: ConnectionEntry) -> String {
        switch self {
        case .device: return entry.sourceIP
        case .domain: return entry.host.lowercased()
        case .proxy: return entry.proxyNode
        case .process: return entry.process
        }
    }
}

struct UsageBreakdown {
    let name: String
    let volume: TrafficVolume
}

@MainActor
final class TrafficUsage {
    private struct DetailBucket: Codable {
        var sessions = 0
        var groups: [UsageDimension: [String: TrafficVolume]] = [:]

        mutating func combine(_ other: Self) {
            sessions += other.sessions
            for (dimension, entries) in other.groups {
                for (name, traffic) in entries { groups[dimension, default: [:]][name, default: .init()].add(traffic) }
            }
        }

        mutating func boundSize() {
            for dimension in UsageDimension.allCases {
                guard let entries = groups[dimension], entries.count > 25 else { continue }
                let ranked = entries.filter { !$0.key.isEmpty }.sorted { $0.value.total > $1.value.total }
                var kept = Dictionary(uniqueKeysWithValues: ranked.prefix(24).map { ($0.key, $0.value) })
                var other = entries[""] ?? TrafficVolume()
                for (_, volume) in ranked.dropFirst(24) { other.add(volume) }
                kept[""] = other
                groups[dimension] = kept
            }
        }
    }

    private struct History: Codable {
        var recording = true
        var buckets: [Int: TrafficVolume] = [:]
        var connections: [Int: DetailBucket]?
        var hourlyConnections: [Int: DetailBucket]?
    }

    private static let resolution = 300
    private static let retention = 30 * 86_400
    private let path: URL
    private var history: History
    private var latest: TrafficVolume?
    private var latestConnections: [String: TrafficVolume] = [:]
    private var baselineConnections = false
    private var includeInitialSample = true
    private var lastBucket: Int?
    private var pending = false
    private var lastCheckpoint = Date.distantPast
    private(set) var revision = 0

    var recording: Bool { history.recording }

    init(directory: URL) {
        path = directory.appendingPathComponent("traffic-usage.json")
        history = (try? JSONDecoder().decode(History.self, from: Data(contentsOf: path))) ?? History()
        trim(around: Self.bucket(at: Date()))
    }

    func beginCoreSession() {
        latest = nil
        includeInitialSample = recording
        latestConnections.removeAll()
        baselineConnections = !recording
    }

    func observe(_ totals: TrafficVolume, at now: Date = Date()) throws {
        let current = TrafficVolume(upload: max(0, totals.upload), download: max(0, totals.download))
        let amount = latest.map { current.delta(since: $0) }
            ?? (includeInitialSample ? current : TrafficVolume())
        latest = current
        let bucket = Self.bucket(at: now)
        if lastBucket != bucket {
            trim(around: bucket)
            lastBucket = bucket
        }
        if recording, amount.total > 0 {
            history.buckets[bucket, default: TrafficVolume()].add(amount)
            revision += 1
            pending = true
        }
        if pending, now.timeIntervalSince(lastCheckpoint) >= 60 {
            lastCheckpoint = now
            try flush()
        }
    }

    func resetTrafficBaseline() {
        latest = nil
        includeInitialSample = false
    }

    func setRecording(_ enabled: Bool) throws {
        var next = history
        next.recording = enabled
        try save(next)
        baselineConnections = true
    }

    func clear() throws {
        try save(History(recording: recording))
        includeInitialSample = false
        baselineConnections = true
    }

    func observeConnections(_ entries: [ConnectionEntry], at now: Date = Date()) throws {
        let slot = Self.bucket(at: now)
        if lastBucket != slot {
            trim(around: slot)
            lastBucket = slot
        }
        var current: [String: TrafficVolume] = [:]
        var delta = DetailBucket()
        for entry in entries where current[entry.id] == nil {
            let volume = TrafficVolume(upload: entry.uploaded, download: entry.downloaded)
            current[entry.id] = volume
            guard recording, !baselineConnections else { continue }
            let previous = latestConnections[entry.id]
            if previous == nil { delta.sessions += 1 }
            let traffic = volume.delta(since: previous ?? TrafficVolume())
            guard traffic.total > 0 else { continue }
            for dimension in UsageDimension.allCases {
                let name = dimension.name(for: entry)
                delta.groups[dimension, default: [:]][name, default: .init()].add(traffic)
            }
        }
        latestConnections = current
        baselineConnections = !recording
        if delta.sessions > 0 || !delta.groups.isEmpty {
            var bucket = history.connections?[slot] ?? DetailBucket()
            bucket.combine(delta)
            bucket.boundSize()
            if history.connections == nil { history.connections = [:] }
            history.connections?[slot] = bucket
            revision += 1
            pending = true
        }
        if pending, now.timeIntervalSince(lastCheckpoint) >= 60 {
            lastCheckpoint = now
            try flush()
        }
    }

    func flush() throws {
        if pending { try save(history) }
    }

    func summary(_ range: UsageRange, at now: Date = Date(), dimension: UsageDimension? = nil,
                 selected: String? = nil) -> UsageSummary {
        let end = Self.bucket(at: now) + Self.resolution
        let start = end - range.interval * range.count
        var result = Array(repeating: TrafficVolume(), count: range.count)
        for (time, volume) in history.buckets where time >= start && time < end {
            result[(time - start) / range.interval].add(volume)
        }
        var sessions = 0
        var ranking: [String: TrafficVolume] = [:]
        var selectedTraffic = selected.map { _ in Array(repeating: TrafficVolume(), count: range.count) }
        for buckets in [history.connections, history.hourlyConnections].compactMap({ $0 }) {
            for (time, bucket) in buckets where time >= start && time < end {
                sessions += bucket.sessions
                guard let dimension, let entries = bucket.groups[dimension] else { continue }
                for (name, volume) in entries { ranking[name, default: .init()].add(volume) }
                if let selected, let volume = entries[selected] { selectedTraffic?[(time - start) / range.interval].add(volume) }
            }
        }
        var breakdown = ranking.map { name, volume in UsageBreakdown(name: name, volume: volume) }
        breakdown.sort { lhs, rhs in
            let left = lhs.volume.total
            let right = rhs.volume.total
            return left == right ? lhs.name < rhs.name : left > right
        }
        return UsageSummary(start: Date(timeIntervalSince1970: TimeInterval(start)), buckets: result,
                            sessions: sessions, breakdown: breakdown, selectedBuckets: selectedTraffic)
    }

    private func save(_ next: History) throws {
        let data = try JSONEncoder().encode(next)
        try data.write(to: path, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
        history = next
        pending = false
        revision += 1
    }

    private func trim(around bucket: Int) {
        let before = history.buckets.count
        history.buckets = history.buckets.filter { $0.key > bucket - Self.retention && $0.key <= bucket }
        if history.buckets.count != before {
            revision += 1
            pending = true
        }
        let hourlyCutoff = (bucket - 86_400) / 3600 * 3600
        let retention = bucket - Self.retention
        if let samples = history.connections {
            for (time, sample) in samples where time < hourlyCutoff || time > bucket {
                history.connections?.removeValue(forKey: time)
                if time > retention, time < hourlyCutoff {
                    let hour = time / 3600 * 3600
                    var aggregate = history.hourlyConnections?[hour] ?? DetailBucket()
                    aggregate.combine(sample)
                    aggregate.boundSize()
                    if history.hourlyConnections == nil { history.hourlyConnections = [:] }
                    history.hourlyConnections?[hour] = aggregate
                }
                revision += 1
                pending = true
            }
        }
        if let hourly = history.hourlyConnections {
            let remaining = hourly.filter { $0.key + 3600 > retention && $0.key <= bucket }
            if hourly.count != remaining.count {
                history.hourlyConnections = remaining
                revision += 1
                pending = true
            }
        }
    }

    private static func bucket(at date: Date) -> Int {
        Int(date.timeIntervalSince1970 / Double(resolution)) * resolution
    }
}
