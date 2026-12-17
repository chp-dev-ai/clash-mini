import Darwin
import Foundation

struct HTTPError: LocalizedError {
    let code: Int
    var detail: String? = nil
    var errorDescription: String? {
        let message = String.localizedStringWithFormat(T("The core request failed (HTTP %lld)."), Int64(code))
        return detail.map { message + "\n" + $0 } ?? message
    }
}

@MainActor
final class Mihomo {
    struct Controller: Equatable {
        let port: Int
        let secret: String
    }
    var executable: URL
    let directory: URL
    private(set) var process: Process?
    private var tunSession: TUNSession?
    private var networkAuthorization: TUNSession?
    private var networkAuthorizationRequest: Task<TUNSession, Error>?
    private var stoppingTUNSession: TUNSession?
    private var tunMonitor: Task<Void, Never>?
    private var ordinaryLease: FileHandle?
    private var ordinaryOwnsLock = false
    private var logPipe: Pipe?
    private var logTask: Task<Void, Never>?
    private let session: URLSession
    private lazy var delaySession = Self.controllerSession()
    private var generation = 0
    private var starting = false
    private(set) var readyVersion: String?
    let defaultController: Controller
    var controller: Controller
    var apiPort: Int { controller.port }
    var secret: String { controller.secret }
    let mixedPort: Int
    var onLog: ((String) -> Void)?
    var onExit: ((Int32) -> Void)?

    init(executable: URL, directory: URL, reservedPorts: Set<Int> = []) throws {
        self.executable = executable
        self.directory = directory
        let controlPort = try Self.availablePort(excluding: reservedPorts)
        let defaults = Controller(port: controlPort, secret: Self.generatedToken())
        defaultController = defaults
        controller = defaults
        mixedPort = try Self.availablePort(excluding: reservedPorts.union([controlPort]))
        session = Self.controllerSession()
    }

