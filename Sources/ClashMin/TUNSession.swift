import CryptoKit
import Darwin
import Foundation
import Security

struct NetworkProxyRequest: Codable {
    enum Operation: Codable {
        case enable(port: Int, options: SystemProxyOptions)
        case restore
    }

    struct Reply: Codable {
        let id: UUID
        let succeeded: Bool
        let hasChanges: Bool
    }

    static let domain = Data("clash-mini-network-proxy\n".utf8)
    static let maximumSize = 256 * 1024
    let id: UUID
    let operation: Operation

    func signed(using key: Curve25519.Signing.PrivateKey) throws -> Data {
        let payload = try Self.domain + JSONEncoder().encode(self)
        let signature = try key.signature(for: payload)
        return Data((signature.base64EncodedString() + "\n").utf8) + payload
    }

    static func decode(_ data: Data, publicKey: String) -> Self? {
        guard data.count <= maximumSize, let payload = TUNSession.verifiedPayload(data, publicKey: publicKey),
              payload.starts(with: domain) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: Data(payload.dropFirst(domain.count)))
    }
}

// The supervisor is scoped to the app process. It runs the staged Mihomo and handles signed proxy requests.
struct TUNSession {
    let lease: URL
    let supervisor: pid_t
    let stateFile: URL?
    private var request: Data?
    private var token: String?
    private var signingKey: Curve25519.Signing.PrivateKey?

    init(lease: URL, supervisor: pid_t, stateFile: URL? = nil) {
        self.lease = lease
        self.supervisor = supervisor
        self.stateFile = stateFile
    }

    var authorized: Bool {
        FileManager.default.fileExists(atPath: lease.path) && supervisorAlive &&
            (stateFile.map { FileManager.default.fileExists(atPath: $0.path) } ?? true)
    }
    private var supervisorAlive: Bool { kill(supervisor, 0) == 0 || errno == EPERM }
    private var state: String? {
        guard let stateFile, let value = try? String(contentsOf: stateFile, encoding: .utf8) else { return nil }
        return value.trimmingCharacters(in: .newlines)
    }
    var running: Bool {
        guard let token else { return supervisorAlive }
        return authorized && state != "failed \(token)"
    }
    var stopping: Bool {
        guard let token else { return supervisorAlive }
        return state == "busy \(token)"
    }
    private var startSignal: URL { lease.appendingPathExtension("start") }
    private var requestFile: URL { lease.appendingPathExtension("request") }

    func prepare(configuration: URL) throws -> Self {
        var prepared = self
        let token = UUID().uuidString
        var data = Data("\(token)\n".utf8)
        try data.append(Data(contentsOf: configuration))
        guard let signingKey else { throw AppError(T("macOS could not authorize the TUN session.")) }
        let signature = try signingKey.signature(for: data)
        var signedRequest = Data((signature.base64EncodedString() + "\n").utf8)
        signedRequest.append(data)
        prepared.request = signedRequest
        prepared.token = token
        return prepared
    }

    func activate() throws {
        if let request { try request.write(to: requestFile, options: .atomic) }
        try Data((token ?? "").utf8).write(to: startSignal, options: .withoutOverwriting)
    }

    func stop() {
        try? FileManager.default.removeItem(at: startSignal)
        try? FileManager.default.removeItem(at: requestFile)
        if stateFile == nil { try? FileManager.default.removeItem(at: lease) }
    }

    func revoke() {
        stop()
        try? FileManager.default.removeItem(at: lease)
    }

    func updateSystemProxy(_ operation: NetworkProxyRequest.Operation) throws -> NetworkProxyRequest.Reply {
        let failure = AppError(T("Could not change system proxy settings. Check macOS authorization."))
        guard authorized, let stateFile, let signingKey else { throw failure }
        let request = NetworkProxyRequest(id: UUID(), operation: operation)
        let data = try request.signed(using: signingKey)
        guard data.count <= NetworkProxyRequest.maximumSize else { throw failure }
        let requestURL = lease.appendingPathExtension("proxy")
        let replyURL = stateFile.deletingLastPathComponent().appendingPathComponent("proxy-reply")
        try data.write(to: requestURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: requestURL) }

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while authorized && clock.now < deadline {
            if let data = try? Data(contentsOf: replyURL),
               let reply = try? JSONDecoder().decode(NetworkProxyRequest.Reply.self, from: data),
               reply.id == request.id { return reply }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw failure
    }

