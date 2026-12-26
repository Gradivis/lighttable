//
//  ShootRename.swift
//  LightTable
//
//  LT-PHOTOSHOOT-RENAME : renames a photoshoot
//  everywhere, in the background, never by a quick move: its name (the old one kept as an alias), its finals' file
//  prefix (copy, hash, then switch), its records, and its folder in iCloud, on the RAW Workbench and on the Vault. Every
//  step is written to rename-job.json in the photoshoot's own record folder (by id, so it never moves with a folder)
//  before and after it runs, and every step can run again: a quit, crash or sleep resumes at the first step not done,
//  and any failed check rolls everything back to the old name. This file is the work, off the main actor; the job
//  (ShootRenameJob.swift) drives it and does the one step that needs the Library (re-pointing its listings).
//

import CryptoKit
import Foundation

/// The stand-ins a test puts in place of the disk, the Trash, the Photos sync and the clock. The app uses the defaults.
struct ShootRenameSeams: @unchecked Sendable {
    var rename: (String, String) -> Int32 = { renamex_np($0, $1, UInt32(RENAME_EXCL)) }
    /// A clone (a copy on a volume that can't clone), never over anything; times and mode copied too.
    var clone: (String, String) -> Int32 = { copyfile($0, $1, nil, copyfile_flags_t(COPYFILE_CLONE | COPYFILE_EXCL)) }
    var hash: (URL) -> String? = ShootRename.sha256
    var trash: (URL) throws -> URL? = { url in
        var out: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &out)
        return out as URL?
    }
    /// The iCloud folder's move, through NSFileCoordinator so iCloud sees one move, not a delete and a create.
    var moveCoordinated: (URL, URL) -> String? = ShootRename.coordinatedMove
    var dataless: (URL) -> Bool = JSONFile.isDataless
    var identity: (String) -> ShootRename.Identity? = ShootRename.identity
    /// The Photos sync's ledger rekey, run with the lock this job holds; nil when it could not be run.
    var photosRekey: (URL) -> ShootRename.PhotosRekey? = ShootRename.runPhotosRekey
    /// One per app (`shared`): two opens of the lock file in one process would refuse each other.
    var photosLock = PhotosSyncLock.shared
    var now: () -> Date = Date.init
    /// About ten minutes for iCloud to settle before the last checks, told the minutes left each minute; a test passes `{ _ in }`.
    var settle: (_ minutesLeft: (Int) -> Void) -> Void = { left in
        for minutes in stride(from: 10, to: 0, by: -1) {
            left(minutes)
            Thread.sleep(forTimeInterval: 60)
        }
    }
    /// Called before each step runs: a test throws here to stand in for a crash at that point.
    var beforeStep: ((ShootRename.Step) throws -> Void)?
    /// The Vault and RAW Workbench drives are mounted (their recorded UUIDs, VolumeGuard); checked before each folder move.
    var driveThere: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
}

/// LightTable's hold on the Photos sync's lock (`~/Library/Application Support/FinalsPhotosSync/lock`, the flock the
/// sync takes with LOCK_NB, so while LightTable holds it every sync run quietly does nothing). Released when the
/// process ends, so a crash never leaves the sync locked out.
final class PhotosSyncLock: @unchecked Sendable {
    static let stateFolder = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/FinalsPhotosSync", directoryHint: .isDirectory)
    static let shared = PhotosSyncLock()
    let folder: URL
    private let lock = NSLock()
    private var fd: Int32 = -1

    init(folder: URL = PhotosSyncLock.stateFolder) { self.folder = folder }

    /// The sync is set up on this Mac (its state folder is there).
    var installed: Bool { FileManager.default.fileExists(atPath: folder.path) }
    var held: Bool { lock.withLock { fd >= 0 } }

    /// Takes it without waiting; false when the sync holds it now.
    func take() -> Bool {
        lock.withLock {
            if fd >= 0 { return true }
            let opened = open(folder.appending(path: "lock").path, O_WRONLY | O_CREAT, 0o644)
            guard opened >= 0 else { return false }
            guard flock(opened, LOCK_EX | LOCK_NB) == 0 else { close(opened); return false }
            fd = opened
            return true
        }
    }

    func release() {
        lock.withLock {
            guard fd >= 0 else { return }
            flock(fd, LOCK_UN)
            close(fd)
            fd = -1
        }
    }

    /// Whether the sync holds it now (taken and let go again at once when free).
    func busy() -> Bool {
        guard installed, !held else { return false }
        guard take() else { return true }
        release()
        return false
    }
}

/// The Photos sync's ledger moved for LightTable, by the sync's own `--rekey` (it owns the ledger), while the caller
/// holds `PhotosSyncLock`: one map file, one run, its answer checked. The rename's F6 uses it; so can anything else that
/// moves finals the sync has already imported.
struct PhotosLedger: @unchecked Sendable {
    var rekey: (URL) -> ShootRename.PhotosRekey? = ShootRename.runPhotosRekey

    enum Failure: Equatable {
        case unwritable(String)
        case notRun
        case taken([String])
        case unconfirmed(Int)
    }

    struct Moved: Equatable {
        var count = 0
        /// Exact paths the ledger didn't hold: not in Photos yet.
        var missing: [String] = []
        /// True when every folder prefix in the map found nothing under it (the ledger holds nothing in that folder).
        var folderEmpty = false
    }

    enum Outcome: Equatable { case moved(Moved), failed(Failure) }

    /// A folder's ledger keys moved to another folder: the sync's directory prefix (a key ending in "/"). The sync's
    /// os.walk spells its keys from the home folder, as LightTable records them there; Library.pathKey's spelling (no
    /// /private) is sent too when it differs, so either matches. A prefix that matches nothing is only reported.
    static func folderMap(from: String, to: String) -> [String: String] {
        var out = [from + "/": to + "/"]
        let (a, b) = (Library.pathKey(URL(fileURLWithPath: from)), Library.pathKey(URL(fileURLWithPath: to)))
        if a != from { out[a + "/"] = b + "/" }
        return out
    }

    /// Writes `map` to `file` and runs it. An empty map moves nothing and runs nothing.
    func run(_ map: [String: String], file: URL) -> Outcome {
        guard !map.isEmpty else { return .moved(Moved()) }
        do {
            let data = try JSONSerialization.data(withJSONObject: map, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try data.write(to: file, options: .atomic)
        } catch { return .failed(.unwritable(error.localizedDescription)) }
        guard let result = rekey(file) else { return .failed(.notRun) }
        guard result.taken.isEmpty else { return .failed(.taken(result.taken)) }
        let missing = Set(result.missing)
        let exact = map.filter { !$0.key.hasSuffix("/") }
        // The sync's answer lists only exact targets' Photos ids; a prefix is confirmed by its count.
        let unconfirmed = exact.filter { old, new in !missing.contains(old) && (result.ledger[new] ?? nil) == nil }
        guard unconfirmed.isEmpty else { return .failed(.unconfirmed(unconfirmed.count)) }
        let prefixes = map.keys.filter { $0.hasSuffix("/") }
        return .moved(Moved(count: result.rekeyed, missing: exact.keys.filter(missing.contains).sorted(),
                            folderEmpty: !prefixes.isEmpty && prefixes.allSatisfy(missing.contains)))
    }
}

enum ShootRename {
    static let journalName = "rename-job.json"
    static let mapPrefix = "rename-map-"
    static let holdPrefix = ".rename-hold-"
    static let version = 1
    static let finalExtensions: Set<String> = ["jpg", "jpeg", "png", "tif", "tiff", "heic", "heif", "webp"]

    // MARK: The journal

    enum Step: String, Codable, CaseIterable, Comparable {
        case copy = "S2", records = "S3", hold = "S4", f1 = "F1", f2 = "F2", f3 = "F3", f4 = "F4", f5 = "F5", f6 = "F6", f7 = "F7"
        case vault = "S5", settle = "S5-settle", map = "S6", trash = "S7", finished

        static func < (a: Step, b: Step) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
        var next: Step { Self.allCases[min(Self.allCases.firstIndex(of: self)! + 1, Self.allCases.count - 1)] }
    }

    enum State: String, Codable { case running, stopped, rollingBack = "rolling_back", rolledBack = "rolled_back", done }

