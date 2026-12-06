import Foundation
import SystemConfiguration

@MainActor
final class SystemProxy {
    private struct Snapshot {
        let serviceID: String
        let old: [String: Any]
        let written: [String: Any]
    }

    private var snapshot: Snapshot?
    private var journal: URL?
    private var session: TUNSession?
    private var remoteChanges = false
    private var observer: SCDynamicStore?
    private var onChange: (() -> Void)?

    deinit {
        if let observer { SCDynamicStoreSetDispatchQueue(observer, nil) }
    }

    func observe(_ onChange: @escaping () -> Void) {
        self.onChange = onChange
        var context = SCDynamicStoreContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                            retain: nil, release: nil, copyDescription: nil)
        guard let store = SCDynamicStoreCreate(nil, "Clash Mini Proxy Status" as CFString, { _, _, context in
            guard let context else { return }
            MainActor.assumeIsolated { Unmanaged<SystemProxy>.fromOpaque(context).takeUnretainedValue().onChange?() }
        }, &context),
              SCDynamicStoreSetNotificationKeys(store, ["State:/Network/Global/Proxies"] as CFArray, nil),
              SCDynamicStoreSetDispatchQueue(store, .main) else { return }
        observer = store
    }

    var hasChanges: Bool { snapshot != nil || remoteChanges }

    func isEnabled(port: Int, options: SystemProxyOptions) -> Bool {
        guard let current = SCDynamicStoreCopyProxies(nil) as? [String: Any] else { return false }
        if options.mode == .pac {
            guard current["ProxyAutoConfigEnable"] as? Int == 1, let script = try? options.pacScript(port: port) else {
                return false
            }
            return current["ProxyAutoConfigJavaScript"] as? String == script
        }
        return ["HTTP", "HTTPS"].allSatisfy { prefix in
            current[prefix + "Enable"] as? Int == 1 &&
            current[prefix + "Proxy"] as? String == options.host &&
            current[prefix + "Port"] as? Int == port
        }
    }

    func enable(port: Int, options: SystemProxyOptions, using authorization: TUNSession?) throws {
        if let authorization {
            session = authorization
            remoteChanges = true
            let reply = try authorization.updateSystemProxy(.enable(port: port, options: options))
            remoteChanges = reply.hasChanges
            guard reply.succeeded else { throw failure() }
            return
        }
        try enableLocally(port: port, options: options)
    }

    private func enableLocally(port: Int, options: SystemProxyOptions) throws {
        let state = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
            ?? SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv6" as CFString) as? [String: Any]
        guard let id = state?["PrimaryService"] as? String else {
            throw AppError(T("No active network service was found."))
        }
        if let snapshot, snapshot.serviceID != id { try restore() }
        let previous = snapshot
        let preferences = try authorizedPreferences()
        guard SCPreferencesLock(preferences, false) else { throw failure() }
        defer { SCPreferencesUnlock(preferences) }
        guard let configuration = config(preferences, id) else { throw failure() }
        let current = SCNetworkProtocolGetConfiguration(configuration) as? [String: Any] ?? [:]
        let written = try Self.configuration(port: port, options: options)
        var updated = current
        for key in Self.managedKeys { updated[key] = written[key] }
        let original = previous?.old ?? current.filter { Self.managedKeys.contains($0.key) }
        try record(Snapshot(serviceID: id, old: original, written: written))
        do {
            try write(updated, to: configuration, preferences: preferences)
        } catch {
            if (try? write(current, to: configuration, preferences: preferences)) != nil { try record(previous) }
            throw error
        }
    }

    private static let managedKeys = [
        "HTTPEnable", "HTTPProxy", "HTTPPort", "HTTPSEnable", "HTTPSProxy", "HTTPSPort",
        "ProxyAutoConfigEnable", "ProxyAutoConfigJavaScript", "ProxyAutoConfigURLString", "ProxyAutoDiscoveryEnable",
        "ExceptionsList", "ExcludeSimpleHostnames"
    ]

    static func configuration(port: Int, options: SystemProxyOptions) throws -> [String: Any] {
        let manual = options.mode == .manual
        var values: [String: Any] = [
            "HTTPEnable": manual ? 1 : 0, "HTTPSEnable": manual ? 1 : 0,
            "ProxyAutoConfigEnable": manual ? 0 : 1, "ProxyAutoDiscoveryEnable": 0,
            "ExceptionsList": options.bypass.filter { $0 != "<local>" },
            "ExcludeSimpleHostnames": options.bypass.contains("<local>") ? 1 : 0
        ]
        if manual {
            for prefix in ["HTTP", "HTTPS"] {
                values[prefix + "Proxy"] = options.host
                values[prefix + "Port"] = port
            }
        } else {
            values["ProxyAutoConfigJavaScript"] = try options.pacScript(port: port)
        }
        return values
    }

    func restore() throws {
        if remoteChanges, let session {
            let reply = try session.updateSystemProxy(.restore)
            remoteChanges = reply.hasChanges
            guard reply.succeeded else { throw failure() }
        }
        guard let snapshot else { return }
        let preferences = try authorizedPreferences()
        guard SCPreferencesLock(preferences, false) else { throw failure() }
        defer { SCPreferencesUnlock(preferences) }
        guard let target = config(preferences, snapshot.serviceID) else { throw failure() }
        var current = SCNetworkProtocolGetConfiguration(target) as? [String: Any] ?? [:]
        for key in Self.managedKeys {
            let value = current[key] as? NSObject
            if value == snapshot.written[key] as? NSObject { current[key] = snapshot.old[key] }
        }
        try write(current, to: target, preferences: preferences)
        try record(nil)
    }

    private func authorizedPreferences() throws -> SCPreferences {
        guard geteuid() == 0, let preferences = SCPreferencesCreate(nil, "clash-min" as CFString, nil) else {
            throw failure()
        }
        SCPreferencesSynchronize(preferences)
        return preferences
    }

    private func config(_ preferences: SCPreferences, _ id: String) -> SCNetworkProtocol? {
        guard let service = SCNetworkServiceCopy(preferences, id as CFString) else { return nil }
        return SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeProxies)
    }

    private func write(_ values: [String: Any], to configuration: SCNetworkProtocol, preferences: SCPreferences) throws {
        guard SCNetworkProtocolSetConfiguration(configuration, values as CFDictionary),
              SCPreferencesCommitChanges(preferences),
              SCPreferencesApplyChanges(preferences) else { throw failure() }
    }

    private func failure() -> AppError {
        AppError(T("Could not change system proxy settings. Check macOS authorization."))
    }

    private func record(_ value: Snapshot?) throws {
        if let journal {
            if let value {
                let data = try PropertyListSerialization.data(fromPropertyList: [
                    "service": value.serviceID, "old": value.old, "written": value.written
                ], format: .binary, options: 0)
                try data.write(to: journal, options: .atomic)
            } else if FileManager.default.fileExists(atPath: journal.path) {
                try FileManager.default.removeItem(at: journal)
            }
        }
        snapshot = value
    }

    static func supervisorProxy(at directory: URL) throws -> SystemProxy {
        let proxy = SystemProxy()
        let journal = directory.appendingPathComponent("proxy-snapshot")
        proxy.journal = journal
        if FileManager.default.fileExists(atPath: journal.path) {
            let data = try Data(contentsOf: journal)
            let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            guard let service = plist?["service"] as? String,
                  let old = plist?["old"] as? [String: Any], let written = plist?["written"] as? [String: Any] else {
                throw proxy.failure()
            }
            proxy.snapshot = Snapshot(serviceID: service, old: old, written: written)
        }
        return proxy
    }

    func performSupervisorOperation(_ operation: NetworkProxyRequest.Operation) throws {
        switch operation {
        case let .enable(port, options):
            guard (1...65535).contains(port) else { throw failure() }
            try enableLocally(port: port, options: options)
        case .restore:
            try restore()
        }
    }
}
