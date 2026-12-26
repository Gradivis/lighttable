//
//  AppSettings.swift
//  LightTable
//
//  Alpha 2's app-wide settings (business, branding, web server) in settings.json. Since alpha 3 each persona has its
//  own (Persona.swift); this file is only read once, to make the first persona, and is never changed or removed.
//  The API key store and the connection test are shared by every persona. An SSH key is referred to by its path,
//  never read.
//

import Foundation
import Observation
import Security

struct WebServer: Codable, Hashable {
    var host = ""
    var user = ""
    var port = 22
    /// Path to the private key file. LightTable passes it to ssh and never opens it.
    var keyPath = ""
    /// The public address galleries are served from, such as gallery.example.com.
    var siteAddress = ""
    /// The display engine's base folder on the server for LIVE galleries (contract section 2), such as
    /// `public_html/proofs`. Empty until set; LIVE publishing is off while it is.
    var livePath = ""
    /// The same for DEV, where "Publish to DEV" goes, and the address DEV galleries are served from. With no host,
    /// `devPath` is a folder on this Mac instead, for trying publishing with no server.
    var devPath = ""
    var devAddress = ""

    init(host: String = "", user: String = "", port: Int = 22, keyPath: String = "", siteAddress: String = "") {
        self.host = host
        self.user = user
        self.port = port
        self.keyPath = keyPath
        self.siteAddress = siteAddress
    }