    enum FileState: String, Codable { case planned, copied, verified, switched, vaultDone = "vault_done" }

    /// The records S3 changes; each "pending", "done" or (the Photos ledger with no sync on this Mac) "skipped".
    enum RecordKey: String, CaseIterable { case finals, picks, analysis, gallery, licences, featured, photosLedger = "photos_ledger", name }

    struct Identity: Codable, Equatable { var device: Int64; var inode: UInt64 }

    struct FileEntry: Codable, Equatable {
        /// Paths inside the Finals folder, as picks.json keys them ("name" or "Sub/name").
        var from: String
        var to: String
        var bytes: Int64
        var sha256Before: String
        var sha256After: String?
        var state: FileState
        /// Where S7 put the held original (FileManager.trashItem's resultingItemURL), so a rollback can bring it back.
        var trashed: String?

        enum CodingKeys: String, CodingKey {
            case from, to, bytes, state, trashed
            case sha256Before = "sha256_before", sha256After = "sha256_after"
        }
    }

    /// One folder renamed in place (F1 RAW Workbench, F3 iCloud, F7 Vault): proof is the same (device, inode) at the new
    /// name, the old name gone.
    struct FolderMove: Codable, Equatable {
        var from: String
        var to: String
        var identity: Identity?
        var done = false
    }

    struct Prefix: Codable, Equatable { var old: [String]; var new: String }

    struct Journal: Codable, Equatable {
        var version = ShootRename.version
        var photoshoot: String
        var from: String
        var to: String
        var folderName: String
        var slug: String
        var prefix: Prefix
        var started: String
        var stamp: String
        var step: Step
        var state: State
        /// The Finals folder as it was planned (absolute); `current` follows the folder moves.
        var finals: String
        var settings: String?
        var vaultFinals: String?
        var files: [FileEntry]
        var skipped: [String] = []
        var records: [String: String]
        /// "F1", "F3", "F7": the ones this photoshoot has.
        var folders: [String: FolderMove]
        /// The `.before-rename-<stamp>.bak` copies of every record file, made before the first record is changed.
        var backups: [String] = []
        var notes: [String] = []
        var problem: String?
        var map: String?
        /// The Photos sync's ledger may have taken the renamed files as new while its lock was not held (a crash
        /// between S2 and F6): said in the report.
        var maybeDuplicatedInPhotos = false
        /// F5 done: LightTable lists the photoshoot (and its galleries) at the new folder.
        var listed = false
        /// A rollback put every record back from its .bak copy.
        var recordsRestored = false
        /// The photoshoot's iCloud folder as planned (absolute). A name-only rename has no F3 to find it by.
        var shoot: String?

        enum CodingKeys: String, CodingKey {
            case version, photoshoot, from, to, slug, prefix, started, stamp, step, state, finals, settings, files, skipped, records, folders
            case backups, notes, problem, map, listed, shoot
            case folderName = "folder_name", vaultFinals = "vault_finals", maybeDuplicatedInPhotos = "maybe_duplicated_in_photos"
            case recordsRestored = "records_restored"
        }

        var unfinished: Bool { state != .done && state != .rolledBack }

        /// `path` as it is now: each folder move done (or whose new name holds it and old one doesn't) applied.
        func current(_ path: String) -> String {
            var out = path
            for move in folders.values.sorted(by: { $0.from.count > $1.from.count }) where move.done {
                if out == move.from { out = move.to } else if out.hasPrefix(move.from + "/") { out = move.to + out.dropFirst(move.from.count) }
            }
            return out
        }

        var shootFolder: URL { URL(fileURLWithPath: current(folders["F3"]?.from ?? shoot ?? ""), isDirectory: true) }
        var oldShootFolder: URL { URL(fileURLWithPath: folders["F3"]?.from ?? shoot ?? "", isDirectory: true) }
        var finalsFolder: URL { URL(fileURLWithPath: current(finals), isDirectory: true) }
        var holdFolder: URL { shootFolder.appending(path: ShootRename.holdPrefix + stamp, directoryHint: .isDirectory) }
        var renameMap: [String: String] { Dictionary(uniqueKeysWithValues: files.map { ($0.from, $0.to) }) }
        var filesDone: Int { files.filter { $0.state != .planned }.count }
        /// LT-RENAME-UI: a photoshoot with no Finals folder plans "" here and renames no finals.
        var hasFinals: Bool { !finals.isEmpty }
        /// The photoshoot's folder on the Vault as it is now: above its Vault finals, else F7's; nil when it has none.
        var vaultFolder: URL? {
            if let vaultFinals { return URL(fileURLWithPath: current(vaultFinals), isDirectory: true).deletingLastPathComponent() }
            return folders["F7"].map { URL(fileURLWithPath: current($0.from), isDirectory: true) }
        }
        /// The Photos sync's ledger step is still to do (or half done: the files' pass but not the folder's).
        var photosLedgerOpen: Bool { ["pending", "files"].contains(records[ShootRename.RecordKey.photosLedger.rawValue] ?? "") }
    }

    static func journalURL(in recordFolder: URL) -> URL { recordFolder.appending(path: journalName) }

