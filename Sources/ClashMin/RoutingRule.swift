import Foundation

struct RoutingRule: Equatable, Identifiable {
    struct ID: Hashable {
        let index: Int
        let type: String
        let payload: String
        let policy: String
    }

    struct Statistics: Equatable {
        let enabled: Bool
        let hits: Int64
        let misses: Int64
        let lastHit: Date?

        var total: Int64 {
            let (value, overflow) = hits.addingReportingOverflow(misses)
            return overflow ? Int64.max : value
        }

        var fraction: Double {
            total > 0 ? Double(hits) / (Double(hits) + Double(misses)) : 0
        }

        private static let seconds = ISO8601DateFormatter()
        private static let fractionalSeconds: ISO8601DateFormatter = {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return formatter
        }()

        init?(_ data: [String: Any]) {
            guard let disabled = data["disabled"] as? Bool,
                  let hits = data["hitCount"] as? Int64, hits >= 0,
                  let misses = data["missCount"] as? Int64, misses >= 0 else { return nil }
            self.enabled = !disabled
            self.hits = hits
            self.misses = misses
            if hits > 0, let stamp = data["hitAt"] as? String,
               let date = Self.fractionalSeconds.date(from: stamp) ?? Self.seconds.date(from: stamp),
               date.timeIntervalSince1970 > 0 {
                lastHit = date
            } else {
                lastHit = nil
            }
        }
    }

    let id: ID
    let statistics: Statistics?
    var title: String { id.payload.isEmpty ? id.type : id.payload }

    init?(_ data: [String: Any]) {
        guard let index = data["index"] as? Int, (0..<Int.max).contains(index),
              let type = data["type"] as? String,
              let policy = data["proxy"] as? String else { return nil }
        id = ID(index: index, type: type, payload: data["payload"] as? String ?? "", policy: policy)
        statistics = (data["extra"] as? [String: Any]).flatMap(Statistics.init)
    }

    func matches(_ query: String) -> Bool {
        query.isEmpty || [id.type, id.payload, id.policy, String(id.index + 1)].contains {
            $0.localizedCaseInsensitiveContains(query)
        }
    }
}