    static func authorize(executable: URL, directory: URL) async throws -> Self {
        let resolved = executable.resolvingSymlinksInPath()
        let bundled = Bundle.main.resourceURL?.appendingPathComponent("mihomo").resolvingSymlinksInPath()
        let managed = directory.deletingLastPathComponent().appendingPathComponent("mihomo").resolvingSymlinksInPath()
        guard let resources = Bundle.main.resourceURL,
              validBundleSignature(),
              resolved == bundled || (resolved == managed && validCodeSignature(at: resolved)) else {
            throw AppError(T("TUN requires the signed Mihomo bundled with Clash Mini."))
        }
        let lease = directory.appendingPathComponent("tun-\(UUID().uuidString).lease")
        try Data().write(to: lease, options: .withoutOverwriting)
        let pid = getpid()
        let signingKey = Curve25519.Signing.PrivateKey()
        do {
            guard let verifier = Bundle.main.executableURL else {
                throw AppError(T("macOS could not authorize the TUN session."))
            }
            let arguments = [executable.path, try digest(executable),
                             resources.appendingPathComponent("GeoData").path, lease.path, String(pid),
                             verifier.path, try digest(verifier), signingKey.publicKey.rawRepresentation.base64EncodedString()]
            let (supervisor, stateFile) = try await Task.detached { try launchSupervisor(arguments) }.value
            var authorization = Self(lease: lease, supervisor: supervisor, stateFile: stateFile)
            authorization.signingKey = signingKey
            return authorization
        } catch {
            try? FileManager.default.removeItem(at: lease)
            throw error
        }
    }

    private static func validBundleSignature() -> Bool {
        validCodeSignature(at: Bundle.main.bundleURL)
    }