    static func read(_ url: URL) -> Journal? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Journal.self, from: data)
    }

    /// Coordinated replace (JSONFile.write), sorted keys.
    static func write(_ journal: Journal, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONFile.write(journal, to: url, version: version)
    }

    // MARK: S0 and S1: the checks and the plan (the dry run is this, written nowhere)

    struct Request: Equatable {
        var photoshoot: String
        var oldName: String
        var newName: String
        var folderName: String
        var aliases: [String] = []
        var shootFolder: URL
        var finals: URL?
        var workbench: String
        var vault: String?
        var settings: URL?
    }

    /// The folder to rename for `path`: the nearest folder (itself or one above) named `oldName`; nil when none is.
    static func folderToRename(in path: String, oldName: String) -> URL? {
        guard !path.isEmpty else { return nil }
        var url = URL(fileURLWithPath: path, isDirectory: true)
        while url.path != "/" {
            if url.lastPathComponent == oldName { return url }
            url = url.deletingLastPathComponent()
        }
        return nil
    }

    /// Why the folder name can't be used, or nil.
    static func folderNameProblem(_ name: String) -> String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "Give the folder a name." }
        if name.contains("/") || name.contains(":") || name.hasPrefix(".") { return "A folder name can't have / or : in it, or start with a dot." }
        if name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) { return "A folder name can't have hidden characters in it." }
        return nil
    }

    /// Every final the rename could touch: images in the Finals folder and one folder down, never hidden ones. When the
    /// recorded Finals folder is the photoshoot's own folder (older photoshoots such as Nova Nights - Part One), only its
    /// loose images and its Finals subfolder are finals: Collages, Stock and every other folder beside them are not.
    static func finals(in folder: URL, isPhotoshootFolder: Bool = false) -> [String] {
        let fm = FileManager.default
        guard let top = try? fm.contentsOfDirectory(atPath: folder.path) else { return [] }
        var out: [String] = []
        for name in top where !name.hasPrefix(".") && name != HistoricalEdits.folderName {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: folder.appending(path: name).path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if isPhotoshootFolder, name != FinalsVersions.finals { continue }
                for inner in (try? fm.contentsOfDirectory(atPath: folder.appending(path: name).path)) ?? [] where !inner.hasPrefix(".") {
                    out.append(name + "/" + inner)
                }
            } else {
                out.append(name)
            }
        }
        return out.filter { finalExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// `name` with the old prefix swapped for the new one, or nil when it carries none (any case).
    static func renamed(_ path: String, prefix: Prefix) -> String? {
        let dir = (path as NSString).deletingLastPathComponent, name = (path as NSString).lastPathComponent
        if name.lowercased().hasPrefix(prefix.new.lowercased()) { return nil }
        guard let old = prefix.old.first(where: { !$0.isEmpty && name.lowercased().hasPrefix($0.lowercased()) }) else { return nil }
        let new = prefix.new + name.dropFirst(old.count)
        return dir.isEmpty ? new : dir + "/" + new
    }

    struct Plan {
        var journal: Journal?
        var refusal: String?
    }

    /// S1, read only: what would change, with each final hashed. A refusal changes nothing.
    static func plan(_ r: Request, seams: ShootRenameSeams = ShootRenameSeams()) -> Plan {
        let newName = r.newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = PhotoshootName.problem(newName) { return Plan(refusal: problem) }
        if let problem = folderNameProblem(r.folderName) { return Plan(refusal: problem + " Nothing was changed.") }
        let oldFolderName = r.shootFolder.lastPathComponent
        func key(_ s: String) -> String { s.precomposedStringWithCanonicalMapping.lowercased() }
        // LT-RENAME-UI: a folder name that differs only in case is the same folder on this disk, so it keeps its name.
        let moving = key(r.folderName) != key(oldFolderName)
        let renaming = newName.precomposedStringWithCanonicalMapping != r.oldName.precomposedStringWithCanonicalMapping
        if !moving, !renaming { return Plan(refusal: "The photoshoot is called \(newName) and its folder \(oldFolderName) already, so nothing would change.") }
        if PhotoshootRecord.sentToLightroom(r.shootFolder) { return Plan(refusal: PhotoshootRecord.sentToLightroomRefusal) }
        var notes: [String] = []
        if !moving, r.folderName != oldFolderName { notes.append("The folder name differs only in case, so the folder keeps the name \(oldFolderName).") }
        var folders: [String: FolderMove] = [:]
        let vaultFolder = r.vault.flatMap { folderToRename(in: $0, oldName: oldFolderName) }
        if moving {
            let icloud = r.shootFolder
            folders["F3"] = FolderMove(from: icloud.path, to: icloud.deletingLastPathComponent().appending(path: r.folderName).path)
            if let wb = folderToRename(in: r.workbench, oldName: oldFolderName) {
                folders["F1"] = FolderMove(from: wb.path, to: wb.deletingLastPathComponent().appending(path: r.folderName).path)
            }
            if let vaultFolder {
                folders["F7"] = FolderMove(from: vaultFolder.path, to: vaultFolder.deletingLastPathComponent().appending(path: r.folderName).path)
            }
        }
        for move in folders.values {
            if FileManager.default.fileExists(atPath: move.to) { return Plan(refusal: "\(move.to) is there already, so nothing was renamed.") }
            if !FileManager.default.fileExists(atPath: move.from) { return Plan(refusal: "\(move.from) can't be found now (is its drive connected?), so nothing was renamed.") }
        }
        let prefix = Prefix(old: ([r.oldName] + r.aliases).flatMap(ExportFileName.shootPrefixes).filter { !$0.isEmpty }, new: ExportFileName.shootPrefix(newName))
        // LT-RENAME-UI: no Finals folder is no finals to rename; the name, records and folders still change.
        let finalsFolder = r.finals.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        if finalsFolder == nil { notes.append("This photoshoot has no Finals folder, so no finals were renamed.") }
        func resolved(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
        let all = finalsFolder.map { finals(in: $0, isPhotoshootFolder: resolved($0) == resolved(r.shootFolder)) } ?? []
        let lower = Set(all.map { $0.lowercased() })
        let siblings = Set(((try? FileManager.default.contentsOfDirectory(atPath: finalsFolder?.path ?? "")) ?? []).map { $0.lowercased() })
        var claimed: Set<String> = []
        var files: [FileEntry] = []
        var skipped: [String] = []
        for path in all {
            guard let finalsFolder else { break }
            let url = finalsFolder.appending(path: path)
            if seams.dataless(url) { return Plan(refusal: "\(path) is still in iCloud (not downloaded), so nothing was renamed. Download the Finals folder first.") }
            guard let to = renamed(path, prefix: prefix) else { continue }
            let stem = (path as NSString).deletingPathExtension
            let inner = (path as NSString).deletingLastPathComponent
            let sidecars = inner.isEmpty ? siblings : Set(((try? FileManager.default.contentsOfDirectory(atPath: finalsFolder.appending(path: inner).path)) ?? []).map { (inner + "/" + $0).lowercased() })
            if sidecars.contains((stem + ".xmp").lowercased()) || sidecars.contains((path + ".xmp").lowercased()) {
                skipped.append("\(path): it has a sidecar beside it")
            } else if lower.contains(to.lowercased()) || !claimed.insert(to.lowercased()).inserted {
                skipped.append("\(path): \(to) is taken already")
            } else if let sha = seams.hash(url), let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
                files.append(FileEntry(from: path, to: to, bytes: Int64(size), sha256Before: sha, state: .planned))
            } else {
                return Plan(refusal: "\(path) can't be read now, so nothing was renamed.")
            }
        }
        let now = seams.now()
        var records = Dictionary(uniqueKeysWithValues: RecordKey.allCases.map { ($0.rawValue, "pending") })
        // Nothing for the Photos sync to follow: no final renamed and no folder moved.
        if !seams.photosLock.installed || (files.isEmpty && folders["F3"] == nil) { records[RecordKey.photosLedger.rawValue] = "skipped" }
        // Where the Vault copy put these finals (VaultCopy): its folder is named after the Finals folder's kind, never
        // after the folder itself, which for older photoshoots is the photoshoot's own folder.
        let vaultFinals = finalsFolder.flatMap { finals in vaultFolder.map { $0.appending(path: VaultCopy.vaultFinalsName(finals)).path } }
        var journal = Journal(photoshoot: r.photoshoot, from: r.oldName, to: newName,
                              folderName: moving ? r.folderName : oldFolderName, slug: Gallery.slugify(newName), prefix: prefix, started: stamps.string(from: now),
                              stamp: holdStamp.string(from: now), step: .copy, state: .running, finals: finalsFolder?.path ?? "",
                              settings: r.settings?.path, vaultFinals: vaultFinals, files: files, skipped: skipped, records: records, folders: folders)
        journal.notes = notes
        journal.shoot = r.shootFolder.path
        return Plan(journal: journal)
    }

    // MARK: Hashing and identity

    static func sha256(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            // read(upToCount:) answers nil at the end of the file; only a thrown error means it can't be read.
            let chunk: Data?
            do { chunk = try handle.read(upToCount: 4 << 20) } catch { return nil }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func identity(_ path: String) -> Identity? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return Identity(device: Int64(info.st_dev), inode: UInt64(info.st_ino))
    }

    static func coordinatedMove(_ from: URL, _ to: URL) -> String? {
        var error: NSError?
        var problem: String?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(writingItemAt: from, options: .forMoving, writingItemAt: to, options: .forReplacing, error: &error) { a, b in
            coordinator.item(at: a, willMoveTo: b)
            if renamex_np(a.path, b.path, UInt32(RENAME_EXCL)) != 0 { problem = String(cString: strerror(errno)); return }
            coordinator.item(at: a, didMoveTo: b)
        }
        return problem ?? error?.localizedDescription
    }

    static let stamps: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static let holdStamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    static let mapDay: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    // MARK: The Photos sync

    struct PhotosRekey: Equatable {
        var rekeyed: Int
        var missing: [String]
        var taken: [String]
        /// Each map target the ledger now holds, with its Photos id.
        var ledger: [String: String?]
        var busy = false
    }

    /// Runs the sync's installed launcher with `--rekey MAP --caller-holds-lock` and reads its last line.
    static func runPhotosRekey(_ map: URL) -> PhotosRekey? {
        // FinalsPhotosSyncNow.defaultLauncher, not read from there since that class is the main actor's.
        let launcher = PhotosSyncLock.stateFolder.appending(path: "FinalsPhotosSync")
        guard FileManager.default.isExecutableFile(atPath: launcher.path) else { return nil }
        let process = Process()
        process.executableURL = launcher
        process.arguments = ["--rekey", map.path, "--caller-holds-lock"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let line = String(decoding: data, as: UTF8.self).split(separator: "\n").last,
              let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return nil }
        return parsePhotosRekey(json)
    }

    static func parsePhotosRekey(_ json: [String: Any]) -> PhotosRekey {
        let ledger = (json["ledger"] as? [String: Any] ?? [:]).mapValues { $0 as? String }
        return PhotosRekey(rekeyed: json["rekeyed"] as? Int ?? 0, missing: json["missing"] as? [String] ?? [], taken: json["taken"] as? [String] ?? [],
                           ledger: ledger, busy: json["busy"] as? Bool ?? false)
    }

    /// F6's first pass: the ledger's old path to new path for every file switched, both in the folder as planned (the
    /// second pass moves the folder). Two passes, never one map: the sync applies a map's keys in sorted order, and a
    /// folder prefix sorts before every path under it, so in one map it would carry the files off under their old names.
    static func photosMap(_ j: Journal, reverse: Bool = false) -> [String: String] {
        var out: [String: String] = [:]
        for f in j.files where f.state == .switched || f.state == .vaultDone {
            let (a, b) = (j.finals + "/" + f.from, j.finals + "/" + f.to)
            if reverse { out[b] = a } else { out[a] = b }
        }
        return out
    }

    /// F6's second pass, LT-RENAME-UI: the iCloud folder's move (F3) as the sync's directory prefix, so every ledger key
    /// under the old folder follows it, renamed or not (a folder-only rename renames no file). Empty with no F3.
    static func photosFolderMap(_ j: Journal, reverse: Bool = false) -> [String: String] {
        guard let move = j.folders["F3"] else { return [:] }
        let map = PhotosLedger.folderMap(from: move.from, to: move.to)
        return reverse ? Dictionary(uniqueKeysWithValues: map.map { ($0.value, $0.key) }) : map
    }

    // MARK: The rename map and `formerly`

    /// rename-map-<date>.json: made from the journal once, never changed after.
    static func mapDocument(_ j: Journal, made: Date) -> [String: Any] {
        ["version": 1, "photoshoot": j.photoshoot, "from": j.from, "to": j.to, "slug": j.slug, "folder_name": j.folderName,
         "prefix": ["old": j.prefix.old, "new": j.prefix.new], "made": stamps.string(from: made),
         "folders": j.folders.keys.sorted().compactMap { key in j.folders[key].map { ["step": key, "from": $0.from, "to": $0.to] } },
         "files": j.files.map { ["from": $0.from, "to": $0.to, "bytes": $0.bytes, "sha256_before": $0.sha256Before,
                                 "sha256_after": $0.sha256After ?? NSNull()] as [String: Any] }]
    }

    /// Each final's file name before the newest rename, from the newest rename-map-<date>.json beside the photoshoot.
    static func formerly(in shootFolder: URL) -> [String: String] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: shootFolder.path)) ?? [])
            .filter { $0.hasPrefix(mapPrefix) && $0.hasSuffix(".json") }.sorted()
        guard let newest = names.last, let json = JSONFile.read(shootFolder.appending(path: newest)),
              let files = json["files"] as? [[String: Any]] else { return [:] }
        var out: [String: String] = [:]
        for f in files {
            if let from = f["from"] as? String, let to = f["to"] as? String { out[to] = from }
        }
        return out
    }

    // MARK: Record paths (F4)

    /// Every string value that is an old folder, or inside one, given the new folder's path; dictionary keys too when
    /// they are absolute (licences.json's `path:` keys). Relative strings and keys are left as they are.
    static func rewritten(_ value: Any, _ moves: [(from: String, to: String)], prependPaths: Bool = false) -> Any {
        func swap(_ s: String) -> String? {
            for m in moves {
                if s == m.from { return m.to }
                if s.hasPrefix(m.from + "/") { return m.to + s.dropFirst(m.from.count) }
                if s.hasPrefix(LicencePhoto.provisionalPrefix + m.from + "/") { return LicencePhoto.provisionalPrefix + m.to + s.dropFirst(LicencePhoto.provisionalPrefix.count + m.from.count) }
            }
            return nil
        }
        switch value {
        case let s as String:
            return swap(s) ?? s
        case let list as [Any]:
            if prependPaths, list.allSatisfy({ $0 is String }), case let strings = list.compactMap({ $0 as? String }), strings.contains(where: { swap($0) != nil }) {
                var out = strings.compactMap(swap).filter { !strings.contains($0) }
                out += strings
                var seen = Set<String>()
                return Array(out.filter { seen.insert($0).inserted }.prefix(max(VersionFile.pathsKept, strings.count)))
            }
            return list.map { rewritten($0, moves, prependPaths: prependPaths) }
        case let dict as [String: Any]:
            var out: [String: Any] = [:]
            for (key, inner) in dict {
                let newKey = swap(key).flatMap { out[$0] == nil && dict[$0] == nil ? $0 : nil } ?? key
                out[newKey] = rewritten(inner, moves, prependPaths: prependPaths)
            }
            return out
        default:
            return value
        }
    }

    /// photoshoot.json: only its own paths (Finals, RAW Workbench, each backup's, the Lightroom catalog); the older
    /// originals locations stay history.
    static func rewritePhotoshoot(_ old: [String: Any], _ moves: [(from: String, to: String)]) -> [String: Any] {
        var out = old
        for key in ["finalsPath", "photoDumpPath"] { if let s = old[key] as? String { out[key] = rewritten(s, moves) } }
        if let list = old["backups"] as? [[String: Any]] {
            out["backups"] = list.map { entry -> [String: Any] in
                var e = entry
                if let s = entry["path"] as? String { e["path"] = rewritten(s, moves) }
                return e
            }
        }
        if var lightroom = old["lightroom"] as? [String: Any], let s = lightroom["catalog"] as? String {
            lightroom["catalog"] = rewritten(s, moves)
            out["lightroom"] = lightroom
        }
        return out
    }
}

