import Foundation

public enum ControlServerError: Error, Equatable {
    case socketPathTooLong(String)
    /// Another process (most likely another copy of the app) is already answering on this socket.
    case alreadyRunning
    case system(String, Int32)
}

/// Listens on a Unix domain socket for Artemis's JSON-lines requests and runs the host's tools.
///
/// Wire format, one JSON object per line each way:
/// - request:  `{"id": any, "token": "<hex>", "method": "verify_connection|search_tools|get_tool_schema|invoke_tool", "params": {...}}`
/// - response: `{"id": any, "ok": true, "result": {...}}` or `{"id": any, "ok": false, "error": {"code": "...", "message": "..."}}`
///
/// Guards, in order: the socket's folder is 0700 and the socket 0600, the peer must be `expectedUID` (getpeereid),
/// the token must match the one written 0600 beside the socket at `start()` (a new one every launch), and the host's
/// switch must be on. An flock on `<name>.lock` beside the socket keeps a second copy of the app from taking over.
public final class ControlServer: @unchecked Sendable {
    public struct Configuration {
        public var socketURL: URL
        public var appName: String
        public var appVersion: String
        public var expectedUID: uid_t
        /// The host's "Artemis" switch in Settings. When it returns false every request gets `switch_off`.
        public var isEnabled: @MainActor () -> Bool

        public init(socketURL: URL, appName: String, appVersion: String, expectedUID: uid_t = getuid(),
                    isEnabled: @escaping @MainActor () -> Bool) {
            self.socketURL = socketURL
            self.appName = appName
            self.appVersion = appVersion
            self.expectedUID = expectedUID
            self.isEnabled = isEnabled
        }
    }

    public let configuration: Configuration
    private let registry: ToolRegistry
    private let audit: AuditLog
    private let lock = NSLock()
    private var listener: DispatchSourceRead?
    private var token = ""
    private var lockFD: Int32 = -1
    private let counters = NSLock()
    private var activeConnections = 0
    private var refusalsSinceLastEntry = 0
    private static let maxLineBytes = 1 << 20
    /// Connections served at once; any more are closed as soon as they are accepted.
    public static let maxConnections = 8

    /// The folder every Artemis file of a host lives in: `<data folder>/artemis/`. `start()` keeps it at 0700.
    public static func artemisDirectory(in dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent("artemis", isDirectory: true)
    }

    /// The token file sits beside the socket with the same name: `artemis.sock` → `artemis.token`.
    public var tokenFileURL: URL { configuration.socketURL.deletingPathExtension().appendingPathExtension("token") }
    /// Held with flock while the server runs: `artemis.sock` → `artemis.lock`. Left in place at stop, on purpose.
    public var lockFileURL: URL { configuration.socketURL.deletingPathExtension().appendingPathExtension("lock") }

    public init(configuration: Configuration, registry: ToolRegistry, audit: AuditLog) {
        self.configuration = configuration
        self.registry = registry
        self.audit = audit
    }

    deinit { stop() }

    public func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard listener == nil else { return }
        let path = configuration.socketURL.path
        guard path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else { throw ControlServerError.socketPathTooLong(path) }

