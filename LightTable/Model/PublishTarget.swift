//
//  PublishTarget.swift
//  LightTable
//
//  Where a published gallery goes: `<base>/<CODE>/` on a display engine (docs/CONTRACT.md section 2). Both targets
//  follow the same rules. Only app-owned files are written (config.json, manifest.json, img/, full/), images first
//  and the manifest and config after them, so a visitor never gets a manifest naming images not there yet. Deleting
//  happens only inside img/ and full/, and only after the new manifest is up; nothing else in `<CODE>/` is ever
//  deleted or touched (favourites, releases, consents, logs and the engine's own pages are the engine's). Since alpha
//  12 the staged full/ is always empty, so its delete pass clears full-size files an older publish left there.
//
//  LocalFolderTarget does this with FileManager, for tests and for trying the app with no server. RsyncTarget does it
//  with rsync over SSH. It is never retried: a host may block repeated failed logins, so the SSH login is
//  made once and shared by every step (ControlMaster), and the first failure stops the publish. Every ssh and rsync it
//  starts gives up on a silent server (ServerAlive, rsync --timeout) and is ended when its task is cancelled (Stop).
//
//  Before a DEV publish asks the engine anything, RsyncTarget has the server resolve the DEV and LIVE folders and the
//  gallery's own `<DEV>/<CODE>` (`cd && pwd -P && realpath -m`, through the same login) and refuses unless the DEV and
//  LIVE real paths are apart: not one, not one inside the other (a DEV folder that is a link into LIVE resolves into
//  it), neither the root nor the home folder; and unless `<DEV>/<CODE>` resolves to exactly the real DEV folder plus
//  `/<CODE>` (since alpha 20: a `<CODE>` that is itself a link into LIVE is where rsync would write). Anything else, a
//  failed login or an answer it does not expect included, refuses too: it fails closed.
//

import Foundation

enum PublishEnvironment: String, CaseIterable {
    case dev, live
    var label: String { rawValue.uppercased() }
}

/// What `bin/version.php` reports: the contract versions the engine accepts, and the gallery slugs it keeps for
/// itself (`reserved_slugs`), when it lists them.
struct EngineInfo: Equatable {
    var contract: ClosedRange<Int>
    var reservedSlugs: Set<String>?
}

protocol PublishTarget {
    var environment: PublishEnvironment { get }
    /// Where a visitor opens the gallery, or nil when there is no web address (a local folder).
    func link(slug: String) -> URL?
    /// What the engine accepts (`bin/version.php`, contract section 11).
    func engine() async throws -> EngineInfo
    /// The bytes of `<base>/<code>/config.json` as they are now, or nil when there is none. Read-only; throws when it
    /// can't tell (a failed read is never taken for "none").
    func liveConfig(code: String) async throws -> Data?
    /// Sends `folder`'s app-owned files to `<base>/<code>/`. `step` reports each stage as it starts.
    func upload(_ folder: URL, code: String, step: @escaping (String) -> Void) async throws
    /// For a DEV target, before anything is uploaded or deleted: throws unless the DEV folder, and the gallery's
    /// `<DEV>/<code>` inside it, are apart from the LIVE folder as the place holding them resolves them, links included.
    /// Throws when it can't tell.
    func confirmApartFromLive(code: String) async throws
    /// The URL path galleries are served under, as the engine's `install.php` sets it (GalleryPath), or nil when it
    /// can't be told; the caller then uses `GalleryPath.fallback`. Read-only. Throws only for a failed SSH login, which
    /// must stop the publish: a host may block repeated failed logins.
    func galleryPath() async throws -> String?
    /// Where a visitor opens the gallery when galleries are served under `path`.
    func link(slug: String, path: String) -> URL?
    /// The public host of this target, or "" for none (a local folder); the client hub's link is built on it.
    var address: String { get }
    /// Sends `folder/clients/<code>/client.json` to `<base>/clients/<code>/client.json` (alpha 28), adding or replacing
    /// that one file and nothing else.
    func uploadClientPage(_ folder: URL, code: String) async throws
}