// MARK: - The run (S2 to S7, and the rollback)

/// One rename's work from its journal: each step reads what is on disk first, so running a step again changes nothing
/// it already did. The journal is saved after each file and each step; a step that can't save it stops there.
struct ShootRenameRun: @unchecked Sendable {
    enum Outcome: Equatable {
        case finished
        /// Waits for the user (Resume or Roll back), with why.
        case stopped(String)
        case rolledBack(String)
        /// F5 (re-point the listings, forward or back) or S7's check of what else runs: the job does it on the main
        /// actor, then calls `libraryDone` and runs again.
        case needsLibrary(ShootRename.Step)
    }

    var journal: ShootRename.Journal
    let url: URL
    var seams: ShootRenameSeams
    /// Files done, bytes done, the file now.
    var progress: @Sendable (Int, Int64, String) -> Void = { _, _, _ in }
    /// LT-RENAME-UI: the step now, in words with its counts (ShootRenameWords.progress), as each step starts and as it goes.
    var status: @Sendable (String) -> Void = { _ in }
    /// Set by the job before S7: what else runs now (a sync, backup or export), or nil.
    var othersRunning: String?

    init(journal: ShootRename.Journal, url: URL, seams: ShootRenameSeams = ShootRenameSeams()) {
        (self.journal, self.url, self.seams) = (journal, url, seams)
    }

    private var fm: FileManager { .default }
    private func exists(_ path: String) -> Bool { fm.fileExists(atPath: path) }

    mutating func save() -> Bool {
        do { try ShootRename.write(journal, to: url); return true } catch { return false }
    }

    /// Waits for the user. A rollback that stops stays a rollback, so Resume carries it on.
    private mutating func stop(_ why: String) -> Outcome {
        if journal.state != .rollingBack { journal.state = .stopped }
        journal.problem = why
        _ = save()
        return .stopped(why)
    }

    /// From where the journal is, to the end, a stop, a rollback, or a step the Library must do.
    mutating func run() -> Outcome {
        if journal.state == .rollingBack { return rollBack() }
        if journal.state == .stopped { journal.state = .running; journal.problem = nil }
        guard journal.state == .running else { return .finished }
        if journal.step <= .f6, journal.photosLedgerOpen, seams.photosLock.installed, !seams.photosLock.held {
            // A run picked up again: until F6 the sync must not see the new names as new photos.
            if journal.files.contains(where: { $0.state != .planned }) { journal.maybeDuplicatedInPhotos = true }
            guard seams.photosLock.take() else { return stop(ShootRenameWords.syncRunning) }
        }
        while journal.state == .running {
            let step = journal.step
            if step == .finished {
                journal.state = .done
                journal.problem = nil
                _ = save()
                status(ShootRenameWords.progress(.finished))
                return .finished
            }
            do { try seams.beforeStep?(step) } catch { return .stopped("Stopped before \(step.rawValue).") }
            status(ShootRenameWords.progress(step))
            switch perform(step) {
            case .next:
                journal.step = step.next
                guard save() else { return stop(ShootRenameWords.journalUnwritable) }
            case let .stop(why):
                return stop(why)
            case let .fail(why):
                journal.state = .rollingBack
                journal.problem = why
                guard save() else { return stop(ShootRenameWords.journalUnwritable) }
                return rollBack()
            case let .library(step):
                return .needsLibrary(step)
            }
        }
        return .finished
    }