    /// Fields added later may be missing from a file an older version wrote; a missing one must never make the whole
    /// persona registry unreadable.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        user = try c.decodeIfPresent(String.self, forKey: .user) ?? ""
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 22
        keyPath = try c.decodeIfPresent(String.self, forKey: .keyPath) ?? ""
        siteAddress = try c.decodeIfPresent(String.self, forKey: .siteAddress) ?? ""
        livePath = try c.decodeIfPresent(String.self, forKey: .livePath) ?? ""
        devPath = try c.decodeIfPresent(String.self, forKey: .devPath) ?? ""
        devAddress = try c.decodeIfPresent(String.self, forKey: .devAddress) ?? ""
    }

    private var isLocal: Bool { host.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Whether the two folders are one, as the filesystem holding them would see it. On a server, paths are relative
    /// to the SSH user's home (a leading ~/ or ./ is the same), compared with case, as Linux does. On this Mac, both
    /// are resolved (symlinks too) and compared without case when the volume ignores it, as APFS does by default.
    var devAndLiveAreOneFolder: Bool {
        func trimmed(_ path: String) -> String {
            var p = path.trimmingCharacters(in: .whitespaces)
            while p.count > 1, p.hasSuffix("/") { p.removeLast() }
            return p
        }
        if isLocal {
            func resolved(_ path: String) -> URL {
                URL(fileURLWithPath: (trimmed(path) as NSString).expandingTildeInPath).resolvingSymlinksInPath().standardizedFileURL
            }
            let a = resolved(devPath), b = resolved(livePath)
            var probe = a
            while !FileManager.default.fileExists(atPath: probe.path), probe.path != "/" { probe.deleteLastPathComponent() }
            let caseSensitive = (try? probe.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames ?? false
            return caseSensitive ? a.path == b.path : a.path.lowercased() == b.path.lowercased()
        }
        return Self.remoteKey(devPath) == Self.remoteKey(livePath)
    }

    /// A server folder as typed, in one form for comparing strings: `~/a/b` for one relative to the SSH home (`a/b`,
    /// `./a/b`, `~/a/b`), `/a/b` for an absolute one, `~user/a` for another user's; `~` is the home folder itself, `/`
    /// the root. Case is kept. Only a first line of defence: an absolute path and a relative one can name one folder,
    /// as can a link, which only the server can tell (RsyncTarget.confirmApartFromLive).
    static func remoteKey(_ path: String) -> String {
        var p = path.trimmingCharacters(in: .whitespaces)
        let base: String
        if p.hasPrefix("/") {
            base = ""
        } else if p.hasPrefix("~"), !p.hasPrefix("~/"), p != "~" {
            let slash = p.firstIndex(of: "/") ?? p.endIndex
            base = String(p[..<slash])
            p = String(p[slash...])
        } else {
            base = "~"
            for prefix in ["~/", "./"] where p.hasPrefix(prefix) { p.removeFirst(prefix.count) }
            if p == "~" || p == "." { p = "" }
        }
        let standard = ("/" + p as NSString).standardizingPath
        return base.isEmpty ? standard : (standard == "/" ? base : base + standard)
    }

    /// Whether a `remoteKey` names the root, the SSH home or another user's home itself.
    static func isRootOrHome(_ key: String) -> Bool { key == "/" || (key.hasPrefix("~") && !key.contains("/")) }

    /// Why a DEV folder on this Mac (no host) may not really be on this Mac, or nil: one in Mountain Duck's folder, under
    /// /Volumes or on a volume that is not local could be a server's folder, LIVE's included, seen through a mount.
    /// The path as typed is checked before anything on disk is looked at, then again with links resolved. A volume
    /// whose locality cannot be read is refused too: it has not been shown to be on this Mac.
    static func mountedFolderProblem(_ path: String, volumeIsLocal: (URL) -> Bool? = {
        try? $0.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal
    }) -> String? {
        let problem = "The DEV folder is on a mounted or network volume (/Volumes, Mountain Duck or a network drive), which could be a server's folder, even LIVE's. Choose a folder on this Mac's own disk, or give DEV a server in Settings › Web Server."
        let duck = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support/Mountain Duck").lowercased()
        func mounted(_ p: String) -> Bool {
            let p = p.lowercased()
            return p == "/volumes" || p.hasPrefix("/volumes/") || p == duck || p.hasPrefix(duck + "/")
        }
        var url = URL(fileURLWithPath: (path.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath).standardizedFileURL
        if mounted(url.path) { return problem }
        url = url.resolvingSymlinksInPath()
        if mounted(url.path) { return problem }
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" { url.deleteLastPathComponent() }
        return volumeIsLocal(url) != true ? problem : nil
    }

    /// Where publishing to `environment` goes, or why it can't yet.
    func target(_ environment: PublishEnvironment) -> Result<PublishTarget, PublishFailure> {
        if !devPath.isEmpty, !livePath.isEmpty, devAndLiveAreOneFolder {
            return .failure(PublishFailure(message: "The DEV and LIVE folders are the same folder"
                + (isLocal ? "" : " on \(host.trimmingCharacters(in: .whitespaces))")
                + ", so publishing to DEV would replace what LIVE visitors see. Give DEV its own folder in Settings › Web Server."))
        }
        switch environment {
        case .dev:
            if devPath.isEmpty { return .failure(PublishFailure(message: "Set the DEV folder in Settings › Web Server first.")) }
            if host.trimmingCharacters(in: .whitespaces).isEmpty {
                if let problem = Self.mountedFolderProblem(devPath) { return .failure(PublishFailure(message: problem)) }
                return .success(LocalFolderTarget(root: URL(fileURLWithPath: (devPath as NSString).expandingTildeInPath), environment: .dev))
            }
            return .success(RsyncTarget(server: self, environment: .dev, base: devPath, address: devAddress))
        case .live:
            if livePath.isEmpty || host.trimmingCharacters(in: .whitespaces).isEmpty {
                return .failure(PublishFailure(message: "LIVE needs a server and a LIVE folder in Settings › Web Server."))
            }
            return .success(RsyncTarget(server: self, environment: .live, base: livePath, address: siteAddress))
        }
    }
}

struct AppSettingsData: Codable, Equatable {
    var businessName = ""
    var tagline = ""
    /// `#RRGGBB`, for the web side's skin.
    var accentHex = "#2F8F86"
    /// The logo's file name inside LightTable's Application Support folder, where a copy is kept.
    var logoFile = ""
    var server = WebServer()

    init() {}

    /// Missing keys fall back to the defaults, so a settings file from an older version still opens.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettingsData()
        businessName = try c.decodeIfPresent(String.self, forKey: .businessName) ?? d.businessName
        tagline = try c.decodeIfPresent(String.self, forKey: .tagline) ?? d.tagline
        accentHex = try c.decodeIfPresent(String.self, forKey: .accentHex) ?? d.accentHex
        logoFile = try c.decodeIfPresent(String.self, forKey: .logoFile) ?? d.logoFile
        server = try c.decodeIfPresent(WebServer.self, forKey: .server) ?? d.server
    }
}

@Observable
final class AppSettings {
    var data: AppSettingsData { didSet { if data != oldValue { save() } } }
    @ObservationIgnored let folder: URL
    var url: URL { folder.appending(path: "settings.json") }

    static let defaultFolder = IsolatedRun.root ?? URL.applicationSupportDirectory.appending(path: "LightTable")

    init(folder: URL = AppSettings.defaultFolder) {
        self.folder = folder
        let url = folder.appending(path: "settings.json")
        data = (try? JSONDecoder().decode(AppSettingsData.self, from: Data(contentsOf: url))) ?? AppSettingsData()
    }

    var logoURL: URL? { data.logoFile.isEmpty ? nil : folder.appending(path: data.logoFile) }

    func save() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let json = try? encoder.encode(data) else { return }
        try? (json + Data("\n".utf8)).write(to: url, options: .atomic)
    }

    /// Keeps a copy of the chosen logo, so moving or deleting the original doesn't break the branding.
    func setLogo(from source: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "logo." + (source.pathExtension.isEmpty ? "png" : source.pathExtension.lowercased())
        let target = folder.appending(path: name)
        if let old = logoURL, FileManager.default.fileExists(atPath: old.path) { try FileManager.default.removeItem(at: old) }
        try FileManager.default.copyItem(at: source, to: target)
        data.logoFile = name
    }

    func clearLogo() {
        if let old = logoURL { try? FileManager.default.removeItem(at: old) }
        data.logoFile = ""
    }
}