extension PublishTarget {
    func galleryPath() async throws -> String? { nil }
    func link(slug: String, path: String) -> URL? { link(slug: slug) }
    var address: String { "" }
    func uploadClientPage(_ folder: URL, code: String) async throws {
        throw PublishFailure(message: "This target can't take a client page.")
    }
}

/// The URL path in front of a gallery's slug (`/proofs/` in `https://host/proofs/<slug>/`). The engine builds its own
/// links from `install.php`'s `base_url`, or, with none, from the request's host and `cookie_path` (engine
/// `lt_gallery_url`); the app takes the path the same way, from literal values only, and `/proofs/` otherwise.
enum GalleryPath {
    static let fallback = "/proofs/"

    /// `/`, or `/a/b/`: plain segments only, never `.` or `..`.
    static func normalised(_ path: String) -> String? {
        let p = path.hasSuffix("/") ? path : path + "/"
        guard p.range(of: "^/([A-Za-z0-9._~-]+/)*$", options: .regularExpression) != nil else { return nil }
        guard !p.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return nil }
        return p
    }

    /// The path from `install.php`'s text: `base_url`'s path when it is a literal https address (invite.php's pattern),
    /// else a literal `cookie_path`, else nil. Commented-out lines are skipped; a key set twice is not trusted.
    static func fromInstallPHP(_ text: String) -> String? {
        let lines = text.components(separatedBy: .newlines).filter {
            let t = $0.trimmingCharacters(in: .whitespaces)
            return !(t.hasPrefix("//") || t.hasPrefix("#") || t.hasPrefix("*") || t.hasPrefix("/*"))
        }
        let code = lines.joined(separator: "\n")
        func literal(_ key: String) -> String? {
            let pattern = #"(['"])\#(key)\1\s*=>\s*(['"])([^'"\\\n]*)\2"#
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            let matches = regex.matches(in: code, range: NSRange(code.startIndex..., in: code))
            guard matches.count == 1, let range = Range(matches[0].range(at: 3), in: code) else { return nil }
            return String(code[range])
        }
        if let base = literal("base_url"),
           base.range(of: #"^https://[A-Za-z0-9.\-]+(:\d+)?(/[A-Za-z0-9._~/\-]*)?$"#, options: .regularExpression) != nil {
            let path = URLComponents(string: base)?.path ?? ""
            return normalised(path.isEmpty ? "/" : path)
        }
        return literal("cookie_path").flatMap(normalised)
    }
}

struct PublishFailure: Error, LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

/// The app-owned file names and folders inside `<CODE>/`. `full/` is legacy: nothing goes into it any more, and it
/// stays here only so stale full-size files in it are deleted.
enum AppOwned {
    /// `release-form.pdf` (ReleaseForm) is app-owned too, but only staged when a release is required; it goes up in the
    /// first pass with the images, and is never deleted from the server.
    static let files = ["config.json", "manifest.json"]
    static let folders = ["img", "full"]
    /// Names at the top of `<CODE>/` the first rsync pass excludes, as a second guard behind PublishJob's prune of the
    /// staging folder: alpha 28's `documents.json` (no longer written, alpha 29) and the engine-owned files and folders
    /// (contract section 2), so nothing staged by mistake can ever replace them.
    static let neverSent = ["documents.json", "favourites/", "release-state.json", "release/", "selection-consent.json",
                            "consents/", "logs/"]
}

// MARK: Local folder

struct LocalFolderTarget: PublishTarget {
    let root: URL
    var environment: PublishEnvironment = .dev
    var contract: ClosedRange<Int> = 1...1
    var reservedSlugs: Set<String>?

    func link(slug: String) -> URL? { nil }
    func engine() async throws -> EngineInfo { EngineInfo(contract: contract, reservedSlugs: reservedSlugs) }
    /// A folder on this Mac has no LIVE beside it: LIVE always needs a server (WebServer.target), and
    /// devAndLiveAreOneFolder has already compared the two resolved, links included.
    func confirmApartFromLive(code: String) async throws {}