    /// After the job's step on the main actor: F5 forward or back, or S7's clearance.
    mutating func libraryDone(_ step: ShootRename.Step, problem: String?) -> Outcome {
        if let problem {
            if journal.state == .rollingBack { return stop(problem) }
            journal.state = .rollingBack
            journal.problem = problem
            _ = save()
            return rollBack()
        }
        switch (journal.state, step) {
        case (.rollingBack, .f5):
            journal.listed = false
            _ = save()
            return rollBack()
        case (_, .f5):
            journal.listed = true
            journal.step = .f6
        case (_, .trash):
            if case let .stop(why) = trash() { return stop(why) }
            journal.step = .finished
        default:
            break
        }
        guard save() else { return stop(ShootRenameWords.journalUnwritable) }
        return run()
    }

    private enum StepResult { case next, stop(String), fail(String), library(ShootRename.Step) }

    private mutating func perform(_ step: ShootRename.Step) -> StepResult {
        switch step {
        case .copy: return copy()
        case .records: return records()
        case .hold: return hold()
        case .f1: return moveFolder("F1", coordinated: false)
        case .f2: return journal.photosLedgerOpen && seams.photosLock.installed && !seams.photosLock.take() ? .stop(ShootRenameWords.syncRunning) : .next
        case .f3: return moveFolder("F3", coordinated: true)
        case .f4: return recordPaths()
        case .f5: return journal.listed ? .next : .library(.f5)
        case .f6: return photosLedger(reverse: false)
        case .f7: return moveFolder("F7", coordinated: false)
        case .vault: return vaultFinals()
        case .settle: return settle()
        case .map: return writeMap()
        case .trash: return .library(.trash)
        case .finished: return .next
        }
    }

    // MARK: S2: copy, then hash the copy

    private mutating func copy() -> StepResult {
        let finals = journal.finalsFolder
        var bytes: Int64 = journal.files.filter { $0.state != .planned }.reduce(0) { $0 + $1.bytes }
        for i in journal.files.indices where journal.files[i].state == .planned || journal.files[i].state == .copied {
            let entry = journal.files[i]
            let source = finals.appending(path: entry.from), target = finals.appending(path: entry.to)
            progress(journal.filesDone, bytes, entry.to)
            status(ShootRenameWords.progress(.copy, done: i + 1, of: journal.files.count))
            if !exists(target.path) {
                guard exists(source.path) else { return .fail("\(entry.from) is not in the Finals folder any more.") }
                guard seams.clone(source.path, target.path) == 0 else {
                    return .fail("\(entry.to) couldn't be made (\(String(cString: strerror(errno)))).")
                }
                journal.files[i].state = .copied
                guard save() else { return .stop(ShootRenameWords.journalUnwritable) }
            }
            // The sync's version is size and whole-second modification time: the copy keeps the original's.
            if let date = (try? source.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
                try? fm.setAttributes([.modificationDate: date], ofItemAtPath: target.path)
            }
            status(ShootRenameWords.checkingHashes(i + 1, of: journal.files.count))
            guard let after = seams.hash(target), after == entry.sha256Before else {
                return .fail("The copy \(entry.to) doesn't match \(entry.from) byte for byte.")
            }
            journal.files[i].sha256After = after
            journal.files[i].state = .verified
            bytes += entry.bytes
            guard save() else { return .stop(ShootRenameWords.journalUnwritable) }
        }
        progress(journal.filesDone, bytes, "")
        return .next
    }

    // MARK: S3: records, then the name and its alias last

    /// Every record file the rename may change, by where it is now.
    func recordFiles() -> [URL] {
        let names = [PhotoshootRecord.fileName, PhotoshootPicks.fileName, ShootAnalysis.fileName, FinalsRecord.fileName,
                     FinalsVersions.v2RecordsFileName, BackupIndex.fileName, VersionFile.fileName, IngestJournal.fileName]
        var out = names.map(recordURL) + [journal.shootFolder.appending(path: ShootCheckout.fileName)]
        if journal.hasFinals { out.append(journal.finalsFolder.appending(path: Gallery.sidecarName)) }
        if let settings = journal.settings { out.append(LicenceFile.url(in: URL(fileURLWithPath: settings, isDirectory: true))) }
        return out.filter { fm.fileExists(atPath: $0.path) }
    }

    /// The record kept in LightTable's store (by the old folder or the new), else the one in the folder as it is now.
    func recordURL(_ name: String) -> URL {
        RecordStore.current?.canonical(name, in: journal.oldShootFolder) ?? RecordStore.current?.canonical(name, in: journal.shootFolder)
            ?? journal.shootFolder.appending(path: name)
    }

    private func backupName(_ url: URL) -> URL { url.deletingLastPathComponent().appending(path: url.lastPathComponent + ".before-rename-\(journal.stamp).bak") }

    private mutating func records() -> StepResult {
        if journal.backups.isEmpty {
            for file in recordFiles() {
                let copy = backupName(file)
                if !exists(copy.path) {
                    do { try fm.copyItem(at: file, to: copy) } catch { return .fail("\(file.lastPathComponent) couldn't be copied aside first (\(error.localizedDescription)).") }
                }
                journal.backups.append(copy.path)
            }
            guard save() else { return .stop(ShootRenameWords.journalUnwritable) }
        }
        let map = Dictionary(uniqueKeysWithValues: journal.files.filter { $0.state == .verified }.map { ($0.from, $0.to) })
        let keys: [ShootRename.RecordKey] = [.finals, .picks, .analysis, .gallery, .licences]
        if keys.contains(where: { journal.records[$0.rawValue] == "pending" }) {
            let plan = FinalsV1Rename.Plan(shootFolder: journal.shootFolder, v1: journal.finalsFolder, photoshoot: journal.photoshoot,
                                           settings: journal.settings.map { URL(fileURLWithPath: $0, isDirectory: true) })
            let notes = FinalsV1Rename.rekey(map, plan: plan)
            guard notes.isEmpty else { return .fail(notes.joined(separator: "; ")) }
            for key in keys { journal.records[key.rawValue] = "done" }
            guard save() else { return .stop(ShootRenameWords.journalUnwritable) }
        }
        if journal.records[ShootRename.RecordKey.featured.rawValue] == "pending" {
            do {
                try JSONFile.write(recordURL(PhotoshootRecord.fileName), version: PhotoshootRecord.currentVersion) { old in
                    guard case let .finals(path)? = FeaturedImage.parse(old[FeaturedImage.key] as? String), let new = map[path] else { return old }
                    var out = old
                    out[FeaturedImage.key] = FeaturedImage.stored(.finals(new))
                    return out
                }
            } catch { return .fail("The featured image couldn't follow its final: \(error.localizedDescription)") }
            journal.records[ShootRename.RecordKey.featured.rawValue] = "done"
            guard save() else { return .stop(ShootRenameWords.journalUnwritable) }
        }
        if journal.records[ShootRename.RecordKey.name.rawValue] == "pending" {
            if let problem = PhotoshootRecord.setName(journal.to, in: journal.shootFolder) { return .fail(problem) }
            let slug = journal.slug
            do {
                try JSONFile.write(recordURL(PhotoshootRecord.fileName), version: PhotoshootRecord.currentVersion) { old in
                    var out = old
                    out["slug"] = slug
                    return out
                }
            } catch { return .fail("The new slug couldn't be recorded: \(error.localizedDescription)") }
            journal.records[ShootRename.RecordKey.name.rawValue] = "done"
        }
        return .next
    }

    // MARK: S4: the originals step aside, outside every Finals folder