/// Isolated test runs (Debug only): `LT_DATA_ROOT=<folder>` stands in for Application Support/LightTable. While it is
/// set nothing is imported from any UserDefaults domain, nothing is mirrored to one, keys are held in memory (never
/// the Keychain), and a saved bookmark is read only when its folder is inside the data root, the (fake) home or one of
/// `LT_ALLOWED_ROOTS` (colon-separated). UserDefaults itself is served by cfprefsd for the real user whatever HOME
/// says, so build an isolated copy with its own PRODUCT_BUNDLE_IDENTIFIER as well.
enum IsolatedRun {
    #if DEBUG
    static let root: URL? = ProcessInfo.processInfo.environment["LT_DATA_ROOT"].flatMap {
        $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL
    }
    #else
    static let root: URL? = nil
    #endif
    static var isActive: Bool { root != nil }

    static let isolatedBundleID = "com.hyperhumans.lighttable.isolated"

    /// The isolated copy started without its data root (for instance through LaunchServices) would open the real data.
    static func mustRefuse(bundleID: String?, dataRoot: String?) -> Bool {
        #if DEBUG
        bundleID == isolatedBundleID && (dataRoot ?? "").isEmpty
        #else
        false
        #endif
    }

    /// Runs first of all at launch; prints why and exits before anything reads or writes real data.
    static func refuseIfUnsafe() {
        guard mustRefuse(bundleID: Bundle.main.bundleIdentifier, dataRoot: ProcessInfo.processInfo.environment["LT_DATA_ROOT"]) else { return }
        FileHandle.standardError.write(Data("LightTable (isolated copy): LT_DATA_ROOT is not set, so this would open the real data. Set LT_DATA_ROOT to a folder of its own first. Exiting.\n".utf8))
        exit(EX_CONFIG)
    }

    static let allowedRoots: [String] = {
        guard let root = IsolatedRun.root else { return [] }
        let extra = (ProcessInfo.processInfo.environment["LT_ALLOWED_ROOTS"] ?? "").split(separator: ":").map(String.init)
        return ([root.path, NSHomeDirectory()] + extra).map { URL(fileURLWithPath: $0).standardizedFileURL.path }
    }()

    /// True when not isolated, or when `path` is inside an allowed root. A bookmark with no readable path is refused.
    static func allows(_ path: String?) -> Bool {
        guard isActive else { return true }
        guard let path else { return false }
        let p = URL(fileURLWithPath: path).standardizedFileURL.path
        return allowedRoots.contains { p == $0 || p.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }
    }
}