    func liveConfig(code: String) async throws -> Data? {
        let url = root.appending(path: code).appending(path: "config.json")
        // Not fileExists, which follows a link: a dangling link is something there that can't be read.
        guard (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil else { return nil }
        return try Data(contentsOf: url)
    }

    func upload(_ folder: URL, code: String, step: @escaping (String) -> Void) async throws {
        let fm = FileManager.default
        let dest = root.appending(path: code)
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        step("Uploading images")
        for sub in AppOwned.folders {
            let from = folder.appending(path: sub), to = dest.appending(path: sub)
            try fm.createDirectory(at: to, withIntermediateDirectories: true)
            for name in (try? fm.contentsOfDirectory(atPath: from.path)) ?? [] where !name.hasPrefix(".") {
                try Self.put(from.appending(path: name), at: to.appending(path: name))
            }
        }
        if fm.fileExists(atPath: folder.appending(path: ReleaseForm.fileName).path) {
            try Self.put(folder.appending(path: ReleaseForm.fileName), at: dest.appending(path: ReleaseForm.fileName))
        }
        step("Uploading manifest and settings")
        for name in AppOwned.files { try Self.put(folder.appending(path: name), at: dest.appending(path: name)) }
        step("Removing images no longer published")
        for sub in AppOwned.folders {
            let keep = Set((try? fm.contentsOfDirectory(atPath: folder.appending(path: sub).path)) ?? [])
            for name in (try? fm.contentsOfDirectory(atPath: dest.appending(path: sub).path)) ?? [] where !keep.contains(name) {
                try fm.removeItem(at: dest.appending(path: sub).appending(path: name))
            }
        }
    }

    func uploadClientPage(_ folder: URL, code: String) async throws {
        let relative = "\(ClientHub.folder)/\(code)/\(ClientStore.fileName)"
        let dest = root.appending(path: relative)
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.put(folder.appending(path: relative), at: dest)
    }

    /// Copies unless the destination already has the same bytes, as rsync would skip it.
    private static func put(_ source: URL, at target: URL) throws {
        let fm = FileManager.default
        if fm.contentsEqual(atPath: source.path, andPath: target.path) { return }
        if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
        try fm.copyItem(at: source, to: target)
    }
}

// MARK: rsync over SSH

struct RsyncTarget: PublishTarget {
    let server: WebServer
    let environment: PublishEnvironment
    /// The engine's base folder on the server, such as `public_html/proofs`.
    let base: String
    /// The public host galleries are served from in this environment.
    let address: String
    var runner: ConnectionTest.Runner = RsyncTarget.run

    /// The engine runs PHP as the same user and makes logs/, favourites/, release/ and consents/ inside `<CODE>/`,
    /// so folders must be the user's to write and files readable by the web server, whatever this Mac's modes were.
    static let chmod = "--chmod=Du=rwx,Dgo=rx,Fu=rw,Fgo=r"
    /// Seconds rsync waits on a connection that sends nothing before it gives up.
    static let rsyncTimeout = 60

    /// The host's CLI PHP writes an error_log into the current folder, which inside the docroot could be fetched from
    /// the web: so PHP runs from the home folder, with error logging off.
    static func versionCommand(base: String) -> String { "cd && php -d log_errors=0 \(base)/bin/version.php" }

    static var rsync: String {
        ["/opt/homebrew/bin/rsync", "/usr/local/bin/rsync"].first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/rsync"
    }

    func link(slug: String) -> URL? { link(slug: slug, path: GalleryPath.fallback) }

    func link(slug: String, path: String) -> URL? {
        address.isEmpty ? nil : URL(string: "https://\(address)\(GalleryPath.normalised(path) ?? GalleryPath.fallback)\(slug)/")
    }

    /// Prints at most 64 KB of `<base>/install.php`, or exits 44 when nothing is there. Read-only.
    static func installCommand(base: String) -> String {
        let path = "\(base)/install.php"
        return "cd && if [ -e \(path) ] || [ -L \(path) ]; then head -c 65536 -- \(path); else exit \(noConfigStatus); fi"
    }