    private mutating func hold() -> StepResult {
        let finals = journal.finalsFolder, hold = journal.holdFolder
        for i in journal.files.indices where journal.files[i].state == .verified {
            let entry = journal.files[i]
            let source = finals.appending(path: entry.from), target = hold.appending(path: entry.from)
            status(ShootRenameWords.progress(.hold, done: i + 1, of: journal.files.count))
            switch (exists(source.path), exists(target.path)) {
            case (true, false):
                try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                guard seams.rename(source.path, target.path) == 0 else { return .fail("\(entry.from) couldn't be set aside (\(String(cString: strerror(errno)))).") }
            case (false, true):
                break
            case (true, true):
                return .stop("\(entry.from) is both in Finals and set aside in \(hold.lastPathComponent), so nothing was merged. Look at both, then Resume or Roll Back.")
            case (false, false):
                return .stop("\(entry.from) is neither in Finals nor set aside in \(hold.lastPathComponent). Nothing more was changed.")
            }
            journal.files[i].state = .switched
            guard save() else { return .stop(ShootRenameWords.journalUnwritable) }
        }
        return .next
    }

    // MARK: F1, F3, F7: a folder renamed in place, never copied

    private mutating func moveFolder(_ key: String, coordinated: Bool) -> StepResult {
        guard var move = journal.folders[key], !move.done else { return .next }
        switch (exists(move.from), exists(move.to)) {
        case (true, true):
            return .stop(ShootRenameWords.bothThere(move.from, move.to))
        case (false, false):
            return .stop("Neither \(move.from) nor \(move.to) can be found now (is its drive connected?). Resume once it is.")
        case (false, true):
            guard let id = move.identity, seams.identity(move.to) == id else {
                return .stop("\(move.to) is there but isn't the folder this rename moved, so nothing was changed.")
            }
        case (true, false):
            move.identity = seams.identity(move.from)
            journal.folders[key] = move
            guard save() else { return .stop(ShootRenameWords.journalUnwritable) }
            let problem: String? = coordinated
                ? seams.moveCoordinated(URL(fileURLWithPath: move.from, isDirectory: true), URL(fileURLWithPath: move.to, isDirectory: true))
                : (seams.rename(move.from, move.to) == 0 ? nil : String(cString: strerror(errno)))
            if let problem { return .fail("\(move.from) couldn't be renamed: \(problem)") }
            guard move.identity != nil, seams.identity(move.to) == move.identity, !exists(move.from) else {
                return .fail("\(move.to) isn't the same folder after the rename.")
            }
        }
        move.done = true
        journal.folders[key] = move
        return .next
    }

    // MARK: F4: every record's paths follow the folders

    /// Each move as the journal spells it and as `Library.pathKey` does (licences.json keys are written that way).
    private var moves: [(from: String, to: String)] {
        journal.folders.values.flatMap { m -> [(from: String, to: String)] in
            let key = (from: Library.pathKey(URL(fileURLWithPath: m.from)), to: Library.pathKey(URL(fileURLWithPath: m.to)))
            return key.from == m.from ? [(from: m.from, to: m.to)] : [(from: m.from, to: m.to), key]
        }.sorted { $0.from.count > $1.from.count }
    }

    private mutating func recordPaths() -> StepResult {
        guard !journal.folders.isEmpty else { return .next }
        let moves = self.moves
        func update(_ url: URL, version: Int, _ change: ([String: Any]) -> [String: Any]) throws {
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            try JSONFile.write(url, version: version) { change($0) }
        }
        do {
            try update(recordURL(PhotoshootRecord.fileName), version: PhotoshootRecord.currentVersion) { ShootRename.rewritePhotoshoot($0, moves) }
            for (name, version) in [(PhotoshootPicks.fileName, PhotoshootPicks.version), (BackupIndex.fileName, BackupIndex.version),
                                    (FinalsRecord.fileName, FinalsRecord.version), (FinalsVersions.v2RecordsFileName, FinalsRecord.version),
                                    (IngestJournal.fileName, IngestJournal.version)] {
                try update(recordURL(name), version: version) { ShootRename.rewritten($0, moves) as? [String: Any] ?? $0 }
            }
            try update(recordURL(VersionFile.fileName), version: VersionFile.version) { ShootRename.rewritten($0, moves, prependPaths: true) as? [String: Any] ?? $0 }
            // The card's returned local copy (`local`) is left as it is.
            try update(journal.shootFolder.appending(path: ShootCheckout.fileName), version: ShootCheckout.version) { old in
                var out = old
                if let master = old["master"] as? String { out["master"] = ShootRename.rewritten(master, moves) }
                return out
            }
            if let settings = journal.settings {
                try update(LicenceFile.url(in: URL(fileURLWithPath: settings, isDirectory: true)), version: LicenceFile.version) {
                    ShootRename.rewritten($0, moves, prependPaths: true) as? [String: Any] ?? $0
                }
            }
        } catch {
            return .fail("A record's paths couldn't be updated: \(error.localizedDescription)")
        }
        return .next
    }

    // MARK: F6: the Photos sync's ledger, with one map, under the lock

    /// Two passes (ShootRename.photosMap): the files, then the folder; the record key says which are done ("pending",
    /// "files", "done"), so a stop between them resumes or rolls back only what was done. Back, the folder goes first.
    private mutating func photosLedger(reverse: Bool) -> StepResult {
        let key = ShootRename.RecordKey.photosLedger.rawValue
        let ledger = PhotosLedger(rekey: seams.photosRekey)
        func pass(_ map: [String: String], _ name: String) -> String? {
            let file = url.deletingLastPathComponent().appending(path: "rename-photos-\(journal.stamp)-\(name)\(reverse ? "-back" : "").json")
            switch ledger.run(map, file: file) {
            case let .failed(why):
                return ShootRenameWords.photos(why)
            case let .moved(moved):
                guard !reverse else { return nil }
                if !moved.missing.isEmpty { journal.notes.append("\(moved.missing.count) renamed finals were not in Photos yet; the sync adds them under their new names.") }
                if moved.folderEmpty { journal.notes.append("The Photos sync had nothing recorded in the old folder, so there was nothing of it to follow.") }
                return nil
            }
        }
        if reverse {
            guard ["done", "files"].contains(journal.records[key] ?? "") else { return .next }
            if journal.records[key] == "done" {
                if let why = pass(ShootRename.photosFolderMap(journal, reverse: true), "folder") { return .stop(why) }
                journal.records[key] = "files"
                guard save() else { return .stop(ShootRenameWords.journalUnwritable) }
            }
            if let why = pass(ShootRename.photosMap(journal, reverse: true), "files") { return .stop(why) }
            journal.records[key] = "pending"
            guard save() else { return .stop(ShootRenameWords.journalUnwritable) }
            return .next
        }
        guard journal.photosLedgerOpen else { return .next }
        if journal.records[key] == "pending" {
            if let why = pass(ShootRename.photosMap(journal), "files") { return .stop(why) }
            journal.records[key] = "files"
            guard save() else { return .stop(ShootRenameWords.journalUnwritable) }
        }
        if let why = pass(ShootRename.photosFolderMap(journal), "folder") { return .stop(why) }
        journal.records[key] = "done"
        guard save() else { return .stop(ShootRenameWords.journalUnwritable) }
        seams.photosLock.release()
        return .next
    }

    // MARK: S5: the Vault's finals renamed in place, each checked against the map

    private mutating func vaultFinals() -> StepResult {
        guard !journal.files.isEmpty else { return .next }
        guard let planned = journal.vaultFinals else {
            journal.notes.append("This photoshoot has no folder on the Photography Vault, so no Vault finals were renamed.")
            return .next
        }
        let folder = URL(fileURLWithPath: journal.current(planned), isDirectory: true)
        var missing: [String] = []
        for i in journal.files.indices where journal.files[i].state == .switched {
            let entry = journal.files[i]
            status(ShootRenameWords.progress(.vault, done: i + 1, of: journal.files.count))
            let source = folder.appending(path: entry.from), target = folder.appending(path: entry.to)
            if !exists(target.path) {
                guard exists(source.path) else { missing.append(entry.from); continue }
                guard seams.rename(source.path, target.path) == 0 else { return .stop("\(entry.from) on the Vault couldn't be renamed (\(String(cString: strerror(errno)))).") }
            }
            guard seams.hash(target) == entry.sha256Before else {
                if !exists(source.path) { _ = seams.rename(target.path, source.path) }
                return .stop("\(entry.to) on the Vault doesn't match the map, so it was left as it was.")
            }
            journal.files[i].state = .vaultDone
            guard save() else { return .stop(ShootRenameWords.journalUnwritable) }
        }
        if !missing.isEmpty { journal.notes.append("\(missing.count) finals are not on the Vault (\(missing.prefix(3).joined(separator: ", "))), so their originals are kept.") }
        return .next
    }