/// A web server's optional API key, in the login Keychain, one account per persona. An ad-hoc signed build may be
/// asked for access again after a rebuild, or refused; callers show the message and ask for the key each time instead.
enum APIKeyStore {
    static let service = "com.hyperhumans.lighttable"
    /// Alpha 2's single key, copied to the first persona's account on migration and left in place.
    static let legacyAccount = "web-server-api-key"

    static func account(for persona: String) -> String { "\(legacyAccount).\(persona)" }

    struct Failure: Error, Equatable {
        let status: OSStatus
        var message: String {
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
            return "The Keychain refused (\(reason)). LightTable will ask for the API key each time it needs it."
        }
    }

    private static func query(_ account: String, _ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    /// `service` is LightTable's own except in tests, which use a throwaway one so they never meet the user's items.
    static func read(account: String, service: String = service) -> Result<String?, Failure> {
        var q = query(account, service)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return .success(nil) }
        guard status == errSecSuccess, let data = item as? Data else { return .failure(Failure(status: status)) }
        return .success(String(data: data, encoding: .utf8))
    }

    /// Replaces the item's value in place (SecItemUpdate), adding it only when there is none, so a failed write or a
    /// crash part-way never leaves the old value gone. An empty `key` removes the item.
    static func save(_ key: String, account: String, service: String = service, label: String = "LightTable web server API key") -> Result<Void, Failure> {
        if key.isEmpty {
            let deleted = SecItemDelete(query(account, service) as CFDictionary)
            return deleted == errSecSuccess || deleted == errSecItemNotFound ? .success(()) : .failure(Failure(status: deleted))
        }
        let updated = SecItemUpdate(query(account, service) as CFDictionary, [kSecValueData as String: Data(key.utf8)] as CFDictionary)
        if updated == errSecSuccess { return .success(()) }
        guard updated == errSecItemNotFound else { return .failure(Failure(status: updated)) }
        var q = query(account, service)
        q[kSecValueData as String] = Data(key.utf8)
        q[kSecAttrLabel as String] = label
        let status = SecItemAdd(q as CFDictionary, nil)
        return status == errSecSuccess ? .success(()) : .failure(Failure(status: status))
    }
}

/// Output gathered from a child's two pipes on whichever threads their handlers run on.
private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var out = Data(), err = Data()

    func append(_ data: Data, error: Bool) {
        guard !data.isEmpty else { return }
        lock.lock()
        if error { err.append(data) } else { out.append(data) }
        lock.unlock()
    }

    func text(error: Bool) -> String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: error ? err : out, as: UTF8.self)
    }
}

/// "Test connection": one read-only SSH login that runs `true` on the server and nothing else. It runs only when the
/// user presses the button and is never retried, because a host may block repeated failed logins.
enum ConnectionTest {
    struct Output: Equatable {
        var status: Int32
        var stdout = ""
        var stderr = ""
    }

    enum Outcome: Equatable {
        case success(String)
        case failure(String)
        case invalid(String)
    }

    typealias Runner = (_ executable: String, _ arguments: [String]) async -> Output

    static let ssh = "/usr/bin/ssh"

    /// Why these settings can't be tested yet, or nil when they can.
    static func problem(with server: WebServer) -> String? {
        let host = server.host.trimmingCharacters(in: .whitespaces)
        let user = server.user.trimmingCharacters(in: .whitespaces)
        if host.isEmpty { return "Enter the server's host name first." }
        if user.isEmpty { return "Enter the SSH user first." }
        // A value starting with "-" would be read by ssh as an option.
        for (label, value) in [("host", host), ("user", user)] where value.hasPrefix("-") || value.contains(where: { $0.isWhitespace || $0 == "@" }) {
            return "The \(label) can't start with \"-\" or contain spaces or \"@\"."
        }
        if !(1...65535).contains(server.port) { return "The port must be between 1 and 65535." }
        return nil
    }

    static func arguments(for server: WebServer) -> [String] {
        var args = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-p", String(server.port)]
        let key = (server.keyPath as NSString).expandingTildeInPath.trimmingCharacters(in: .whitespaces)
        if !key.isEmpty { args += ["-i", key, "-o", "IdentitiesOnly=yes"] }
        args += ["--", "\(server.user.trimmingCharacters(in: .whitespaces))@\(server.host.trimmingCharacters(in: .whitespaces))", "true"]
        return args
    }