    private static func validCodeSignature(at url: URL) -> Bool {
        var code: SecStaticCode?
        let flags = SecCSFlags(rawValue: 0)
        guard SecStaticCodeCreateWithPath(url as CFURL, flags, &code) == errSecSuccess,
              let code else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), nil) == errSecSuccess
    }

    private static func digest(_ file: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
    }

    static func verifyRequest(publicKey: String, file: String) -> Bool {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: file)),
              let payload = verifiedPayload(data, publicKey: publicKey) else { return false }
        return !payload.starts(with: NetworkProxyRequest.domain)
    }

    static func verifiedPayload(_ data: Data, publicKey: String) -> Data? {
        guard let keyData = Data(base64Encoded: publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData),
              let headerEnd = data.firstIndex(of: 10),
              let signature = Data(base64Encoded: Data(data[..<headerEnd])) else { return nil }
        let payload = Data(data[(headerEnd + 1)...])
        return key.isValidSignature(signature, for: payload) ? payload : nil
    }

    @MainActor static func handleProxyRequest(publicKey: String, requestPath: String, workPath: String) -> Bool {
        guard geteuid() == 0 else { return false }
        let fd = open(requestPath, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return false }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let bytes = try? file.read(upToCount: NetworkProxyRequest.maximumSize + 1),
              let request = NetworkProxyRequest.decode(bytes, publicKey: publicKey) else { return false }

        let work = URL(fileURLWithPath: workPath, isDirectory: true)
        let directory = work.appendingPathComponent("core", isDirectory: true)
        let marker = directory.appendingPathComponent("used/proxy-" + request.id.uuidString)
        guard let proxy = try? SystemProxy.supervisorProxy(at: directory),
              mkdir(marker.path, 0o700) == 0 else { return false }
        let succeeded = (try? proxy.performSupervisorOperation(request.operation)) != nil
        let reply = NetworkProxyRequest.Reply(id: request.id, succeeded: succeeded, hasChanges: proxy.hasChanges)
        let replyURL = work.appendingPathComponent("proxy-reply")
        do {
            let data = try JSONEncoder().encode(reply)
            let staged = directory.appendingPathComponent("proxy-reply")
            try data.write(to: staged, options: .atomic)
            guard chmod(staged.path, 0o644) == 0, rename(staged.path, replyURL.path) == 0 else { return false }
            return true
        } catch { return false }
    }

    @MainActor static func restoreSupervisorProxy(workPath: String) -> Bool {
        guard geteuid() == 0 else { return false }
        let directory = URL(fileURLWithPath: workPath, isDirectory: true).appendingPathComponent("core", isDirectory: true)
        guard let proxy = try? SystemProxy.supervisorProxy(at: directory) else { return false }
        return (try? proxy.restore()) != nil
    }

    static func spawnSupervisor(stableBinary: String, workPath: String,
                                leasePath: String, clientPID: String, publicKey: String) -> pid_t? {
        var isDirectory: ObjCBool = false
        guard let client = pid_t(clientPID), client > 1, !publicKey.isEmpty,
              FileManager.default.isExecutableFile(atPath: stableBinary),
              FileManager.default.fileExists(atPath: leasePath),
              FileManager.default.fileExists(atPath: workPath, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }

        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&attributes) }

        var defaultSignals = sigset_t()
        var signalMask = sigset_t()
        sigfillset(&defaultSignals)
        sigemptyset(&signalMask)
        let flags = Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT)
        guard posix_spawnattr_setflags(&attributes, flags) == 0,
              posix_spawnattr_setsigdefault(&attributes, &defaultSignals) == 0,
              posix_spawnattr_setsigmask(&attributes, &signalMask) == 0 else { return nil }

        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return nil }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0 else {
            return nil
        }

        let arguments = ["/bin/sh", "-c", supervisorScript, "clash-mini-tun-supervisor",
                         stableBinary, workPath, leasePath, clientPID, publicKey]
        let environment = ["PATH=/usr/bin:/bin:/usr/sbin:/sbin"]
        var argv = arguments.map { strdup($0) } + [nil]
        var envp = environment.map { strdup($0) } + [nil]
        defer {
            for pointer in argv { free(pointer) }
            for pointer in envp { free(pointer) }
        }
        guard argv.dropLast().allSatisfy({ $0 != nil }), envp.dropLast().allSatisfy({ $0 != nil }) else { return nil }

        var pid: pid_t = 0
        guard posix_spawn(&pid, "/bin/sh", &actions, &attributes, &argv, &envp) == 0, pid > 1 else { return nil }
        return pid
    }

    private static func launchSupervisor(_ arguments: [String]) throws -> (pid_t, URL) {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", authorizationScript, "--", launchScript] + arguments
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let reply = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0, let session = parseSupervisorReply(reply) else {
            if reply.contains("(-128)") { throw AppError(T("Network authorization was cancelled.")) }
            throw AppError(T("macOS could not authorize the network session."))
        }
        return session
    }

    static func parseSupervisorReply(_ reply: String) -> (pid_t, URL)? {
        // AppleScript can convert the shell output's line breaks to carriage returns.
        let fields = reply.split(whereSeparator: \.isWhitespace)
        guard fields.count == 2, let pid = pid_t(fields[0]), pid > 1 else { return nil }
        let directory = URL(fileURLWithPath: String(fields[1]), isDirectory: true)
        let prefix = "clash-mini-tun."
        guard directory.deletingLastPathComponent().path == "/private/var/tmp",
              directory.lastPathComponent.hasPrefix(prefix),
              directory.lastPathComponent.dropFirst(prefix.count).count == 8 else { return nil }
        return (pid, directory.appendingPathComponent("state"))
    }

    private static let authorizationScript = """
    on run values
        set commandLine to "/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/sh -c " & quoted form of item 1 of values & " clash-mini-tun"
        repeat with inputValue in items 2 thru -1 of values
            set commandLine to commandLine & " " & quoted form of (contents of inputValue)
        end repeat
        do shell script commandLine with administrator privileges
    end run
    """

    private static let launchScript = #"""
    set -eu
    umask 077
    binary=$1 binary_digest=$2 geo=$3 lease=$4 client=$5 verifier=$6 verifier_digest=$7 public_key=$8
    [ -f "$lease" ] && kill -0 "$client" 2>/dev/null || exit 1
    work=$(/usr/bin/mktemp -d /private/var/tmp/clash-mini-tun.XXXXXXXX)
    trap '/bin/rm -rf -- "$work"' EXIT
    /bin/mkdir "$work/core"
    /bin/mkdir "$work/core/used"
    core_store="/Library/Application Support/clash-mini-tun"
    /bin/mkdir -p "$core_store"
    /usr/sbin/chown root:wheel "$core_store"
    /bin/chmod 0755 "$core_store"
    stable_binary="$core_store/mihomo"
    current_digest=$(/usr/bin/shasum -a 256 "$stable_binary" 2>/dev/null || true)
    if [ "${current_digest%% *}" != "$binary_digest" ]; then
        staged_tmp=$(/usr/bin/mktemp "$core_store/mihomo.XXXXXXXX")
        /bin/cp "$binary" "$staged_tmp"
        staged_binary=$(/usr/bin/shasum -a 256 "$staged_tmp")
        [ "${staged_binary%% *}" = "$binary_digest" ] || { /bin/rm -f -- "$staged_tmp"; exit 1; }
        /usr/sbin/chown root:wheel "$staged_tmp"
        /bin/chmod 0755 "$staged_tmp"
        /bin/mv -f "$staged_tmp" "$stable_binary"
    fi
    /bin/cp "$verifier" "$work/core/verify-request"
    staged_verifier=$(/usr/bin/shasum -a 256 "$work/core/verify-request")
    [ "${staged_verifier%% *}" = "$verifier_digest" ] || exit 1
    for name in country.mmdb geoip.metadb geoip.dat geosite.dat ASN.mmdb; do
        /bin/cp "$geo/$name" "$work/core/$name"
    done
    /bin/chmod 0711 "$work"
    printf 'idle\n' > "$work/state.next"
    /bin/chmod 0644 "$work/state.next"
    /bin/mv -f "$work/state.next" "$work/state"
    supervisor=$("$work/core/verify-request" --spawn-tun-supervisor "$stable_binary" "$work" "$lease" "$client" "$public_key")
    [ -n "$supervisor" ] || exit 1
    trap - EXIT
    printf '%s\t%s\n' "$supervisor" "$work"
    """#

    private static let supervisorScript = #"""
    set -eu
    umask 077
    stable_binary=$1 work=$2 lease=$3 client=$4 public_key=$5
    publish() {
        printf '%s\n' "$1" > "$work/state.next"
        /bin/chmod 0644 "$work/state.next"
        /bin/mv -f "$work/state.next" "$work/state"
    }
    core=
    stop_core() {
        if [ -n "$core" ] && kill -0 "$core" 2>/dev/null; then
            kill -TERM "$core" 2>/dev/null || true
            for attempt in 1 2 3 4 5 6 7 8 9 10 11 12; do
                kill -0 "$core" 2>/dev/null || break
                /bin/sleep 0.25
            done
            kill -KILL "$core" 2>/dev/null || true
            wait "$core" 2>/dev/null || true
        fi
        core=
        /bin/rm -f -- "$work/core/request" "$work/core/active.yaml"
    }
    cleanup() {
        stop_core
        if [ -f "$work/core/proxy-snapshot" ]; then
            "$work/core/verify-request" --restore-supervisor-proxy "$work" || return
        fi
        /bin/rm -rf -- "$work"
    }
    trap cleanup EXIT
    trap 'exit 1' INT TERM HUP
    session_alive() { [ -f "$lease" ] && kill -0 "$client" 2>/dev/null; }
    proxy_request() {
        if [ -f "$lease.proxy" ]; then
            "$work/core/verify-request" --apply-supervisor-proxy "$public_key" "$lease.proxy" "$work" || true
        fi
    }
    current_token() { /bin/cat "$lease.start" 2>/dev/null || true; }
    start_core() {
        [ "$(current_token)" = "$token" ] || return 1
        [ -f "$lease.request" ] && [ ! -L "$lease.request" ] || return 1
        /bin/cp "$lease.request" "$work/core/request" || return 1
        "$work/core/verify-request" --verify-tun-request "$public_key" "$work/core/request" || return 1
        requested_token=$(/usr/bin/sed -n '2p' "$work/core/request") || return 1
        [ "$requested_token" = "$token" ] || return 1
        /bin/mkdir "$work/core/used/$token" 2>/dev/null || return 1
        /usr/bin/tail -n +3 "$work/core/request" > "$work/core/active.yaml" || return 1
        [ "$(current_token)" = "$token" ] && session_alive || return 1
        "$stable_binary" -d "$work/core" -f "$work/core/active.yaml" &
        core=$!
    }
    while session_alive; do
        proxy_request
        token=$(current_token)
        case "$token" in ''|*[!0123456789ABCDEF-]*) /bin/sleep 0.15; continue ;; esac
        publish "busy $token"
        if start_core; then
            while session_alive && [ "$(current_token)" = "$token" ] && kill -0 "$core" 2>/dev/null; do
                proxy_request
                /bin/sleep 0.2
            done
        fi
        stop_core
        if [ "$(current_token)" = "$token" ]; then
            publish "failed $token"
            while session_alive && [ "$(current_token)" = "$token" ]; do proxy_request; /bin/sleep 0.2; done
        fi
        publish idle
    done
    """#
}