    // MARK: The settle, then the last look

    private mutating func settle() -> StepResult {
        // Nothing moved in iCloud (a name-only change): nothing to settle.
        guard !journal.folders.isEmpty else { return .next }
        let status = self.status
        seams.settle { status(ShootRenameWords.settling(minutesLeft: $0)) }
        for move in journal.folders.values where exists(move.from) {
            return .stop("\(move.from) has appeared again (iCloud?), so nothing more was done. Look at it, then Resume or Roll Back.")
        }
        if let mirror = RecordMirror.current, let index = mirror.iCloudFolder?.appending(path: RecordMirror.indexName) {
            mirror.flush()
            let old = journal.oldShootFolder
            let tail = [old.deletingLastPathComponent().lastPathComponent, old.lastPathComponent]
            let listed = (JSONFile.read(index)?["files"] as? [[String: Any]] ?? []).contains { entry in
                let parts = URL(fileURLWithPath: entry["path"] as? String ?? "").pathComponents
                return zip(parts, parts.dropFirst()).contains { [$0, $1] == tail }
            }
            if listed { return .stop("The records index still lists \(old.lastPathComponent), so nothing more was done. Resume after a while.") }
        }
        return .next
    }

    // MARK: S6: the rename map, beside the photoshoot and on the Vault

    private mutating func writeMap() -> StepResult {
        let made = ShootRename.stamps.date(from: journal.started) ?? seams.now()
        let name = journal.map ?? ShootRename.mapPrefix + ShootRename.mapDay.string(from: made) + ".json"
        guard let data = try? JSONSerialization.data(withJSONObject: ShootRename.mapDocument(journal, made: made), options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else {
            return .stop("The rename map couldn't be made.")
        }
        let beside = journal.shootFolder.appending(path: name)
        if let problem = ShootRename.writeNew(data, to: beside) { return .stop("The rename map couldn't be written beside the photoshoot: \(problem)") }
        if let vault = journal.vaultFolder {
            if let problem = ShootRename.writeNew(data, to: vault.appending(path: name)) { return .stop("The rename map couldn't be copied to the Vault: \(problem)") }
        }
        journal.map = name
        return .next
    }

    // MARK: S7: the held originals to the Trash, only once every check holds

    /// Why the originals are kept, or nil when they can go.
    func trashGate() -> String? {
        if let othersRunning { return othersRunning + " The originals set aside are kept." }
        if seams.photosLock.busy() { return "The Finals to Photos sync is running. The originals set aside are kept." }
        guard ["done", "skipped"].contains(journal.records[ShootRename.RecordKey.photosLedger.rawValue] ?? "") else { return "The Photos sync's record wasn't confirmed. The originals set aside are kept." }
        for move in journal.folders.values where exists(move.from) { return "\(move.from) is there again. The originals set aside are kept." }
        guard let name = journal.map, exists(journal.shootFolder.appending(path: name).path) else { return "The rename map isn't beside the photoshoot. The originals set aside are kept." }
        guard let vault = journal.vaultFolder, let vaultFinals = journal.vaultFinals else { return "This photoshoot has no Vault copy to check against. The originals set aside are kept." }
        guard exists(vault.appending(path: name).path) else { return "The rename map isn't on the Vault. The originals set aside are kept." }
        let finals = journal.finalsFolder, hold = journal.holdFolder, onVault = URL(fileURLWithPath: journal.current(vaultFinals), isDirectory: true)
        for entry in journal.files where entry.trashed == nil {
            guard entry.state == .vaultDone else { return "\(entry.from) is not checked on the Vault. The originals set aside are kept." }
            let held = seams.hash(hold.appending(path: entry.from))
            guard held == entry.sha256Before, seams.hash(finals.appending(path: entry.to)) == held, seams.hash(onVault.appending(path: entry.to)) == held else {
                return "\(entry.from) no longer matches its renamed copies. The originals set aside are kept."
            }
        }
        return nil
    }

    private enum TrashResult { case done, stop(String) }

    private mutating func trash() -> TrashResult {
        guard !journal.files.isEmpty else { return .done }
        if let kept = trashGate() {
            journal.notes.append(kept)
            return .done
        }
        let hold = journal.holdFolder
        for i in journal.files.indices where journal.files[i].trashed == nil {
            let held = hold.appending(path: journal.files[i].from)
            status(ShootRenameWords.progress(.trash, done: i + 1, of: journal.files.count))
            guard exists(held.path) else { continue }
            do {
                journal.files[i].trashed = try seams.trash(held)?.path ?? ""
            } catch { return .stop("\(journal.files[i].from) couldn't be moved to the Trash: \(error.localizedDescription)") }
            guard save() else { return .stop(ShootRenameWords.journalUnwritable) }
        }
        ShootRename.removeIfEmpty(hold)
        return .done
    }

    // MARK: The rollback: everything back to the old name, in reverse

    mutating func rollBack() -> Outcome {
        journal.state = .rollingBack
        _ = save()
        if seams.photosLock.installed, !seams.photosLock.held, !seams.photosLock.take() { return stop(ShootRenameWords.syncRunning) }
        // journal.holdFolder is read again at each use: it moves back with the iCloud folder.
        for i in journal.files.indices {
            guard let trashed = journal.files[i].trashed, !trashed.isEmpty else { continue }
            let back = journal.holdFolder.appending(path: journal.files[i].from)
            if !exists(back.path) {
                try? fm.createDirectory(at: back.deletingLastPathComponent(), withIntermediateDirectories: true)
                guard exists(trashed), seams.rename(trashed, back.path) == 0 else { return stop("\(journal.files[i].from) couldn't be brought back from the Trash (\(trashed)).") }
            }
            journal.files[i].trashed = nil
            _ = save()
        }
        if let planned = journal.vaultFinals {
            let folder = URL(fileURLWithPath: journal.current(planned), isDirectory: true)
            for i in journal.files.indices where journal.files[i].state == .vaultDone {
                let entry = journal.files[i]
                let renamed = folder.appending(path: entry.to), original = folder.appending(path: entry.from)
                if exists(renamed.path), !exists(original.path), seams.rename(renamed.path, original.path) != 0 {
                    return stop("\(entry.to) on the Vault couldn't be put back as \(entry.from).")
                }
                journal.files[i].state = .switched
                _ = save()
            }
        }
        if let why = moveBack("F7", coordinated: false) { return stop(why) }
        if case let .stop(why) = photosLedger(reverse: true) { return stop(why) }
        if let why = moveBack("F3", coordinated: true) { return stop(why) }
        if journal.listed { return .needsLibrary(.f5) }
        if let why = moveBack("F1", coordinated: false) { return stop(why) }
        if !journal.recordsRestored {
            for path in journal.backups {
                let copy = URL(fileURLWithPath: journal.current(path))
                let original = copy.deletingLastPathComponent().appending(path: String(copy.lastPathComponent.dropLast(".before-rename-\(journal.stamp).bak".count)))
                if let problem = ShootRename.replace(original, with: copy) { return stop("\(original.lastPathComponent) couldn't be put back: \(problem)") }
            }
            journal.recordsRestored = true
            _ = save()
        }
        let finals = journal.finalsFolder
        for i in journal.files.indices where journal.files[i].state == .switched {
            let entry = journal.files[i]
            let held = journal.holdFolder.appending(path: entry.from), original = finals.appending(path: entry.from)
            if exists(held.path), !exists(original.path), seams.rename(held.path, original.path) != 0 {
                return stop("\(entry.from) couldn't be put back in Finals; it is in \(journal.holdFolder.path).")
            }
            journal.files[i].state = .verified
            _ = save()
        }
        for i in journal.files.indices where journal.files[i].state == .verified || journal.files[i].state == .copied {
            let entry = journal.files[i]
            let copy = finals.appending(path: entry.to), original = finals.appending(path: entry.from)
            // Only this rename's own copy: one it made (copied) or checked as the original's bytes (verified).
            if exists(copy.path), exists(original.path), entry.state == .copied || seams.hash(copy) == entry.sha256Before {
                do { _ = try seams.trash(copy) } catch { return stop("\(entry.to), this rename's own copy, couldn't be moved to the Trash.") }
            }
            journal.files[i].state = .planned
            journal.files[i].sha256After = nil
            _ = save()
        }
        ShootRename.removeIfEmpty(journal.holdFolder)
        seams.photosLock.release()
        journal.state = .rolledBack
        _ = save()
        return .rolledBack(journal.problem ?? "Rolled back.")
    }

    /// Puts one folder back under its old name: only the very folder this rename moved, never over a folder there.
    private mutating func moveBack(_ key: String, coordinated: Bool) -> String? {
        guard var move = journal.folders[key] else { return nil }
        if exists(move.from) {
            if move.done, exists(move.to) { return ShootRenameWords.bothThere(move.from, move.to) }
            journal.folders[key]?.done = false
            return nil
        }
        guard exists(move.to) else {
            return move.done ? "Neither \(move.from) nor \(move.to) can be found now (is its drive connected?). Carry on with the roll back once it is." : nil
        }
        guard let id = move.identity, seams.identity(move.to) == id else {
            return "\(move.to) isn't the folder this rename moved, so it was left where it is."
        }
        let problem: String? = coordinated
            ? seams.moveCoordinated(URL(fileURLWithPath: move.to, isDirectory: true), URL(fileURLWithPath: move.from, isDirectory: true))
            : (seams.rename(move.to, move.from) == 0 ? nil : String(cString: strerror(errno)))
        if let problem { return "\(move.to) couldn't be put back as \(move.from): \(problem)" }
        move.done = false
        journal.folders[key] = move
        _ = save()
        return nil
    }
}

extension ShootRename {
    /// A new file, never over one: an existing file with the same bytes counts as written.
    static func writeNew(_ data: Data, to url: URL) -> String? {
        if let there = try? Data(contentsOf: url) { return there == data ? nil : "\(url.lastPathComponent) is there already with other contents" }
        var error: NSError?
        var problem: String?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &error) { url in
            do { try data.write(to: url, options: .withoutOverwriting) } catch { problem = error.localizedDescription }
        }
        return problem ?? error?.localizedDescription
    }