    /// The command as the user could paste it into Terminal, with the home folder shown as ~ so the screen never
    /// shows the account name.
    static func commandLine(for server: WebServer) -> String {
        let home = NSHomeDirectory()
        return ([ssh] + arguments(for: server)).map { arg in
            let shown = arg.hasPrefix(home + "/") ? "~" + arg.dropFirst(home.count) : arg
            return shown.contains(" ") ? "'\(shown)'" : shown
        }.joined(separator: " ")
    }

    static func run(_ server: WebServer, runner: Runner = ConnectionTest.process) async -> Outcome {
        if let problem = problem(with: server) { return .invalid(problem) }
        let output = await runner(ssh, arguments(for: server))
        let destination = "\(server.user)@\(server.host):\(server.port)"
        if output.status == 0 {
            return .success("Connected to \(destination). The SSH login works; nothing was changed on the server.")
        }
        let detail = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return .failure("ssh exited with status \(output.status)" + (detail.isEmpty ? "." : ":\n\(detail)"))
    }

    /// Runs ssh (or rsync over it) as a child process with no terminal, so it can never stop to ask for a password, and
    /// gives up after `timeout` seconds in case the server accepts the connection but never answers.
    static func process(_ executable: String, _ arguments: [String]) async -> Output { await process(executable, arguments, timeout: 20) }

    /// Cancelling the calling task ends the child (SIGTERM) and answers at once with a failure, so a Stop never waits
    /// on a server that has gone quiet.
    static func process(_ executable: String, _ arguments: [String], timeout: TimeInterval) async -> Output {
        let child = Child()
        return await withTaskCancellationHandler {
            await run(executable, arguments, timeout: timeout, child: child)
        } onCancel: {
            child.cancel()
        }
    }

    /// The running child, for cancelling from any thread, including before it has started.
    private final class Child: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false

        /// Holds `p`; false when the task was cancelled first, in which case it must not be started.
        func hold(_ p: Process) -> Bool { lock.withLock { process = p; return !cancelled } }

        func cancel() {
            let running = lock.withLock { () -> Process? in cancelled = true; return process }
            if let running, running.isRunning { running.terminate() }
        }

        var wasCancelled: Bool { lock.withLock { cancelled } }
    }

    private static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval, child: Child) async -> Output {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.environment = LightCraft.childEnvironment()
            process.standardInput = FileHandle.nullDevice
            let out = Pipe(), err = Pipe()
            process.standardOutput = out
            process.standardError = err
            // Read both pipes as data arrives: a pipe holds only 64 KB, and a child that fills one blocks until it is
            // read, so a talkative rsync would otherwise sit there until the timeout.
            let collected = Collected()
            out.fileHandleForReading.readabilityHandler = { collected.append($0.availableData, error: false) }
            err.fileHandleForReading.readabilityHandler = { collected.append($0.availableData, error: true) }
            process.terminationHandler = { p in
                out.fileHandleForReading.readabilityHandler = nil
                err.fileHandleForReading.readabilityHandler = nil
                collected.append(out.fileHandleForReading.readDataToEndOfFile(), error: false)
                collected.append(err.fileHandleForReading.readDataToEndOfFile(), error: true)
                let stdout = collected.text(error: false)
                var stderr = collected.text(error: true)
                if child.wasCancelled {
                    stderr += "\nStopped."
                } else if p.terminationReason == .uncaughtSignal {
                    stderr += "\nNo answer after \(Int(timeout)) seconds, so LightTable stopped waiting."
                }
                continuation.resume(returning: Output(status: p.terminationStatus == 0 && child.wasCancelled ? -1 : p.terminationStatus,
                                                      stdout: stdout, stderr: stderr))
            }
            guard child.hold(process) else {
                continuation.resume(returning: Output(status: -1, stderr: "Stopped before it started."))
                return
            }
            do {
                try process.run()
            } catch {
                continuation.resume(returning: Output(status: -1, stderr: error.localizedDescription))
                return
            }
            // A cancel between hold and run found nothing running to end.
            if child.wasCancelled, process.isRunning { process.terminate() }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if process.isRunning { process.terminate() }
            }
        }
    }
}