    private static func controllerSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.connectionProxyDictionary = [
            "HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
            "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0
        ]
        return URLSession(configuration: configuration)
    }

    static func generatedToken() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "")
            + UUID().uuidString.replacingOccurrences(of: "-", with: "")
    }

    static func availablePort(excluding reserved: Set<Int>) throws -> Int {
        for _ in 0..<30 {
            let port = try freePort()
            if !reserved.contains(port) { return port }
        }
        throw POSIXError(.EADDRNOTAVAIL)
    }

    func controller(for options: KernelOptions?) -> Controller {
        Controller(port: options?.controlPort ?? defaultController.port,
                   secret: options?.accessToken ?? defaultController.secret)
    }

    private static func freePort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EADDRNOTAVAIL) }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                guard bind(fd, $0, size) == 0 else { return Int32(-1) }
                return getsockname(fd, $0, &size)
            }
        }
        guard result == 0 else { throw POSIXError(.EADDRNOTAVAIL) }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    var running: Bool { process?.isRunning == true || tunSession?.running == true }
    var privileged: Bool { tunSession != nil }
    var tunStillStopping: Bool { stoppingTUNSession?.stopping == true }
    var networkAuthorized: Bool { geteuid() == 0 || networkAuthorization?.authorized == true }

    func validate(_ file: URL) async throws {
        let binary = executable
        let folder = directory
        try await Task.detached {
            let process = Process()
            process.executableURL = binary
            process.arguments = ["-t", "-d", folder.path, "-f", file.path]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let deadline = DispatchWorkItem {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 25, execute: deadline)
            defer { deadline.cancel() }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            if process.terminationStatus != 0 {
                let output = String(decoding: data, as: UTF8.self)
                throw AppError(T("Mihomo rejected the configuration.") + "\n" + output.suffix(1500))
            }
        }.value
    }

    func prepareTUN(_ file: URL) async throws -> TUNSession {
        try await authorizeNetwork().prepare(configuration: file)
    }

    func authorizeNetwork() async throws -> TUNSession {
        if let authorization = networkAuthorization, authorization.authorized { return authorization }
        if let networkAuthorizationRequest { return try await networkAuthorizationRequest.value }
        networkAuthorization?.revoke()
        let request = Task { [executable, directory] in
            let authorization = try await TUNSession.authorize(executable: executable, directory: directory)
            if Task.isCancelled {
                authorization.revoke()
                throw CancellationError()
            }
            return authorization
        }
        networkAuthorizationRequest = request
        defer { networkAuthorizationRequest = nil }
        let authorization = try await request.value
        networkAuthorization = authorization
        return authorization
    }

    func start(_ file: URL, elevatedSession: TUNSession? = nil) async throws {
        do { try checkTUNStopped() }
        catch {
            elevatedSession?.stop()
            throw error
        }
        starting = true
        defer { starting = false }
        do {
            if let session = elevatedSession {
                tunSession = session
                try session.activate()
                tunMonitor = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        guard !Task.isCancelled, let self else { return }
                        if !session.running {
                            session.stop()
                            self.tunSession = nil
                            if !self.starting { self.onExit?(1) }
                            return
                        }
                    }
                }
            } else {
                try startUnprivileged(file)
            }
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(12)
            while running, clock.now < deadline {
                try Task.checkCancellation()
                if (elevatedSession != nil || ordinaryOwnsLock),
                   let version = (try? await get("/version", timeout: 1))?["version"] as? String, running {
                    readyVersion = version
                    return
                }
                if running { try await clock.sleep(for: .milliseconds(200)) }
            }
            throw AppError(T("Mihomo did not start. Check live diagnostics."))
        } catch {
            try await stop()
            throw error
        }
    }

    func startAfterTUN(_ file: URL) async throws {
        do {
            try await start(file)
        } catch {
            // Retry once after the previous session has released its listeners and routes.
            try await Task.sleep(for: .milliseconds(250))
            try await start(file)
        }
    }

    private func startUnprivileged(_ file: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", Self.ordinarySupervisor, "clash-mini-core",
                             directory.appendingPathComponent(".ordinary.lock").path,
                             executable.path, directory.path, file.path]
        let lease = Pipe()
        let pipe = Pipe()
        process.standardInput = lease
        process.standardOutput = pipe
        process.standardError = pipe
        ordinaryOwnsLock = false
        generation += 1
        let generation = generation
        process.terminationHandler = { [weak self] process in
            let status = process.terminationStatus
            Task { @MainActor in
                guard let self, self.generation == generation, !self.starting else { return }
                self.onExit?(status)
            }
        }
        try process.run()
        self.process = process
        ordinaryLease = lease.fileHandleForWriting
        logPipe = pipe
        logTask = Task { [weak self] in
            do {
                for try await line in pipe.fileHandleForReading.bytes.lines {
                    guard !Task.isCancelled, let self, self.generation == generation else { return }
                    if line == Self.ordinaryLockMessage {
                        self.ordinaryOwnsLock = true
                    } else {
                        self.onLog?(String(line.prefix(8192)))
                    }
                }
            } catch {}
        }
    }

    func stop() async throws {
        let active = process
        stopCoreNow()
        networkAuthorizationRequest?.cancel()
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(10)
        if let active {
            while active.isRunning, clock.now < deadline {
                try await clock.sleep(for: .milliseconds(50))
            }
            guard !active.isRunning else {
                throw AppError(T("Mihomo is still stopping. Try again shortly."))
            }
        }
        while tunStillStopping, clock.now < deadline {
            try await clock.sleep(for: .milliseconds(100))
        }
        try checkTUNStopped()
    }

    private func checkTUNStopped() throws {
        // A session can still own the configured ports after its lease was removed.
        guard !tunStillStopping else {
            throw AppError(T("The previous TUN session is still stopping. Try again shortly."))
        }
        stoppingTUNSession = nil
    }

    func stopNow() {
        stopCoreNow()
        networkAuthorization?.revoke()
        networkAuthorization = nil
    }

    func revokeNetworkAuthorization() {
        networkAuthorizationRequest?.cancel()
        networkAuthorizationRequest = nil
        networkAuthorization?.revoke()
        networkAuthorization = nil
    }

    private func stopCoreNow() {
        generation += 1
        readyVersion = nil
        tunMonitor?.cancel()
        tunMonitor = nil
        if let tunSession {
            tunSession.stop()
            stoppingTUNSession = tunSession
            self.tunSession = nil
        }
        try? ordinaryLease?.close()
        ordinaryLease = nil
        ordinaryOwnsLock = false
        process = nil
        logTask?.cancel()
        logTask = nil
        logPipe = nil
    }

    private static let ordinaryLockMessage = "clash-mini: ordinary core lock acquired"

    // The app owns the only writer. EOF also arrives if macOS kills it without running shutdown().
    private static let ordinarySupervisor = #"""
    umask 077
    exec 9>"$1" || exit 1
    exec 3<&0
    core=
    watcher=
    stopping=0
    cleanup() {
        trap '' HUP INT TERM
        if [ -n "$watcher" ]; then
            kill -TERM "$watcher" 2>/dev/null || true
            wait "$watcher" 2>/dev/null || true
        fi
        if [ -n "$core" ]; then
            kill -TERM "$core" 2>/dev/null || true
            for attempt in 1 2 3 4 5 6 7 8 9 10 11 12; do
                kill -0 "$core" 2>/dev/null || break
                /bin/sleep 0.25
            done
            kill -KILL "$core" 2>/dev/null || true
            wait "$core" 2>/dev/null || true
        fi
    }
    trap cleanup EXIT
    trap 'stopping=1' HUP INT TERM
    /usr/bin/lockf -t 5 9 </dev/null || exit $?
    [ "$stopping" = 0 ] || exit 0
    printf '%s\n' "\#(ordinaryLockMessage)" || exit 1
    "$2" -d "$3" -f "$4" </dev/null 3<&- 9>&- &
    core=$!
    trap 'exit 0' HUP INT TERM
    [ "$stopping" = 0 ] || exit 0
    supervisor=$$
    (
        IFS= read -r ignored <&3
        kill -TERM "$supervisor" 2>/dev/null || true
    ) 9>&- &
    watcher=$!
    wait "$core"
    result=$?
    core=
    exit "$result"
    """#

    private func request(_ path: String, method: String = "GET", body: [String: Any]? = nil) throws -> URLRequest {
        guard let url = URL(string: "http://127.0.0.1:\(apiPort)\(path)") else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    @discardableResult
    func get(_ path: String, method: String = "GET", body: [String: Any]? = nil,
             timeout: TimeInterval = 5) async throws -> [String: Any] {
        var request = try request(path, method: method, body: body)
        request.timeoutInterval = timeout
        return try await send(request, using: session)
    }

    private func send(_ request: URLRequest, using session: URLSession) async throws -> [String: Any] {
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        let object = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard (200...299).contains(status) else {
            let message = object["message"] as? String
            throw HTTPError(code: status, detail: message.map { String($0.prefix(1200)) })
        }
        return object
    }

    func proxyDelay(at path: String) async -> Int? {
        guard var request = try? request(path) else { return nil }
        request.timeoutInterval = 5
        // Slow probes use their own connections to the controller.
        return try? await send(request, using: delaySession)["delay"] as? Int
    }

    func apply(_ yaml: String) async throws {
        try await get("/configs?force=true", method: "PUT", body: ["payload": yaml])
    }

    func subscribe(_ wanted: String, receive: @escaping ([String: Any]) -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            guard let self, var request = try? self.request(wanted),
                  let url = request.url,
                  var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
            parts.scheme = "ws"
            request.url = parts.url
            let socket = self.session.webSocketTask(with: request)
            socket.resume()
            await withTaskCancellationHandler {
                defer { socket.cancel(with: .goingAway, reason: nil) }
                while !Task.isCancelled {
                    do {
                        let message = try await socket.receive()
                        let data: Data
                        switch message {
                        case .data(let value): data = value
                        case .string(let value): data = Data(value.utf8)
                        @unknown default: return
                        }
                        if let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { receive(value) }
                    } catch { return }
                }
            } onCancel: { socket.cancel(with: .goingAway, reason: nil) }
        }
    }

    static func segment(_ name: String) -> String {
        name.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? ""
    }
}