    /// `url` given `copy`'s bytes by coordinated replace (a rollback's record put back).
    static func replace(_ url: URL, with copy: URL) -> String? {
        guard let data = try? Data(contentsOf: copy) else { return "its copy can't be read" }
        var error: NSError?
        var problem: String?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &error) { url in
            do { try data.write(to: url, options: .atomic) } catch { problem = error.localizedDescription }
        }
        RecordMirror.enqueue(url)
        return problem ?? error?.localizedDescription
    }

    /// Removes the hold folder and its subfolders only when empty (rmdir), never a file.
    static func removeIfEmpty(_ folder: URL) {
        for sub in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] { rmdir(folder.appending(path: sub).path) }
        rmdir(folder.path)
    }
}

extension ShootRename {
    private static let activeLock = NSLock()
    private static var active: Set<String> = []

    /// While a rename runs, the finals watcher writes no matching for that photoshoot (by id or by either folder).
    static func setRenaming(_ keys: [String], _ on: Bool) {
        activeLock.withLock { if on { active.formUnion(keys) } else { active.subtract(keys) } }
    }

    static func isRenaming(id: String, folder: URL) -> Bool {
        activeLock.withLock { active.contains(id) || active.contains(Library.pathKey(folder)) }
    }
}

enum ShootRenameWords {
    static let syncRunning = "The Finals to Photos sync is running now, so the rename waits. Resume once it is done."
    static let journalUnwritable = "The rename's journal couldn't be saved, so nothing more was done. Resume once LightTable can write to its records."
    static func bothThere(_ old: String, _ new: String) -> String {
        "Both \(old) and \(new) are there, so nothing was merged. Look at both, then Resume or Roll Back."
    }

    /// LT-RENAME-UI: the step now, for the banner, with its count when it goes file by file.
    static func progress(_ step: ShootRename.Step, done: Int? = nil, of total: Int? = nil) -> String {
        let count = done.flatMap { d in total.map { " \(d) of \($0)" } } ?? ""
        switch step {
        case .copy: return "Copying finals" + count
        case .records: return "Updating records"
        case .hold: return "Setting the old finals aside" + count
        case .f1: return "Renaming the RAW Workbench folder"
        case .f2: return "Pausing the Finals to Photos sync"
        case .f3: return "Renaming the iCloud folder"
        case .f4: return "Updating the records' folders"
        case .f5: return "Following the folder in LightTable"
        case .f6: return "Updating the Photos record"
        case .f7: return "Renaming the Vault folder"
        case .vault: return "Renaming the finals on the Vault" + count
        case .settle: return "Waiting for iCloud to settle"
        case .map: return "Writing the rename map"
        case .trash: return "Moving the old finals to the Trash" + count
        case .finished: return "Done"
        }
    }

    static func checkingHashes(_ done: Int, of total: Int) -> String { "Checking hashes \(done) of \(total)" }

    static func settling(minutesLeft: Int) -> String {
        "Waiting for iCloud to settle (\(minutesLeft) min left)"
    }

    static func photos(_ failure: PhotosLedger.Failure) -> String {
        switch failure {
        case let .unwritable(why): return "The Photos map couldn't be written (\(why)). Resume to try again."
        case .notRun: return "The Finals to Photos sync couldn't be run to follow the rename (is it installed?). It stays paused until this is done: Resume once it can run."
        case let .taken(paths): return "The Photos sync already has \(paths.count) of the new paths, so its record was left as it is: \(paths.prefix(3).joined(separator: ", "))."
        case let .unconfirmed(count): return "The Photos sync didn't confirm \(count) of the renamed finals. Resume to try again."
        }
    }
}

extension ShootRenameWords {
    /// The plan in words, for the sheet: what rename_photoshoot's dry run returns (renamePlanJSON), one line each.
    static func planLines(_ j: ShootRename.Journal) -> [String] {
        var out = ["The name \u{201C}\(j.from)\u{201D} is kept as an alias, so searches still find it."]
        let labels = ["F3": "iCloud", "F1": "RAW Workbench", "F7": "Vault"]
        if j.folders.isEmpty {
            out.append("No folder is renamed: the folder keeps the name \(j.folderName).")
        } else {
            for key in ["F3", "F1", "F7"] {
                guard let move = j.folders[key] else { continue }
                out.append("\(labels[key] ?? key) folder: \(URL(fileURLWithPath: move.from).lastPathComponent) to \(URL(fileURLWithPath: move.to).lastPathComponent), renamed in place.")
            }
        }
        if j.files.isEmpty {
            out.append("No finals are renamed.")
        } else {
            out.append("\(j.files.count) finals renamed from \(j.prefix.old.first ?? "") to \(j.prefix.new), each copied and checked first, for example:")
            out += j.files.prefix(3).map { "  \($0.from) to \($0.to)" }
        }
        if !j.skipped.isEmpty {
            out.append("\(j.skipped.count) left as they are:")
            out += j.skipped.prefix(5).map { "  " + $0 }
        }
        out.append(j.records[ShootRename.RecordKey.photosLedger.rawValue] == "skipped"
                   ? "Photos: nothing for the Finals to Photos sync to follow."
                   : "Photos: the Finals to Photos sync's record follows, so nothing is imported twice. Photos keeps its old titles.")
        switch (j.folders["F7"] != nil, j.vaultFinals != nil && !j.files.isEmpty) {
        case (true, true): out.append("Vault: its folder and finals are renamed too.")
        case (true, false): out.append("Vault: its folder is renamed too.")
        case (false, true): out.append("Vault: its finals are renamed too.")
        case (false, false): if !j.folders.isEmpty || !j.files.isEmpty { out.append("Vault: this photoshoot has no folder there, so nothing on the Vault changes.") }
        }
        out += j.notes
        if !j.files.isEmpty { out.append("The old finals go to the Trash only once every check holds.") }
        return out
    }
}