        try Self.securePrivateDirectory(configuration.socketURL.deletingLastPathComponent())
        let heldLock = try Self.takeLock(lockFileURL.path)
        let fd: Int32
        let newToken: String
        do {
            // Holding the lock means any socket here is a dead copy's; still refuse one that answers (a build without the lock).
            if FileManager.default.fileExists(atPath: path) {
                if Self.canConnect(path) { throw ControlServerError.alreadyRunning }
                unlink(path)
            }
            newToken = Self.makeToken()
            try Self.writePrivately(newToken + "\n", to: tokenFileURL)

            fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { throw ControlServerError.system("socket", errno) }
            let bound = withSocketAddress(path) { bind(fd, $0, $1) }
            guard bound == 0 else { let code = errno; close(fd); throw ControlServerError.system("bind", code) }
            // The window between bind and chmod is covered by the 0700 folder and the peer-uid check.
            guard chmod(path, 0o600) == 0, listen(fd, 16) == 0 else { let code = errno; close(fd); unlink(path); throw ControlServerError.system("listen", code) }
        } catch {
            close(heldLock)
            throw error
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        lockFD = heldLock

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "ControlServer.accept"))
        source.setEventHandler { [weak self] in self?.acceptPending(fd) }
        source.setCancelHandler { close(fd) }
        source.resume()
        listener = source
        token = newToken
    }

    /// Stops listening and removes the socket and token file. Safe to call more than once.
    public func stop() {
        lock.lock()
        defer { lock.unlock() }
        guard let source = listener else { return }
        source.cancel()
        listener = nil
        token = ""
        unlink(configuration.socketURL.path)
        unlink(tokenFileURL.path)
        close(lockFD)
        lockFD = -1
        flushRefusals()
    }

    // MARK: - Connections

    private func acceptPending(_ listenFD: Int32) {
        while true {
            let client = accept(listenFD, nil, nil)
            guard client >= 0 else { return }
            let admitted = counters.withLock {
                guard activeConnections < Self.maxConnections else { return false }
                activeConnections += 1
                return true
            }
            guard admitted else { close(client); continue }
            _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
            var on: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            var idle = timeval(tv_sec: 300, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &idle, socklen_t(MemoryLayout<timeval>.size))
            DispatchQueue.global().async { [weak self] in
                self?.serve(client)
                close(client)
                self?.counters.withLock { self?.activeConnections -= 1 }
            }
        }
    }

    private func serve(_ client: Int32) {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(client, &uid, &gid) == 0, uid == configuration.expectedUID else {
            recordRefusal("peer_refused")
            send(Self.encode(id: .null, failure: Failure("peer_refused", "This socket only answers the user who runs \(configuration.appName).")), to: client)
            return
        }
        var buffer = Data()
        while let line = Self.readLine(client, buffer: &buffer) {
            let box = ReplyBox()
            let done = DispatchSemaphore(value: 0)
            Task { @MainActor in
                box.reply = await self.respond(to: line)
                done.signal()
            }
            done.wait()
            guard send(box.reply, to: client) else { return }
        }
    }

    @discardableResult
    private func send(_ line: String, to client: Int32) -> Bool {
        let data = Data((line + "\n").utf8)
        return data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let sent = write(client, raw.baseAddress! + offset, raw.count - offset)
                guard sent > 0 else { return false }
                offset += sent
            }
            return true
        }
    }

    private static func readLine(_ fd: Int32, buffer: inout Data) -> String? {
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                buffer.removeSubrange(buffer.startIndex...newline)
                return String(decoding: line, as: UTF8.self)
            }
            guard buffer.count < maxLineBytes else { return nil }
            let count = read(fd, &chunk, chunk.count)
            guard count > 0 else { return nil }
            buffer.append(contentsOf: chunk[0..<count])
        }
    }

    // MARK: - Requests

    private struct Request: Decodable {
        let id: JSON?
        let token: String?
        let method: String
        let params: [String: JSON]?
    }

    private struct Failure: Error {
        let code: String
        let message: String
        init(_ code: String, _ message: String) { self.code = code; self.message = message }
    }

    private final class ReplyBox: @unchecked Sendable { var reply = "" }

    @MainActor
    private func respond(to line: String) async -> String {
        guard let request = try? JSONDecoder().decode(Request.self, from: Data(line.utf8)) else {
            recordRefusal("bad_request")
            return Self.encode(id: .null, failure: Failure("bad_request", "Each line must be a JSON object with a method."))
        }
        let id = request.id ?? .null
        guard Self.tokensMatch(request.token, currentToken()) else {
            recordRefusal("token_refused")
            return Self.encode(id: id, failure: Failure("token_refused", "Missing or wrong token. Read it again from \(tokenFileURL.lastPathComponent); it changes every launch."))
        }
        let params = request.params ?? [:]
        let auditedTool = request.method == "invoke_tool" ? (params["name"]?.stringValue ?? "invoke_tool") : request.method
        let auditedArguments = Redactor.redactForAudit(request.method == "invoke_tool" ? (params["arguments"] ?? .null) : .object(params))
        let result: Result<(JSON, String), Failure>
        if !configuration.isEnabled() {
            result = .failure(Failure("switch_off", "Assistant access is switched off in \(configuration.appName) Settings."))
        } else {
            do { result = .success(try await perform(request.method, params)) }
            catch let failure as Failure { result = .failure(failure) }
            catch { result = .failure(Failure("tool_error", "the tool failed")) }
        }
        flushRefusals()
        switch result {
        case .success(let (value, code)):
            audit.record(AuditEntry(tool: auditedTool, arguments: auditedArguments, resultCode: code))
            return Self.encode(["id": id, "ok": true, "result": Redactor.redact(value)])
        case .failure(let failure):
            audit.record(AuditEntry(tool: auditedTool, arguments: auditedArguments, resultCode: failure.code))
            return Self.encode(id: id, failure: failure)
        }
    }

    /// Callers that never got past the peer or token check get one audit line (no arguments, nothing they sent),
    /// then only a count, written as one `refused_repeated` line before the next authenticated entry or at stop.
    private func recordRefusal(_ code: String) {
        let isFirst = counters.withLock {
            refusalsSinceLastEntry += 1
            return refusalsSinceLastEntry == 1
        }
        if isFirst { audit.record(AuditEntry(tool: "-", arguments: .null, resultCode: code)) }
    }

    private func flushRefusals() {
        let repeated = counters.withLock {
            defer { refusalsSinceLastEntry = 0 }
            return refusalsSinceLastEntry - 1
        }
        if repeated > 0 { audit.record(AuditEntry(tool: "-", arguments: ["count": .number(Double(repeated))], resultCode: "refused_repeated")) }
    }

    @MainActor
    private func perform(_ method: String, _ params: [String: JSON]) async throws -> (JSON, String) {
        switch method {
        case "verify_connection":
            return (["app": .string(configuration.appName), "version": .string(configuration.appVersion),
                     "artemis_enabled": true, "tool_count": .number(Double(registry.tools.count))], "ok")
        case "search_tools":
            return (["tools": .array(try search(params).map(Self.summary))], "ok")
        case "get_tool_schema":
            let tool = try lookUp(params["name"])
            return (["name": .string(tool.name), "description": .string(tool.description),
                     "input_schema": tool.inputSchema, "may_need_confirmation": .bool(tool.mayNeedConfirmation)], "ok")
        case "invoke_tool":
            let tool = try lookUp(params["name"])
            let arguments = params["arguments"]?.objectValue ?? [:]
            if case .array(let required)? = tool.inputSchema["required"] {
                for case .string(let key) in required where arguments[key] == nil {
                    throw Failure("bad_request", "Missing argument \"\(key)\" for \(tool.name).")
                }
            }
            for (key, value) in arguments where Self.isNameLikeKey(key) {
                if let text = value.stringValue, text.unicodeScalars.contains(where: Self.isDisallowedInName) {
                    throw Failure("bad_request", "Argument \"\(key)\" contains control or text-direction characters.")
                }
            }
            do {
                switch try await tool.run(arguments) {
                case .ok(let content):
                    return (["status": "ok", "content": content], "ok")
                case .needsConfirmation(let pending):
                    return (["status": "needs_confirmation",
                             "pending": ["id": .string(pending.id), "summary": .string(pending.summary)],
                             "message": .string("Nothing was done yet. The user confirms this in \(configuration.appName).")],
                            "needs_confirmation")
                }
            } catch let error as ToolError {
                throw Failure("tool_error", error.message)
            }
        default:
            throw Failure("unknown_method", "Unknown method \(method). Use verify_connection, search_tools, get_tool_schema or invoke_tool.")
        }
    }

    @MainActor
    private func lookUp(_ name: JSON?) throws -> ControlTool {
        guard let name = name?.stringValue else { throw Failure("bad_request", "Pass the tool's name.") }
        guard let tool = registry.tools[name] else { throw Failure("unknown_tool", "No tool named \(name). Try search_tools.") }
        return tool
    }

    @MainActor
    private func search(_ params: [String: JSON]) throws -> [ControlTool] {
        var limit = 10
        if case .number(let value)? = params["limit"] { limit = max(1, min(100, Int(value))) }
        let tools = registry.sortedTools
        if let pattern = params["pattern"]?.stringValue, !pattern.isEmpty {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                throw Failure("bad_request", "Pattern is not a valid regular expression.")
            }
            let matches = tools.filter { tool in
                [tool.name, tool.description].contains { regex.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
            }
            return Array(matches.prefix(limit))
        }
        let terms = (params["query"]?.stringValue ?? "").lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return Array(tools.prefix(limit)) }
        let scored = tools.map { tool -> (ControlTool, Int) in
            let name = tool.name.lowercased(), description = tool.description.lowercased()
            return (tool, terms.reduce(0) { $0 + (name.contains($1) ? 2 : 0) + (description.contains($1) ? 1 : 0) })
        }
        return scored.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 || ($0.1 == $1.1 && $0.0.name < $1.0.name) }.prefix(limit).map(\.0)
    }

    private static func summary(_ tool: ControlTool) -> JSON {
        ["name": .string(tool.name), "description": .string(tool.description), "may_need_confirmation": .bool(tool.mayNeedConfirmation)]
    }

    // MARK: - Helpers

    private func currentToken() -> String {
        lock.lock()
        defer { lock.unlock() }
        return token
    }

    /// Names and titles end up in the app's UI, including the confirmation the user reads before approving a pending
    /// item, so a direction override there could make one item look like another.
    static func isNameLikeKey(_ key: String) -> Bool {
        let lowered = key.lowercased()
        return lowered.contains("name") || lowered.contains("title")
    }

    static func isDisallowedInName(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069, 0x2028, 0x2029: return true
        default: return scalar.properties.generalCategory == .control
        }
    }

    private static func tokensMatch(_ given: String?, _ expected: String) -> Bool {
        guard let given, !expected.isEmpty else { return false }
        let a = Array(given.utf8), b = Array(expected.utf8)
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private static func encode(_ value: JSON) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? #"{"ok":false}"#
    }

    private static func encode(id: JSON, failure: Failure) -> String {
        encode(["id": id, "ok": false, "error": ["code": .string(failure.code), "message": .string(failure.message)]])
    }

    static func makeToken() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }.joined()
    }

    static func writePrivately(_ text: String, to url: URL) throws {
        let temporary = url.path + ".tmp-\(getpid())"
        unlink(temporary)
        let fd = open(temporary, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw ControlServerError.system("open token file", errno) }
        let data = Data(text.utf8)
        let written = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        close(fd)
        guard written == data.count, rename(temporary, url.path) == 0 else {
            unlink(temporary)
            throw ControlServerError.system("write token file", errno)
        }
    }

    /// Creates the folder 0700, or tightens an existing one to 0700. Refuses a symlink or a folder another user owns.
    static func securePrivateDirectory(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(directory.path, &info) == 0 else { throw ControlServerError.system("stat artemis folder", errno) }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else { throw ControlServerError.system("artemis folder is not a private directory", EPERM) }
        if info.st_mode & 0o777 != 0o700, chmod(directory.path, 0o700) != 0 { throw ControlServerError.system("chmod artemis folder", errno) }
    }

    /// Returns the open, flock'd lock file, or throws `alreadyRunning` when another process holds it.
    static func takeLock(_ path: String) throws -> Int32 {
        let fd = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ControlServerError.system("open lock file", errno) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(fd)
            if code == EWOULDBLOCK { throw ControlServerError.alreadyRunning }
            throw ControlServerError.system("lock", code)
        }
        return fd
    }

    static func canConnect(_ path: String) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return withSocketAddress(path) { connect(fd, $0, $1) } == 0
    }
}

func withSocketAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    let bytes = Array(path.utf8.prefix(MemoryLayout.size(ofValue: address.sun_path) - 1))
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
    return withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
}
