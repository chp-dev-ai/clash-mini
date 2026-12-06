import Darwin
import Foundation

struct SubscriptionOptions: Codable, Equatable {
    var homepage: URL?
    var ageKey: String?
    var authorization: String?
    var userAgent: String?
    var useProxy = false
    var automatic = false
    var intervalMinutes = 1440
    var fixedInterval = false
    var timeout: Int?

    func validate() throws {
        guard (1...525_600).contains(intervalMinutes), timeout.map({ (1...300).contains($0) }) ?? true else {
            throw AppError(T("Enter a valid update interval and a timeout from 1 to 300 seconds."))
        }
        guard [authorization, userAgent].compactMap({ $0 }).allSatisfy({
            $0.utf8.count <= 4096 && $0.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
        }) else { throw AppError(T("Enter a single line for the subscription request headers.")) }
        if let ageKey { _ = try SubscriptionDownload.identities(ageKey) }
    }

    static func url(_ text: String) throws -> URL {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host, !host.isEmpty else {
            throw AppError(T("Enter an HTTP or HTTPS URL."))
        }
        return url
    }
}

struct SubscriptionDownload {
    let yaml: String
    let usage: SubscriptionUsage?
    let homepage: URL?
    let intervalMinutes: Int?

    private static let limit = 16 * 1024 * 1024

    static func fetch(_ url: URL, options: SubscriptionOptions, proxyPort: Int) async throws -> Self {
        try options.validate()
        let config = URLSessionConfiguration.ephemeral
        let timeout = TimeInterval(options.timeout ?? 20)
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.httpShouldSetCookies = false
        var proxies: [String: Any] = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
                                      "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0]
        if options.useProxy {
            guard proxyPort > 0 else { throw AppError(T("Start Mihomo with a mixed or HTTP port to update this subscription through the proxy.")) }
            proxies.merge(["HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": proxyPort,
                           "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": proxyPort]) { _, new in new }
        }
        config.connectionProxyDictionary = proxies
        let session = URLSession(configuration: config, delegate: SubscriptionRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue(options.userAgent ?? "clash-min/1.0 (mihomo)", forHTTPHeaderField: "User-Agent")
        request.setValue(options.authorization, forHTTPHeaderField: "Authorization")
        let (bytes, response) = try await session.bytes(for: request)
        let http = response as? HTTPURLResponse
        guard let http, (200...299).contains(http.statusCode) else {
            throw AppError(String.localizedStringWithFormat(T("Subscription download failed (HTTP %lld)."), Int64(http?.statusCode ?? 500)))
        }
        var contents = Data()
        for try await byte in bytes {
            guard contents.count < limit else { throw AppError(T("The configuration exceeds 16 MB.")) }
            contents.append(byte)
        }
        let plaintext = try await decrypt(contents, key: options.ageKey)
        guard let yaml = String(data: plaintext, encoding: .utf8) else {
            throw AppError(T("The configuration must be UTF-8 YAML under 16 MB."))
        }
        _ = try Configuration.mapping(yaml)
        let interval = http.value(forHTTPHeaderField: "profile-update-interval").flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        return Self(yaml: yaml, usage: SubscriptionUsage(http.value(forHTTPHeaderField: "subscription-userinfo")),
                    homepage: http.value(forHTTPHeaderField: "profile-web-page-url").flatMap { try? SubscriptionOptions.url($0) },
                    intervalMinutes: interval.flatMap { $0.isFinite && $0 > 0 ? Int(min(525_600, ceil($0 * 60))) : nil })
    }

    fileprivate static func identities(_ input: String) throws -> String {
        let values = input.split { $0.isWhitespace || $0 == "," }
        guard !values.isEmpty, input.utf8.count <= 4096, values.allSatisfy({
            ($0.hasPrefix("AGE-SECRET-KEY-1") || $0.hasPrefix("AGE-SECRET-KEY-PQ-1")) &&
            $0.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || $0 == 45 }
        }) else { throw AppError(T("Enter a valid Age secret key.")) }
        return values.joined(separator: "\n") + "\n"
    }

    private static func decrypt(_ contents: Data, key: String?) async throws -> Data {
        let header = String(decoding: contents.prefix(256), as: UTF8.self)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        guard header.hasPrefix("-----BEGIN AGE ENCRYPTED FILE-----") || header.hasPrefix("age-encryption.org/v1") else { return contents }
        guard let key else { throw AppError(T("This subscription requires an Age secret key.")) }
        let identity = try identities(key)
        guard let binary = Bundle.main.resourceURL?.appendingPathComponent("age"),
              FileManager.default.isExecutableFile(atPath: binary.path) else { throw AppError(T("The bundled Age tool is unavailable.")) }
        return try await Task.detached {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: folder) }
            let input = folder.appendingPathComponent("subscription.age")
            try contents.write(to: input)
            let process = Process()
            process.executableURL = binary
            process.arguments = ["--decrypt", "-i", "-", input.path]
            process.environment = ["PATH": "/usr/bin:/bin"]
            let inputPipe = Pipe()
            let output = Pipe()
            process.standardInput = inputPipe
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            let deadline = DispatchWorkItem { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: deadline)
            defer {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                process.waitUntilExit()
                deadline.cancel()
            }
            try inputPipe.fileHandleForWriting.write(contentsOf: Data(identity.utf8))
            try inputPipe.fileHandleForWriting.close()
            var decrypted = Data()
            while let chunk = try output.fileHandleForReading.read(upToCount: 65_536), !chunk.isEmpty {
                guard decrypted.count + chunk.count <= limit else { throw AppError(T("The configuration exceeds 16 MB.")) }
                decrypted.append(chunk)
            }
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw AppError(T("Could not decrypt the subscription with the supplied Age key.")) }
            return decrypted
        }.value
    }
}

private final class SubscriptionRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let target = request.url, ["http", "https"].contains(target.scheme?.lowercased() ?? "") else {
            completionHandler(nil)
            return
        }
        var next = request
        let original = response.url
        if original?.scheme != target.scheme || original?.host != target.host || original?.port != target.port {
            next.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        completionHandler(next)
    }
}