    /// Through the login `engine()` already made. A failed login throws; any other failure, or a file with no usable
    /// value, is nil.
    func galleryPath() async throws -> String? {
        guard problem(code: "X") == nil else { return nil }
        let output = await runner("/usr/bin/ssh", sshOptions + ["--", destination, Self.installCommand(base: base)])
        if LoginLatch.isLoginFailure(output) {
            throw PublishFailure(message: "The SSH login failed while reading the engine's install.php (ssh status \(output.status)); stopped there, not retried. Nothing was uploaded.\n"
                                 + output.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return output.status == 0 ? GalleryPath.fromInstallPHP(output.stdout) : nil
    }

    /// Why this target can't be used, or nil. Paths are passed to the remote shell, so only plain characters pass.
    func problem(code: String) -> String? {
        if let problem = ConnectionTest.problem(with: server) { return problem }
        if base.isEmpty { return "Set the \(environment.label) folder on the server first, in Settings › Web Server." }
        if !Self.plainFolder(base) {
            return "The \(environment.label) folder may hold only letters, digits, . _ / ~ and -."
        }
        // A gallery's code, or a client page's folder (alpha 28): `clients/` and a client code.
        if code.range(of: "^([A-Z0-9]+|clients/[A-Z0-9]+(-[A-Z0-9]+)*)$", options: .regularExpression) == nil {
            return code.hasPrefix(ClientHub.folder + "/")
                ? "The client page code must be capital letters, digits and single hyphens. Rename the client's folder."
                : "The gallery code must be capital letters and digits."
        }
        return nil
    }

    /// Only these characters reach a remote shell in a folder, and never `..`.
    static func plainFolder(_ path: String) -> Bool {
        !path.isEmpty && path.range(of: "^[A-Za-z0-9._/~-]+$", options: .regularExpression) != nil && !path.contains("..")
    }

    var destination: String { "\(server.user.trimmingCharacters(in: .whitespaces))@\(server.host.trimmingCharacters(in: .whitespaces))" }

    /// ssh's options, shared by every call: no prompts, and one login reused by the calls after it.
    var sshOptions: [String] {
        var args = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=4",
                    "-o", "ControlMaster=auto",
                    "-o", "ControlPath=/tmp/lighttable-ssh-%C", "-o", "ControlPersist=60", "-p", String(server.port)]
        let key = (server.keyPath as NSString).expandingTildeInPath.trimmingCharacters(in: .whitespaces)
        if !key.isEmpty { args += ["-i", key, "-o", "IdentitiesOnly=yes"] }
        return args
    }

    /// rsync's `-e`: ssh and its options as one string, each quoted for the shell rsync hands it to.
    var remoteShell: String {
        (["ssh"] + sshOptions).map { $0.contains(where: { $0 == " " || $0 == "'" }) ? "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" : $0 }
            .joined(separator: " ")
    }

    /// The passes, in order. `--delete` only ever on img/ and full/ themselves, never at `<CODE>/` level. The first
    /// pass creates `<CODE>/`, img/ and full/ (the folder always has both, empty or not) and only adds or replaces.
    func passes(from folder: URL, code: String) -> [(label: String, arguments: [String])] {
        let local = folder.path.hasSuffix("/") ? folder.path : folder.path + "/"
        let remote = "\(destination):\(base)/\(code)/"
        let common = ["-rt", Self.chmod, "--timeout=\(Self.rsyncTimeout)", "-e", remoteShell]
        var passes: [(label: String, arguments: [String])] = [
            ("Uploading images", common + ["--exclude=/config.json", "--exclude=/manifest.json"]
                + AppOwned.neverSent.map { "--exclude=/" + $0 } + [local, remote]),
            ("Uploading manifest and settings", common + [local + "config.json", local + "manifest.json", remote]),
        ]
        for sub in AppOwned.folders {
            let arguments: [String] = common + ["--delete", "\(local)\(sub)/", "\(remote)\(sub)/"]
            passes.append(("Removing images no longer published", arguments))
        }
        return passes
    }

    func engine() async throws -> EngineInfo {
        if let problem = problem(code: "X") { throw PublishFailure(message: problem) }
        let output = await runner("/usr/bin/ssh", sshOptions + ["--", destination, Self.versionCommand(base: base)])
        guard output.status == 0 else {
            throw PublishFailure(message: "Could not ask the engine its contract version (ssh status \(output.status)). Nothing was uploaded.\n"
                                 + output.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return try Self.engineInfo(output.stdout)
    }

    /// Exit status of `liveConfigCommand` when there is no config.json; ssh itself uses 255, `cat` 1.
    static let noConfigStatus: Int32 = 44

    /// Prints `<base>/<code>/config.json`, or exits 44 when nothing is at that path. Read-only. `base` and `code` are
    /// checked by `problem(code:)` to hold only plain characters before this is ever sent.
    static func liveConfigCommand(base: String, code: String) -> String {
        let path = "\(base)/\(code)/config.json"
        return "cd && if [ -e \(path) ] || [ -L \(path) ]; then cat -- \(path); else exit \(noConfigStatus); fi"
    }

    /// Through the login `engine()` already made (ControlMaster), never a new one of its own making.
    func liveConfig(code: String) async throws -> Data? {
        if let problem = problem(code: code) { throw PublishFailure(message: problem) }
        let output = await runner("/usr/bin/ssh", sshOptions + ["--", destination, Self.liveConfigCommand(base: base, code: code)])
        if output.status == Self.noConfigStatus { return nil }
        guard output.status == 0 else {
            throw PublishFailure(message: "Could not read the gallery's config.json on the server (ssh status \(output.status)), so LightTable can't tell which revisions are live there. Nothing was uploaded.\n"
                                 + output.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return Data(output.stdout.utf8)
    }

    static func engineInfo(_ json: String) throws -> EngineInfo {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let contract = object["contract"] as? [String: Any], let min = contract["min"] as? Int, let max = contract["max"] as? Int, min <= max else {
            throw PublishFailure(message: "The engine's bin/version.php did not report a contract version. Nothing was uploaded.")
        }
        return EngineInfo(contract: min...max, reservedSlugs: (object["reserved_slugs"] as? [String]).map(Set.init))
    }

    func upload(_ folder: URL, code: String, step: @escaping (String) -> Void) async throws {
        if let problem = problem(code: code) { throw PublishFailure(message: problem) }
        for pass in passes(from: folder, code: code) {
            if Task.isCancelled { throw PublishFailure(message: "Stopped before \(pass.label.lowercased()).") }
            step(pass.label)
            let output = await runner(Self.rsync, pass.arguments)
            guard output.status == 0 else {
                throw PublishFailure(message: "\(pass.label) failed (rsync status \(output.status)); stopped there, not retried.\n"
                                     + output.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }

    /// The client page's one pass (alpha 28): `<folder>/clients/` into `<base>/`, which creates `clients/<code>/` and adds
    /// or replaces client.json in it. No `--delete`: nothing on the server is removed.
    func clientPagePass(from folder: URL) -> [String] {
        let local = folder.appending(path: ClientHub.folder).path
        return ["-rt", Self.chmod, "--timeout=\(Self.rsyncTimeout)", "-e", remoteShell, local, "\(destination):\(base)/"]
    }

    func uploadClientPage(_ folder: URL, code: String) async throws {
        if let problem = problem(code: "\(ClientHub.folder)/\(code)") { throw PublishFailure(message: problem) }
        let output = await runner(Self.rsync, clientPagePass(from: folder))
        guard output.status == 0 else {
            throw PublishFailure(message: "Uploading the client page failed (rsync status \(output.status)); stopped there, not retried.\n"
                                 + output.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    // MARK: DEV apart from LIVE, as the server sees it

    /// Prints the SSH user's real home folder, then each folder as the server resolves it (`realpath -m`: links that
    /// exist are followed, missing parts kept), relative ones from the home folder as every other command here runs:
    /// the DEV folder, the LIVE folder when there is one, and last `<dev>/<code>`, where rsync writes. nil when a folder
    /// can't be passed safely.
    static func apartCommand(dev: String, live: String?, code: String) -> String? {
        let words = ([dev] + (live.map { [$0] } ?? []) + [dev + "/" + code]).map(remoteWord)
        guard words.allSatisfy({ $0 != nil }) else { return nil }
        return "cd && pwd -P && realpath -m -- " + words.compactMap { $0 }.joined(separator: " ")
    }

    /// A folder as one remote shell word: a leading `~` or `~user` left bare so the shell expands it, as it does in the
    /// engine and config commands, and the rest single-quoted. nil for anything `plainFolder` refuses.
    static func remoteWord(_ path: String) -> String? {
        guard plainFolder(path) else { return nil }
        func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        guard path.hasPrefix("~") else { return quoted(path) }
        let slash = path.firstIndex(of: "/") ?? path.endIndex
        let tilde = String(path[..<slash])
        guard tilde.range(of: "^~([A-Za-z0-9_][A-Za-z0-9._-]*)?$", options: .regularExpression) != nil else { return nil }
        guard slash < path.endIndex else { return tilde }
        let rest = String(path[path.index(after: slash)...])
        return tilde + "/" + (rest.isEmpty ? "" : quoted(rest))
    }

    /// `apartCommand`'s answer: exactly `count` lines, each an absolute path with no empty, `.` or `..` part. nil for
    /// anything else.
    static func resolvedFolders(_ stdout: String, count: Int) -> [String]? {
        var lines = stdout.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        func canonical(_ p: String) -> Bool {
            guard p.hasPrefix("/"), !p.contains(where: { $0.isNewline || $0 == "\0" }) else { return false }
            return p == "/" || p.dropFirst().split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
        }
        guard lines.count == count, lines.allSatisfy(canonical) else { return nil }
        return lines
    }

    /// Why the resolved DEV folder can't be told apart from LIVE, or nil.
    static func apartProblem(home: String, dev: String, live: String?) -> String? {
        for (label, folder) in [("DEV", dev)] + (live.map { [("LIVE", $0)] } ?? []) {
            if folder == "/" { return "On the server the \(label) folder is the root folder itself." }
            if folder == home { return "On the server the \(label) folder is the SSH user's home folder itself." }
            if home.hasPrefix(folder + "/") { return "On the server the \(label) folder holds the SSH user's home folder." }
        }
        guard let live else { return nil }
        if dev == live { return "On the server the DEV folder is the LIVE folder (the same folder, or a link to it)." }
        if dev.hasPrefix(live + "/") || live.hasPrefix(dev + "/") {
            return "On the server one of the DEV and LIVE folders is inside the other (perhaps through a link), so DEV can't be told apart from LIVE."
        }
        return nil
    }

    func confirmApartFromLive(code: String) async throws {
        guard environment == .dev else { return }
        let stop = " Nothing was uploaded or deleted."
        if let problem = problem(code: code) { throw PublishFailure(message: problem + stop) }
        let live = server.livePath.isEmpty ? nil : server.livePath
        guard let command = Self.apartCommand(dev: base, live: live, code: code) else {
            throw PublishFailure(message: "The LIVE folder in Settings › Web Server may hold only letters, digits, . _ / ~ and -, so LightTable can't check DEV is apart from it." + stop)
        }
        let output = await runner(ConnectionTest.ssh, sshOptions + ["--", destination, command])
        guard output.status == 0 else {
            throw PublishFailure(message: "Could not check on the server that the DEV folder is apart from the LIVE folder (ssh status \(output.status)); not retried." + stop + "\n"
                                 + output.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard let folders = Self.resolvedFolders(output.stdout, count: live == nil ? 3 : 4) else {
            throw PublishFailure(message: "The server's answer about where the DEV and LIVE folders are was not what LightTable expected, so it can't tell them apart." + stop)
        }
        let home = folders[0], dev = folders[1], resolvedLive = live == nil ? nil : folders[2], gallery = folders[folders.count - 1]
        if let problem = Self.apartProblem(home: home, dev: dev, live: resolvedLive) { throw PublishFailure(message: problem + stop) }
        guard gallery == dev + "/" + code else {
            throw PublishFailure(message: "On the server the gallery's folder \(code) in the DEV folder leads somewhere else (a link), so where the upload would go can't be trusted." + stop)
        }
        if let problem = Self.apartProblem(home: home, dev: gallery, live: resolvedLive) { throw PublishFailure(message: problem + stop) }
    }

    /// As ConnectionTest's, with longer to finish: a first upload of a large gallery takes minutes.
    static func run(_ executable: String, _ arguments: [String]) async -> ConnectionTest.Output {
        await ConnectionTest.process(executable, arguments, timeout: executable.hasSuffix("rsync") ? 3600 : 30)
    }
}
