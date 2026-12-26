//
//  Cleanup.swift
//  LightTable
//
//  Alpha 52: Clean Up RAW Workbench. Once a photoshoot's finals are out, its RAW Workbench
//  copy can go, but only once everything in it is safe on Backup Drive. Never automatic: the File menu, a button on the
//  photoshoot's screen, or one question after Export to Finals or Update finals.
//
//  Two parts. `prepare` (the job's first run) refuses in one sentence when the destination is missing, off or offline,
//  Lightroom Classic is open, the photoshoot is relinked or a recorded path is unsafe; then (1) confirms every original
//  originals.json lists is on Backup Drive at its backup path with the same size and SHA-256 (backups.json's verified row
//  is trusted only while the size and modification time still match; otherwise the backup drive copy is hashed again), and
//  stops with the list if any is missing or different; (2) copies each `<stem>.xmp` beside an original (once, however
//  many originals share the stem) to the same place beside its backup drive copy and (3) the files of `Catalogue/Lightroom`
//  to `<backup drive photoshoot folder>/Catalogue/Lightroom`, with alpha 50's verified copy, except the previews inside a
//  `*.lrdata` folder, checked by size and modification time only (the decision). Never over a file; a different
//  file already there is left, with ours, and reported. A link anywhere on the workbench side, a lock or journal file,
//  or a folder that can't be read keeps the whole catalog in the workbench. Nothing is moved yet.
//
//  `clear` (after the one confirmation, while the check is under ten minutes old and nothing expired it) moves to the
//  Trash only what was verified, and only while, just before each move, the destination is still on and online, the
//  backup drive copy still has the size and time it had and is not the workbench file itself, and the workbench file is the
//  very file checked (size, time, inode). The catalog goes whole or not at all, against a fresh listing. Folders stay.
//  cleanup-run.json says `clearing` before the first move and records each move as it happens; nothing is ever moved
//  from the journal (a new start checks again).
//

import AppKit
import Foundation
import LightTableKit
import Observation

/// The stand-ins a test puts in place of the disks, Lightroom and the Trash.
struct CleanupSeams: @unchecked Sendable {
    var copy = IngestSeams()
    var destinationPresent: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    var lightroomRunning: () -> Bool = Cleanup.lightroomRunning
    var trash: (URL) throws -> Void = { try BatchDelete.trash($0) }
    /// Each file hashed in full (the tests see which backup drive copies were read again).
    var hashed: ((URL) -> Void)?
    /// Review fix 1: whether the destination (by id) is still switched on, asked again before each move.
    var destinationEnabled: (String) -> Bool = { _ in true }
    /// Each folder path whose spelling is worked out (links, case) when a clean-up starts (the tests see on which thread).
    var resolving: ((String) -> Void)?
    /// Alpha 54: how long a check waits at its confirmation before it ends by itself (nil: `CleanupPlan.lifetime`).
    var checkLifetime: TimeInterval?
}

enum CleanupWords {
    static let menuItem = "Clean Up RAW Workbench…"
    static let prompt = "Your finals are in. Clean up the RAW Workbench for this photoshoot?"
    static let cleanUp = "Clean Up…"
    static let notNow = "Not now"
    static let moveButton = "Move to the Trash"
    static let help = "Check that everything in this photoshoot's RAW Workbench folder is on the Photography Vault (Backup Drive when no Vault is set up), move the XMPs and the Lightroom catalog there, then, once you confirm, move the RAW Workbench copies to the Trash"
    static let lightroomOpen = "Quit Lightroom, then try again: Lightroom Classic is open, and its Lightroom catalog is never moved while it is."
    static let noDestination = "No backup destination is set up yet (Settings › Photoshoots), so nothing was cleaned up."
    static func switchedOff(_ name: String) -> String { "Backing up to \(name) is switched off in Settings, so nothing was cleaned up." }
    static func offline(_ name: String) -> String { "\(name) can't be reached right now (its drive may be offline), so nothing was cleaned up." }
    static let relinked = "This photoshoot is already linked to its backed-up originals, so it has no RAW Workbench copy to clean up."
    static let busy = "Wait until this photoshoot's import or backup is done, then clean up."
    static let noWorkbench = "This photoshoot's RAW Workbench folder can't be reached, so nothing was cleaned up."
    static let unsafe = "A path in originals.json leaves its folder or passes through a link, so nothing was cleaned up."
    static let noOriginals = "This photoshoot has no originals recorded, so there is nothing to clean up."
    static func notBackedUp(_ name: String) -> String { "This photoshoot hasn't been backed up to \(name) yet, so nothing was cleaned up (Back Up Now first)." }
    static func notOnTheBackupDrive(_ count: Int, _ name: String) -> String {
        "\(count) RAW \(count == 1 ? "file isn't" : "files aren't") on \(name) with the same size and checksum, so nothing was moved."
    }
    static let newerJournal = "cleanup-run.json was written by a newer LightTable, so nothing was cleaned up."
    static let stopped = "Stopped before the end; nothing was moved. Clean Up RAW Workbench… checks again from the start."
    static let lightroomNote = "Lightroom will show these photos as missing until you choose Find Missing Folder once per folder."
    static let relinkOffer = "Relink Originals…"
    static let changed = "it changed after it was checked, so it was left"
    static let backupDriveChanged = "its backup copy changed after it was checked, so it was left"
    static let destinationGone = "The backup drive was switched off or went offline after the check, so it was left"
    static let expired = "The check is more than 10 minutes old, or something changed since (a reload, a destination, a drive), so nothing was moved; Check and Copy runs it again."
    static let inProgress = "Clean Up RAW Workbench is under way for this RAW Workbench folder; finish or cancel it first."
    static let sharedWorkbench = "Another photoshoot uses the same RAW Workbench folder, so nothing was cleaned up."
    static let workbenchIsRoot = "This photoshoot's RAW Workbench folder is, or holds, the RAW Workbench location, a persona's folder or a Clients folder, not a folder of its own, so nothing was cleaned up."
    static let workbenchOnDestination = "This photoshoot's RAW Workbench folder is on a backup destination, so nothing was cleaned up."
    /// Alpha 54: a catalog file failed after others had moved; the rest was left, and nothing is lost.
    static func catalogPartlyMoved(_ moved: [String], destination: String) -> String {
        let list = moved.prefix(10).joined(separator: ", ") + (moved.count > 10 ? ", and \(moved.count - 10) more" : "")
        return "Only part of the Lightroom catalog was moved to the Trash (\(list)), so the rest of it was left in the RAW Workbench. Its full checked copy is on \(destination), so nothing is lost, and the photoshoot's link to the Lightroom catalog was not changed."
    }
    static let catalogRestLeft = "another file of the Lightroom catalog could not be moved, so this one was left with the rest"
    static let catalogChanged = "The Lightroom catalog's folder changed after it was checked, so all of the Lightroom catalog was left in the RAW Workbench."
    static let catalogLocked = "The Lightroom catalog's folder holds a lock or journal file (Lightroom may not have closed cleanly), so the Lightroom catalog was left in the RAW Workbench; open and quit Lightroom, then check again."
    static let catalogUnreadable = "Part of the Lightroom catalog's folder can't be read, so the Lightroom catalog was left in the RAW Workbench."
    static let backupQueued = "A backup of this photoshoot is waiting to start, so nothing was cleaned up; clean up once it is done."
    static let batchDeleteRunning = "Batch Delete is moving files to the Trash, so nothing was cleaned up; clean up once it is done."
    static let catalogLightroomOpened = "Lightroom Classic was opened during the clean-up, so all of the Lightroom catalog was left in the RAW Workbench."
    static let xmpKept = "its RAW file is still in the RAW Workbench, so it was left with it"
    /// Combined pass C: video clips stay in the RAW Workbench (the decision pending; the default is never to trash them).
    static let clipKept = "a video clip: Clean Up never moves clips to the Trash"
    // PLACEHOLDER WORDING: The user to change (3f).
    static func patchFoldersMoved(_ n: Int) -> String {
        "With \(n) neural patch \(n == 1 ? "folder" : "folders"), each after its XMP (copied to the backup first)."
    }
    static let patchesChanged = "its neural patches changed after they were checked, so they were left"
    static func patchesNotCopied(_ xmp: String, _ destination: String) -> String {
        "\(xmp)'s neural patches couldn't all be copied to \(destination), so it was left in the RAW Workbench with them."
    }
    static func clipsKept(_ n: Int) -> String {
        n == 1 ? "1 video clip stays in the RAW Workbench: Clean Up never moves clips to the Trash." : "\(n) video clips stay in the RAW Workbench: Clean Up never moves clips to the Trash."
    }
    static let catalogLinked = "The Lightroom catalog's folder is, or holds, a link, so the Lightroom catalog was left in the RAW Workbench."

    static func confirmation(raws: Int, xmps: Int, catalog: Bool, bytes: Int64, destination: String = "Backup Drive", previews: Bool = false) -> String {
        var items = ["\(raws) RAW \(raws == 1 ? "file" : "files")"]
        if xmps > 0 { items.append("\(xmps) \(xmps == 1 ? "XMP" : "XMPs")") }
        if catalog { items.append("the Lightroom catalog") }
        let list = items.count == 1 ? items[0] : items.dropLast().joined(separator: ", ") + " and " + items.last!
        return "Move \(list) (\(IngestJob.bytes(bytes))) from the RAW Workbench to the Trash? Everything is verified on \(destination)"
            + (catalog && previews ? " (previews checked by size)." : ".")
    }
}

/// Review fixes 2c4 and 2c5 (alpha 52): how a clean-up's start sees the folders, worked out off the main thread.
struct CleanupPaths: Sendable {
    var path = ""
    var key = ""
    var keys: [String: String] = [:]
    /// The workbench is a root (the location, a persona's folder or its default one, a Clients folder) or above one.
    var isRoot = false
    var onDestination = false

    /// The key of a path worked out here; one that wasn't (a job started meanwhile) is worked out as it is asked for.
    var keyOf: (String) -> String { { [keys] path in keys[path] ?? Library.workingCopyKey(path) } }

    static func work(_ path: String, others: [String], roots: [String], destinations: [String], resolving: ((String) -> Void)?) -> CleanupPaths {
        var out = CleanupPaths(path: path)
        func key(_ p: String) -> String {
            if let known = out.keys[p] { return known }
            resolving?(p)
            let k = Library.workingCopyKey(p)
            out.keys[p] = k
            return k
        }
        out.key = key(path)
        for other in others { _ = key(other) }
        let inside = out.key.hasSuffix("/") ? out.key : out.key + "/"
        out.isRoot = roots.contains { let k = key($0); return k == out.key || k.hasPrefix(inside) }
        resolving?(path)
        let resolved = OriginalPath.real(path) ?? path
        out.onDestination = destinations.contains { root in
            resolving?(root)
            let r = OriginalPath.real(root) ?? root
            return resolved == r || resolved.hasPrefix(r + "/")
        }
        return out
    }
}

/// One file the clean-up may move, as it was when checked, and its backup drive copy as it was then.
struct CleanupItem: Equatable, Sendable {
    var url: URL
    var key: String
    var size: Int64
    var mtime: Double
    var device: Int64 = 0
    var inode: UInt64 = 0
    var backupDrive: URL?
    var backupDriveSize: Int64 = -1
    var backupDriveMtime: Double = 0
}

/// Slice 3f: an XMP's hidden neural patch folder (`NeuralPatchStore.folder(for:)`) as it was checked: the folder itself
/// (its key, its backup drive copy, the bytes of its patches) and each finished patch file, verified beside the backup drive's XMP.
struct CleanupPatches: Equatable, Sendable {
    var folder: CleanupItem
    var files: [CleanupItem]
}

/// What `prepare` found and did: the RAW files confirmed on Backup Drive, the XMPs and catalog files copied and verified
/// there, and everything that stops or limits the clean-up.
struct CleanupPlan: Equatable {
    var workbench: URL
    var backupDriveOriginals: URL
    var backupDriveShoot: URL
    var destination = ""
    var total = 0
    /// RAW files whose backup drive copy is verified and whose workbench copy is the same file.
    var raws: [CleanupItem] = []
    /// XMPs verified beside their backup drive originals.
    var xmps: [CleanupItem] = []
    /// Review fix 2c2: each XMP's originals (by key), which must have left the RAW Workbench before it does.
    var xmpOriginals: [String: [String]] = [:]
    /// Alpha 72: each XMP's (by key) SidecarWriter leftovers, `.bak` and hidden `.tmp` / `kept` files. Never copied to The
    /// backup drive and never counted; trashed with their XMP, and only if unchanged since this check.
    var xmpExtras: [String: [CleanupItem]] = [:]
    /// Slice 3f: each XMP's (by key) neural patch folder, copied with it and verified. An XMP whose patches could not all
    /// be verified is not in `xmps` (it stays with them). Trashed whole after its XMP, never before it.
    var xmpPatches: [String: CleanupPatches] = [:]
    /// RF3: each RAW's (by key) Super Denoise result. Never copied to Backup Drive (it can be made again); trashed with its
    /// RAW, and only if unchanged since this check.
    var rawCompanions: [String: CleanupItem] = [:]
    /// Catalog files verified in the backup drive's Catalogue/Lightroom.
    var catalog: [CleanupItem] = []
    /// Every catalog file found in the workbench.
    var catalogFiles = 0
    /// Review fixes 2 and 3: why the catalog step was refused (a link, a lock file, an unreadable folder).
    var catalogRefused: String?
    var missing: [String] = []
    var different: [String] = []
    var problems: [String] = []
    var stopped = false
    var refused: String?
    var checkedAt = Date()
    var destinationID = ""
    var destinationRoot: URL?
    /// Previews (inside a `*.lrdata` folder) checked by size and time only.
    var previews = false
    /// Review fix 1: a check older than this is never acted on.
    static let lifetime: TimeInterval = 600
    func expired(now: Date) -> Bool { now.timeIntervalSince(checkedAt) > Self.lifetime || now < checkedAt.addingTimeInterval(-5) }

    var gatePassed: Bool { refused == nil && !stopped && total > 0 && missing.isEmpty && different.isEmpty }
    var catalogComplete: Bool { catalogRefused == nil && catalogFiles > 0 && catalog.count == catalogFiles }
    var bytes: Int64 {
        (raws + xmps + (catalogComplete ? catalog : [])).reduce(0) { $0 + $1.size }
            + raws.reduce(Int64(0)) { $0 + (rawCompanions[$1.key]?.size ?? 0) }
    }
    var confirmation: String {
        CleanupWords.confirmation(raws: raws.count, xmps: xmps.count, catalog: catalogComplete, bytes: bytes, destination: destination, previews: previews)
    }

    var lines: [String] {
        if let refused { return [refused] }
        if stopped { return [CleanupWords.stopped] }
        var out: [String] = []
        func list(_ names: [String]) -> String { names.prefix(20).joined(separator: ", ") + (names.count > 20 ? ", and \(names.count - 20) more" : "") }
        if !missing.isEmpty || !different.isEmpty { out.append(CleanupWords.notOnTheBackupDrive(missing.count + different.count, destination)) }
        if !missing.isEmpty { out.append("Missing on \(destination): \(list(missing)).") }
        if !different.isEmpty { out.append("Different on \(destination): \(list(different)).") }
        out += problems
        return out
    }

    /// The one line left on the photoshoot when the clean-up stops here.
    var summary: String? { gatePassed ? nil : lines.first }
}

struct CleanupResult: Equatable {
    var raws = 0
    var xmps = 0
    var catalog = 0
    /// Slice 3f: neural patch folders moved to the Trash after their XMPs.
    var patchFolders = 0
    var left: [String] = []
    var problems: [String] = []
    var refused: String?

    var lines: [String] {
        if let refused { return [refused] }
        var out = ["Moved to the Trash from the RAW Workbench: \(raws) RAW \(raws == 1 ? "file" : "files"), \(xmps) \(xmps == 1 ? "XMP" : "XMPs")"
                   + (catalog > 0 ? " and the Lightroom catalog (\(catalog) \(catalog == 1 ? "file" : "files"))." : ".")]
        if patchFolders > 0 { out.append(CleanupWords.patchFoldersMoved(patchFolders)) }
        if !left.isEmpty { out.append("Left in the RAW Workbench: \(left.count) (\(left.prefix(20).joined(separator: ", "))), each changed after it was checked.") }
        out += problems
        if raws > 0 || catalog > 0 { out.append(CleanupWords.lightroomNote) }
        return out
    }

    var summary: String? { lines.first }
}

/// cleanup-run.json, beside photoshoot.json: `{"version": 1, "photoshoot", "destination", "status", "cleanedAt",
/// "files": {<path in the RAW Workbench>: {kind: raw | xmp | catalog | patch, state, size, sha256, reason}}, "updated"}`.
/// Slice 3f's `patch` rows (an XMP's neural patch folder, size = its patches' bytes, sha256 empty) are additive, still
/// version 1: a build before them reads every row's kind as plain text, acts only on its own plan, and writes each row
/// back as it read it, so an unknown kind is kept and never acted on (docs/DATA-COMPATIBILITY.md).
enum CleanupJournal {
    static let fileName = "cleanup-run.json"
    static let version = 1

    enum Status: String { case running, stopped, refused, blocked, ready, clearing, finished, cancelled }

    struct Row: Equatable {
        var kind: String
        var state: String
        var size: Int64
        var sha256: String
        var reason: String?
    }

    struct File: Equatable {
        var photoshoot = ""
        var destination = ""
        var status: Status = .running
        var rows: [String: Row] = [:]
        /// Review fix 9: when the last clean-up left nothing of this photoshoot in the RAW Workbench.
        var cleanedAt: Date?
        /// From a newer LightTable (or of an unknown version): read only, never written.
        var newer = false
    }

    private static let stamps: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func url(in shootFolder: URL) -> URL { RecordStore.url(fileName, in: shootFolder) }

    /// Nil when there is none; a file that can't be read reads as newer, so it is never written over.
    static func read(in shootFolder: URL) -> File? {
        let url = url(in: shootFolder)
        if JSONFile.stillDownloading(url) { return File(newer: true) }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var json: [String: Any]?
        var error: NSError?
        FileReads.note(url)
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { json = JSONFile.read($0) }
        guard let json else { return JSONFile.isBlank(url) ? nil : File(newer: true) }
        var file = File(photoshoot: json["photoshoot"] as? String ?? "", destination: json["destination"] as? String ?? "",
                        status: (json["status"] as? String).flatMap(Status.init) ?? .stopped,
                        cleanedAt: (json["cleanedAt"] as? String).flatMap(stamps.date),
                        newer: JSONFile.refusal(json, name: fileName, current: version) != nil)
        for (key, value) in json["files"] as? [String: Any] ?? [:] {
            guard let o = value as? [String: Any], let kind = o["kind"] as? String, let state = o["state"] as? String else { continue }
            file.rows[key] = Row(kind: kind, state: state, size: (o["size"] as? NSNumber)?.int64Value ?? -1, sha256: o["sha256"] as? String ?? "",
                                 reason: o["reason"] as? String)
        }
        return file
    }

    /// Coordinated replace (JSONFile.write): rows and keys this version doesn't know are kept; a newer file is refused.
    static func write(_ file: File, in shootFolder: URL, now: Date = .now) throws {
        try JSONFile.write(url(in: shootFolder), version: version) { old in
            var out = old
            var files = old["files"] as? [String: Any] ?? [:]
            for (key, row) in file.rows {
                var o = files[key] as? [String: Any] ?? [:]
                o["kind"] = row.kind
                o["state"] = row.state
                o["size"] = row.size
                o["sha256"] = row.sha256
                o["reason"] = row.reason ?? NSNull()
                files[key] = o
            }
            out["files"] = files
            out["photoshoot"] = file.photoshoot
            out["destination"] = file.destination
            out["status"] = file.status.rawValue
            if let cleanedAt = file.cleanedAt { out["cleanedAt"] = stamps.string(from: cleanedAt) }
            out["updated"] = stamps.string(from: now)
            return out
        }
    }
}

enum Cleanup {
    /// Lightroom Classic running on this Mac, by its bundle identifier; never quit, only looked at.
    static func lightroomRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains { ($0.bundleIdentifier ?? "").hasPrefix("com.adobe.LightroomClassic") }
    }

    /// The destination the clean-up checks against: the first switched-on one.
    static func destination(in destinations: [BackupDestination]) -> BackupDestination? { destinations.first(where: \.enabled) }

    /// The refusals that need no reading of the photoshoot's files, in one sentence each, or nil.
    static func refusal(_ shoot: Photoshoot, destinations: [BackupDestination], seams: CleanupSeams) -> String? {
        if shoot.record.originalsRelinked { return CleanupWords.relinked }
        guard let first = destinations.first else { return CleanupWords.noDestination }
        guard let d = destination(in: destinations) else { return CleanupWords.switchedOff(first.name) }
        guard let root = d.root else { return CleanupWords.noDestination }
        guard seams.destinationPresent(root.url) else { return CleanupWords.offline(name(d)) }
        if seams.lightroomRunning() { return CleanupWords.lightroomOpen }
        return nil
    }

    private static func name(_ d: BackupDestination) -> String { d.name.isEmpty ? "The backup destination" : d.name }

    /// Review fix 2: Lightroom's lock and journal files (`.lrcat.lock`, `-wal`, `-shm`, `-journal`).
    static func isTransient(_ name: String) -> Bool {
        let n = name.lowercased()
        return [".lock", "-wal", "-shm", "-journal"].contains { n.hasSuffix($0) }
    }

    /// A preview inside a `*.lrdata` folder: checked by size and time only (the decision).
    static func isPreview(_ relative: String) -> Bool {
        (relative as NSString).pathComponents.dropLast().contains { $0.lowercased().hasSuffix(".lrdata") }
    }

    /// Kit seam S2: SidecarWriter's compare-and-swap stamp, in LightTableKit.
    typealias Stamp = PathStamp

    static func stamp(_ url: URL) -> Stamp? { PathStamp.of(url) }

    /// The catalog folder's regular files, or why the catalog step is refused (a link on the way or inside, a lock or
    /// journal file, a folder that can't be read). Links are never followed.
    static func catalogListing(_ workbench: URL) -> (files: [(url: URL, relative: String)], refusal: String?) {
        let catalogue = workbench.appending(path: LightroomCatalogue.folderName, directoryHint: .isDirectory)
        let folder = LightroomCatalogue.folder(ofWorkbench: workbench)
        for level in [catalogue, folder] {
            guard let s = stamp(level) else { return ([], nil) }
            if s.link { return ([], CleanupWords.catalogLinked) }
        }
        var unreadable = false
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [],
                                                        errorHandler: { _, _ in unreadable = true; return true }) else {
            return ([], CleanupWords.catalogUnreadable)
        }
        var files: [(URL, String)] = []
        var refusal: String?
        for case let url as URL in walk {
            let relative = Ingest.relative(url, in: folder)
            if url.lastPathComponent == ".DS_Store" || url.lastPathComponent.hasSuffix(".lighttable-partial") { continue }
            guard let s = stamp(url) else { unreadable = true; continue }
            if s.link { refusal = refusal ?? CleanupWords.catalogLinked; continue }
            if s.regular {
                if isTransient(url.lastPathComponent) { refusal = refusal ?? CleanupWords.catalogLocked }
                files.append((url, relative))
            } else if access(url.path, R_OK | X_OK) != 0 {
                unreadable = true
            }
        }
        if unreadable { refusal = refusal ?? CleanupWords.catalogUnreadable }
        return (files, refusal)
    }

    /// The XMPs among `names` for the original called `original`: `<stem>.xmp` with the stem as written, or (alpha 68,
    /// as BatchDelete) `<original>.xmp` in any case; the extension in any case.
    static func xmpNames(of original: String, in names: [String]) -> [String] {
        let stem = (original as NSString).deletingPathExtension
        return names.filter {
            let base = ($0 as NSString).deletingPathExtension
            return ($0 as NSString).pathExtension.lowercased() == "xmp" && (base == stem || base.lowercased() == original.lowercased())
        }
    }

    /// Alpha 72: what SidecarWriter leaves beside the XMP called `xmp`: `<xmp>.bak`, and the hidden `.<xmp>-lighttable-…`
    /// files it makes (`.tmp`, or `-kept-`) while writing. Only exactly those names, the XMP's name as written.
    static func xmpExtraNames(of xmp: String, in names: [String]) -> [String] {
        names.filter {
            $0 == xmp + ".bak" || ($0.hasPrefix("." + xmp + "-lighttable-") && ($0.hasSuffix(".tmp") || $0.contains("-lighttable-kept-")))
        }
    }

    /// Something of this photoshoot is still in its RAW Workbench folder: an original, an XMP beside one, a catalog file.
    static func workbenchHasCopy(_ shoot: Photoshoot) -> Bool {
        guard !shoot.record.photoDumpPath.isEmpty, !shoot.record.originalsRelinked else { return false }
        let workbench = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        var listings: [URL: [String]] = [:]
        // Alpha 55: not knowing what is there is never "nothing is there".
        guard let index = OriginalsIndex.readChecked(in: shoot.folder, workingCopy: OriginalsIndex.workingCopy(of: shoot)) else { return true }
        // Combined pass C: a video clip is never cleaned up, so one left there is not a copy still to clean up.
        for e in index.values where e.removed == nil && !Originals.isVideo(URL(fileURLWithPath: e.path)) {
            guard let url = OriginalPath.safe(e.path, in: workbench) else { continue }
            if stamp(url) != nil { return true }
            // Review fix 2c3: an XMP's extension in any case.
            let folder = url.deletingLastPathComponent()
            let names = listings[folder] ?? ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            listings[folder] = names
            if !xmpNames(of: url.lastPathComponent, in: names).isEmpty { return true }
        }
        return !catalogListing(workbench).files.isEmpty
    }

    /// Review fix 9: cleaned before, and nothing of this photoshoot is in the workbench now. Reads disks: off the main thread.
    static func alreadyCleaned(_ shoot: Photoshoot) -> Bool {
        CleanupJournal.read(in: shoot.folder)?.cleanedAt != nil && !workbenchHasCopy(shoot)
    }

    /// Steps 1 to 3: nothing is moved here. Runs on the caller's thread: call it off the main one.
    static func prepare(_ shoot: Photoshoot, to d: BackupDestination, cancel: IngestCancel = IngestCancel(), seams: CleanupSeams = CleanupSeams(),
                        progress: (IngestProgress) -> Void = { _ in }) -> CleanupPlan {
        let workbench = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        let none = URL(fileURLWithPath: "/")
        var plan = CleanupPlan(workbench: workbench, backupDriveOriginals: none, backupDriveShoot: none, destination: name(d))
        plan.destinationID = d.id
        plan.destinationRoot = d.root?.url
        if let refusal = refusal(shoot, destinations: [d], seams: seams) { plan.refused = refusal; return plan }
        guard !shoot.record.photoDumpPath.isEmpty, PhotoshootPlan.isFolder(workbench) else { plan.refused = CleanupWords.noWorkbench; return plan }
        let old = CleanupJournal.read(in: shoot.folder)
        if old?.newer == true { plan.refused = CleanupWords.newerJournal; return plan }
        let index = BackupIndex.read(in: shoot.folder)
        if index.newer { plan.refused = BackupWords.newerIndex; return plan }
        guard let backed = index.destinations[d.id], !backed.path.isEmpty else { plan.refused = CleanupWords.notBackedUp(name(d)); return plan }
        plan.backupDriveOriginals = URL(fileURLWithPath: backed.path, isDirectory: true)
        plan.backupDriveShoot = plan.backupDriveOriginals.deletingLastPathComponent()
        guard let index = OriginalsIndex.readChecked(in: shoot.folder, workingCopy: OriginalsIndex.workingCopy(of: shoot)) else { plan.refused = OriginalsIndex.notReady("nothing was moved"); return plan }
        let entries = index.values.filter { $0.removed == nil }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        // Alpha 51's path rules: one unsafe path and nothing is made or moved.
        var places: [(OriginalEntry, URL, URL)] = []
        for e in entries {
            guard let here = OriginalPath.safe(e.path, in: workbench), let there = OriginalPath.safe(e.path, in: plan.backupDriveOriginals) else {
                plan.refused = CleanupWords.unsafe
                return plan
            }
            places.append((e, here, there))
        }
        guard !entries.isEmpty else { plan.refused = CleanupWords.noOriginals; return plan }
        plan.total = entries.count

        var journal = old ?? CleanupJournal.File()
        journal.photoshoot = shoot.record.id
        journal.destination = d.id
        journal.status = .running
        func save(_ status: CleanupJournal.Status) {
            journal.status = status
            do { try CleanupJournal.write(journal, in: shoot.folder) } catch { plan.problems.append("cleanup-run.json couldn't be written (\(error.localizedDescription)).") }
        }
        save(.running)

        // What steps 2 and 3 will look at, listed first so the progress has one total. Review fix 4: each XMP once,
        // however many originals (a RAW and its JPEG) share its stem.
        var listings: [URL: [String]] = [:]
        var xmpCandidates: [(url: URL, key: String)] = []
        var seenXMP = Set<String>()
        for (e, here, _) in places {
            let folder = here.deletingLastPathComponent()
            let names = listings[folder] ?? ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            listings[folder] = names
            for name in xmpNames(of: here.lastPathComponent, in: names) {
                let dir = (e.path as NSString).deletingLastPathComponent
                let key = dir.isEmpty ? name : dir + "/" + name
                plan.xmpOriginals[key, default: []].append(e.path)
                // Review fix 3: no link on the way, and the XMP itself a regular file.
                guard seenXMP.insert(key).inserted, let url = OriginalPath.safe(key, in: workbench), stamp(url)?.regular == true else { continue }
                xmpCandidates.append((url, key))
                for extra in xmpExtraNames(of: name, in: names) {
                    let extraKey = dir.isEmpty ? extra : dir + "/" + extra
                    guard let extraURL = OriginalPath.safe(extraKey, in: workbench), let s = stamp(extraURL), s.regular else { continue }
                    plan.xmpExtras[key, default: []].append(CleanupItem(url: extraURL, key: extraKey, size: s.size, mtime: s.mtime, device: s.device, inode: s.inode))
                }
            }
        }
        let listed = catalogListing(workbench)
        let catalogCandidates = listed.refusal == nil ? listed.files : []
        if let refusal = listed.refusal {
            plan.catalogRefused = refusal
            plan.catalogFiles = max(listed.files.count, 1)
            plan.problems.append(refusal)
        }
        let otherBytes = xmpCandidates.reduce(Int64(0)) { $0 + (stamp($1.url)?.size ?? 0) } + catalogCandidates.reduce(Int64(0)) { $0 + (stamp($1.url)?.size ?? 0) }
        let bytesTotal = entries.reduce(0) { $0 + $1.size } + otherBytes
        let filesTotal = entries.count + xmpCandidates.count + catalogCandidates.count
        var bytesDone: Int64 = 0, filesDone = 0
        func report(_ name: String, _ extra: Int64 = 0) {
            progress(IngestProgress(done: filesDone, total: filesTotal, name: name, bytesDone: bytesDone + extra, bytesTotal: bytesTotal))
        }
        func hash(_ url: URL) -> String? {
            seams.hashed?(url)
            return try? Ingest.hash(url, cancel: cancel)
        }
        func item(_ url: URL, _ key: String, _ s: Stamp, backupDrive: URL) -> CleanupItem {
            let b = stamp(backupDrive)
            return CleanupItem(url: url, key: key, size: s.size, mtime: s.mtime, device: s.device, inode: s.inode, backupDrive: backupDrive,
                               backupDriveSize: b?.size ?? -1, backupDriveMtime: b?.mtime ?? 0)
        }

        // Step 1: every original on Backup Drive, the same size and SHA-256. The gate for everything below.
        var keptClips = 0
        for (e, here, there) in places {
            report(e.name)
            if cancel.isCancelled { plan.stopped = true; save(.stopped); return plan }
            defer { bytesDone += e.size; filesDone += 1 }
            guard let backupDrive = stamp(there) else {
                plan.missing.append(e.path)
                journal.rows[e.path] = .init(kind: "raw", state: "missing", size: e.size, sha256: e.sha256, reason: "not on \(name(d))")
                continue
            }
            let local = stamp(here)
            let sameFile = local.map { $0.regular && $0.size == e.size && abs($0.mtime - backupDrive.mtime) < 1e-6 } ?? false
            var backupDriveGood = backupDrive.regular && backupDrive.size == e.size
            if backupDriveGood {
                let row = backed.rows[e.path]
                let trusted = row?.state == .verified && row?.sha256 == e.sha256 && sameFile
                if !trusted {
                    backupDriveGood = hash(there) == e.sha256
                    if cancel.isCancelled { plan.stopped = true; save(.stopped); return plan }
                }
            }
            guard backupDriveGood else {
                plan.different.append(e.path)
                journal.rows[e.path] = .init(kind: "raw", state: "different", size: e.size, sha256: e.sha256, reason: "not the same size and checksum on \(name(d))")
                continue
            }
            guard let local, local.regular else {
                journal.rows[e.path] = .init(kind: "raw", state: "verified", size: e.size, sha256: e.sha256, reason: "not in the RAW Workbench")
                continue
            }
            // Combined pass C: a video clip is checked like every original (the gate), but never moved to the Trash.
            if Originals.isVideo(here) {
                keptClips += 1
                journal.rows[e.path] = .init(kind: "raw", state: "left", size: local.size, sha256: e.sha256, reason: CleanupWords.clipKept)
                continue
            }
            // The workbench copy goes only when it is the very bytes now verified on Backup Drive, and not the backup drive copy itself.
            let sameInode = local.device == backupDrive.device && local.inode == backupDrive.inode
            if !sameInode, sameFile || (local.size == e.size && hash(here) == e.sha256) {
                plan.raws.append(item(here, e.path, local, backupDrive: there))
                if let derived = Companions.derived(of: here), let s = stamp(derived) {
                    let dir = (e.path as NSString).deletingLastPathComponent
                    let key = (dir.isEmpty ? "" : dir + "/") + derived.lastPathComponent
                    plan.rawCompanions[e.path] = CleanupItem(url: derived, key: key, size: s.size, mtime: s.mtime, device: s.device, inode: s.inode)
                }
                journal.rows[e.path] = .init(kind: "raw", state: "verified", size: e.size, sha256: e.sha256, reason: nil)
            } else {
                plan.problems.append("\(e.path) in the RAW Workbench isn't the file that was imported, so it will be left.")
                journal.rows[e.path] = .init(kind: "raw", state: "left", size: local.size, sha256: e.sha256, reason: "not the file that was imported")
            }
        }
        if keptClips > 0 { plan.problems.append(CleanupWords.clipsKept(keptClips)) }
        guard plan.missing.isEmpty, plan.different.isEmpty else { save(.blocked); return plan }

        // Free space on Backup Drive for the XMPs and the catalog, a gigabyte kept free (as for backups).
        if let free = seams.copy.freeSpace(plan.backupDriveShoot), otherBytes > 0, otherBytes > free - Ingest.reserve {
            plan.refused = "Not enough free space on \(name(d)) for the XMPs and the Lightroom catalog: they need \(IngestJob.bytes(otherBytes)) plus 1 GB kept free, and \(IngestJob.bytes(free)) is free. Nothing was moved."
            save(.refused)
            return plan
        }

        let tag = seams.copy.partialTag ?? UUID().uuidString
        /// Puts `file` at `target` verified, or says why not. A file already there counts only when it is the same bytes
        /// (a preview: the same size and time).
        func place(_ file: URL, at target: URL, label: String, bySize: Bool) -> (ok: Bool, sha: String) {
            guard let s = stamp(file), s.regular else { return (false, "") }
            if let there = stamp(target) {
                if bySize {
                    if there.regular, there.size == s.size, abs(there.mtime - s.mtime) < 1e-6 { return (true, "") }
                    plan.problems.append("A different \(label) is already on \(name(d)) (\(PhotoshootPlan.shown(target))); both were left as they are.")
                    return (false, "")
                }
                let mine = hash(file)
                if there.regular, there.size == s.size, let mine, hash(target) == mine { return (true, mine) }
                plan.problems.append("A different \(label) is already on \(name(d)) (\(PhotoshootPlan.shown(target))); both were left as they are.")
                return (false, mine ?? "")
            }
            do {
                if bySize {
                    try copyBySize(file, s, into: target, tag: tag, seams: seams.copy)
                    report(file.lastPathComponent, s.size)
                    return (true, "")
                }
                var written: Int64 = 0
                let sha = try Ingest.copy(file, into: target, expected: (s.size, s.mtime), tag: tag, source: workbench, cancel: cancel, seams: seams.copy,
                                          afterWrite: nil, chunkRead: {}, keepMode: true, wrote: { written += $0; report(file.lastPathComponent, written) })
                return (true, sha)
            } catch is CancellationError {
                return (false, "")
            } catch {
                plan.problems.append("\(label) couldn't be copied to \(name(d)) (\(error.localizedDescription)), so it was left as it is.")
                return (false, "")
            }
        }

        /// Slice 3f: the XMP's neural patch folder beside its backup drive copy, every finished patch verified (a folder already
        /// there is used, a file in it only when it is the same bytes; nothing is ever replaced). True when there is no
        /// folder or every patch is there; its `patch` row says which.
        func placePatches(of xmp: URL, key: String, backupDriveXMP: URL) -> Bool {
            let here = NeuralPatchStore.folder(for: xmp)
            guard stamp(here) != nil else { return true }
            let folderKey = ((key as NSString).deletingLastPathComponent as NSString).appendingPathComponent(here.lastPathComponent)
            let there = NeuralPatchStore.folder(for: backupDriveXMP)
            func left(_ why: String) -> Bool {
                plan.problems.append(CleanupWords.patchesNotCopied(key, name(d)))
                journal.rows[folderKey] = .init(kind: "patch", state: "left", size: -1, sha256: "", reason: why)
                return false
            }
            guard BatchDelete.isPlainFolder(here), let s = stamp(here) else { return left("not a plain folder") }
            if stamp(there) == nil {
                do { try FileManager.default.createDirectory(at: there, withIntermediateDirectories: false) } catch { return left("couldn't be made on \(name(d))") }
            } else if !BatchDelete.isPlainFolder(there) {
                return left("something else is in its place on \(name(d))")
            }
            var files: [CleanupItem] = []
            var bytes: Int64 = 0
            for id in NeuralPatchStore.files(sidecar: xmp) {
                let file = here.appendingPathComponent("\(id).png")
                let target = there.appendingPathComponent("\(id).png")
                guard let fs = stamp(file), fs.regular else { return left("\(id).png is not a plain file") }
                guard place(file, at: target, label: folderKey + "/" + id + ".png", bySize: false).ok else { return left("not verified on \(name(d))") }
                files.append(item(file, folderKey + "/" + id + ".png", fs, backupDrive: target))
                bytes += fs.size
            }
            plan.xmpPatches[key] = CleanupPatches(folder: CleanupItem(url: here, key: folderKey, size: bytes, mtime: s.mtime, device: s.device,
                                                                      inode: s.inode, backupDrive: there), files: files)
            journal.rows[folderKey] = .init(kind: "patch", state: "verified", size: bytes, sha256: "", reason: nil)
            return true
        }

        // Step 2: each XMP beside its original on Backup Drive (slice 3f: with its neural patch folder).
        for x in xmpCandidates {
            if cancel.isCancelled { plan.stopped = true; save(.stopped); return plan }
            let size = stamp(x.url)?.size ?? 0
            defer { bytesDone += size; filesDone += 1 }
            report(x.url.lastPathComponent)
            guard let target = OriginalPath.safe(x.key, in: plan.backupDriveOriginals), let s = stamp(x.url) else { continue }
            let (placed, sha) = place(x.url, at: target, label: x.key, bySize: false)
            if cancel.isCancelled { plan.stopped = true; save(.stopped); return plan }
            let ok = placed && placePatches(of: x.url, key: x.key, backupDriveXMP: target)
            if cancel.isCancelled { plan.stopped = true; save(.stopped); return plan }
            if ok { plan.xmps.append(item(x.url, x.key, s, backupDrive: target)) }
            journal.rows[x.key] = .init(kind: "xmp", state: ok ? "verified" : "left", size: s.size, sha256: sha,
                                        reason: ok ? nil : placed ? "its neural patches weren't all verified on \(name(d))" : "not verified on \(name(d))")
        }

        // Step 3: the catalog's files to <backup drive photoshoot folder>/Catalogue/Lightroom, only those two folders made
        // (one level at a time, in a photoshoot folder that is already there) and the catalog's own folders inside.
        if !catalogCandidates.isEmpty {
            plan.catalogFiles = catalogCandidates.count
            let backupDriveCatalog = LightroomCatalogue.folder(ofWorkbench: plan.backupDriveShoot)
            var madeFolders = PhotoshootPlan.isFolder(plan.backupDriveShoot)
            if madeFolders {
                for folder in [backupDriveCatalog.deletingLastPathComponent(), backupDriveCatalog] where !PhotoshootPlan.isFolder(folder) {
                    do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) } catch {
                        plan.problems.append("Couldn't make \(PhotoshootPlan.shown(folder)) on \(name(d)): \(error.localizedDescription). The Lightroom catalog was left in the RAW Workbench.")
                        madeFolders = false
                        break
                    }
                }
            } else {
                plan.problems.append("\(PhotoshootPlan.shown(plan.backupDriveShoot)) isn't on \(name(d)), so the Lightroom catalog was left in the RAW Workbench.")
            }
            for c in catalogCandidates {
                if cancel.isCancelled { plan.stopped = true; save(.stopped); return plan }
                let size = stamp(c.url)?.size ?? 0
                defer { bytesDone += size; filesDone += 1 }
                report(c.url.lastPathComponent)
                let key = LightroomCatalogue.folderName + "/" + LightroomCatalogue.lightroomName + "/" + c.relative
                guard madeFolders, let target = OriginalPath.safe(c.relative, in: backupDriveCatalog), let s = stamp(c.url) else { continue }
                var ok = true
                var folder = backupDriveCatalog
                for part in (c.relative as NSString).pathComponents.dropLast() {
                    folder = folder.appending(path: part, directoryHint: .isDirectory)
                    if !PhotoshootPlan.isFolder(folder) {
                        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) } catch { ok = false; break }
                    }
                }
                let preview = isPreview(c.relative)
                if preview { plan.previews = true }
                let (placed, sha) = ok ? place(c.url, at: target, label: key, bySize: preview) : (false, "")
                if cancel.isCancelled { plan.stopped = true; save(.stopped); return plan }
                if placed { plan.catalog.append(item(c.url, c.relative, s, backupDrive: target)) }
                journal.rows[key] = .init(kind: "catalog", state: placed ? "verified" : "left", size: s.size, sha256: sha,
                                          reason: placed ? (preview ? "checked by size and time" : nil) : "not verified on \(name(d))")
            }
        }
        report("")
        plan.checkedAt = Date()
        save(.ready)
        return plan
    }

    /// A preview's copy: a unique hidden partial file made new (never a file or link already there), then the source's
    /// times and permissions, its size checked, and RENAME_EXCL. Size and time only, by the decision.
    static func copyBySize(_ file: URL, _ s: Stamp, into target: URL, tag: String, seams: IngestSeams) throws {
        let partial = target.deletingLastPathComponent().appending(path: ".\(target.lastPathComponent).\(tag).lighttable-partial")
        guard copyfile(file.path, partial.path, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_EXCL | COPYFILE_NOFOLLOW)) == 0 else {
            throw Ingest.Failure(message: "the copy couldn't be made (\(String(cString: strerror(errno))))")
        }
        do {
            let fd = open(partial.path, O_RDONLY | O_NOFOLLOW)
            guard fd >= 0 else { throw Ingest.Failure(message: "the copy couldn't be opened") }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, Int64(info.st_size) == s.size else { throw Ingest.Failure(message: "the copy isn't the same size") }
            var source = stat()
            guard lstat(file.path, &source) == 0 else { throw Ingest.Failure(message: "it was gone before the copy was finished") }
            var times = [source.st_atimespec, source.st_mtimespec]
            guard futimens(fd, &times) == 0, fchmod(fd, source.st_mode & 0o777) == 0 else { throw Ingest.Failure(message: "the copy's time couldn't be set") }
            guard renamex_np(partial.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
                throw Ingest.Failure(message: "a file named \(target.lastPathComponent) is already there; nothing was overwritten")
            }
        } catch {
            if FileManager.default.fileExists(atPath: partial.path) { seams.discard(partial) }
            throw error
        }
    }

    /// Step 4, after the one confirmation: only what `prepare` verified, and only while each file and its backup drive copy are
    /// still as they were checked and the destination is on and online, goes to the Trash (the seam; never removed).
    /// The catalog goes whole or not at all, against a fresh listing. Folders stay.
    static func clear(_ plan: CleanupPlan, shoot: Photoshoot, cancel: IngestCancel = IngestCancel(), seams: CleanupSeams = CleanupSeams(), now: Date = .now,
                      progress: (IngestProgress) -> Void = { _ in }) -> CleanupResult {
        var result = CleanupResult()
        guard plan.gatePassed else { result.refused = plan.lines.first ?? CleanupWords.noOriginals; return result }
        if plan.expired(now: now) { result.refused = CleanupWords.expired; return result }
        if seams.lightroomRunning() { result.refused = CleanupWords.lightroomOpen; return result }
        var journal = CleanupJournal.read(in: shoot.folder) ?? CleanupJournal.File(photoshoot: shoot.record.id)
        if journal.newer { result.refused = CleanupWords.newerJournal; return result }
        func save(_ status: CleanupJournal.Status) {
            journal.status = status
            do { try CleanupJournal.write(journal, in: shoot.folder) } catch { result.problems.append("cleanup-run.json couldn't be written (\(error.localizedDescription)).") }
        }

        /// Why `item` may not move now, or nil.
        func unsafeNow(_ item: CleanupItem) -> String? {
            guard seams.destinationEnabled(plan.destinationID), plan.destinationRoot.map(seams.destinationPresent) ?? false else { return CleanupWords.destinationGone }
            guard let here = stamp(item.url), here.regular, here.size == item.size, abs(here.mtime - item.mtime) < 1e-6,
                  here.device == item.device, here.inode == item.inode else { return CleanupWords.changed }
            guard let backupDriveURL = item.backupDrive, let backupDrive = stamp(backupDriveURL), backupDrive.regular, backupDrive.size == item.backupDriveSize, abs(backupDrive.mtime - item.backupDriveMtime) < 1e-6,
                  !(backupDrive.device == here.device && backupDrive.inode == here.inode) else { return CleanupWords.backupDriveChanged }
            return nil
        }

        // The catalog, whole or not at all: the same set of files, each as checked, against a fresh listing.
        var catalog = plan.catalogComplete ? plan.catalog : []
        var catalogLeft: String?
        if !catalog.isEmpty {
            let fresh = catalogListing(plan.workbench)
            let sameSet = fresh.refusal == nil && Set(fresh.files.map(\.relative)) == Set(catalog.map(\.key))
            if !sameSet || catalog.contains(where: { unsafeNow($0) != nil }) {
                result.problems.append(CleanupWords.catalogChanged)
                catalog = []
            }
        }
        // Review fix 2c2: the RAW files first, then each XMP only once its originals have all left the RAW Workbench,
        // then the catalog.
        let items = plan.raws.map { ("raw", $0) } + plan.xmps.map { ("xmp", $0) } + catalog.map { ("catalog", $0) }
        let bytesTotal = items.reduce(0) { $0 + $1.1.size }
        var bytesDone: Int64 = 0
        var trashedRaws = Set<String>()
        let planned = Set(plan.raws.map(\.key))
        /// Every original of the XMP moved this time, or already gone before the check and not in it.
        func originalsGone(_ xmp: CleanupItem) -> Bool {
            guard let originals = plan.xmpOriginals[xmp.key], !originals.isEmpty else { return false }
            return originals.allSatisfy { key in
                trashedRaws.contains(key) || (!planned.contains(key) && OriginalPath.safe(key, in: plan.workbench).map { stamp($0) == nil } == true)
            }
        }
        /// RF3: a RAW's Super Denoise result goes after it, only if it is still the file seen at the check.
        func trashCompanion(of rawKey: String) {
            guard let companion = plan.rawCompanions[rawKey] else { return }
            guard let here = stamp(companion.url), here.regular, here.size == companion.size, abs(here.mtime - companion.mtime) < 1e-6,
                  here.device == companion.device, here.inode == companion.inode else { return }
            do {
                try seams.trash(companion.url)
                journal.rows[companion.key] = .init(kind: "raw", state: "trashed", size: companion.size, sha256: "", reason: nil)
            } catch {
                result.problems.append("\(companion.key) couldn't be moved to the Trash (\(error.localizedDescription)); it was left.")
            }
        }
        /// Alpha 72: an XMP's writer leftovers go after it, each only if it is still the file seen at the check.
        func trashExtras(of xmpKey: String) {
            for extra in plan.xmpExtras[xmpKey] ?? [] {
                guard let here = stamp(extra.url), here.regular, here.size == extra.size, abs(here.mtime - extra.mtime) < 1e-6,
                      here.device == extra.device, here.inode == extra.inode else { continue }
                do {
                    try seams.trash(extra.url)
                    journal.rows[extra.key] = .init(kind: "xmp", state: "trashed", size: extra.size, sha256: "", reason: nil)
                } catch {
                    result.problems.append("\(extra.key) couldn't be moved to the Trash (\(error.localizedDescription)); it was left.")
                }
            }
        }
        /// Slice 3f: an XMP's neural patch folder goes after it, whole, and only if it is the folder checked with the same
        /// finished patches, each still as copied (and its backup drive copy too). Otherwise it stays, its row says why, and
        /// nothing is lost (the XMP is in the Trash, the patches here and on Backup Drive).
        func trashPatches(of xmp: CleanupItem) {
            guard let patches = plan.xmpPatches[xmp.key] else { return }
            let folder = patches.folder
            var row = journal.rows[folder.key] ?? .init(kind: "patch", state: "verified", size: folder.size, sha256: "", reason: nil)
            let sameFolder = BatchDelete.isPlainFolder(folder.url) && stamp(folder.url).map { $0.device == folder.device && $0.inode == folder.inode } == true
            let sameFiles = NeuralPatchStore.files(sidecar: xmp.url) == patches.files.map { String($0.url.lastPathComponent.dropLast(4)) }
            if sameFolder, sameFiles, !patches.files.contains(where: { unsafeNow($0) != nil }) {
                do {
                    try seams.trash(folder.url)
                    result.patchFolders += 1
                    row.state = "trashed"
                    row.reason = nil
                } catch {
                    result.problems.append("\(folder.key) couldn't be moved to the Trash (\(error.localizedDescription)); it was left.")
                    row.state = "left"
                    row.reason = error.localizedDescription
                }
            } else {
                result.problems.append("\(folder.key): \(CleanupWords.patchesChanged).")
                row.state = "left"
                row.reason = CleanupWords.patchesChanged
            }
            journal.rows[folder.key] = row
        }
        var catalogChecked = false
        // Alpha 54: once the catalog's first file is on its way, Stop waits for the rest of it; and after any catalog
        // file fails, the rest of the catalog stays where it is, with one sentence saying which files moved.
        var catalogStarted = false, catalogBroken = false, stopped = false
        var catalogMoved: [String] = []
        // Review fix 7: the journal says so before anything moves, and each move as it happens.
        save(.clearing)
        for (at, (kind, item)) in items.enumerated() {
            if cancel.isCancelled, !catalogStarted {
                stopped = true
                break
            }
            progress(IngestProgress(done: at, total: items.count, name: item.url.lastPathComponent, bytesDone: bytesDone, bytesTotal: bytesTotal))
            bytesDone += item.size
            let key = kind == "catalog" ? LightroomCatalogue.folderName + "/" + LightroomCatalogue.lightroomName + "/" + item.key : item.key
            var row = journal.rows[key] ?? .init(kind: kind, state: "verified", size: item.size, sha256: "", reason: nil)
            // Review fix 2b: just before the catalog's first move, Lightroom and a fresh listing again; either changed
            // and none of the catalog moves.
            if kind == "catalog", !catalogChecked {
                catalogChecked = true
                let fresh = catalogListing(plan.workbench)
                if seams.lightroomRunning() {
                    catalogLeft = CleanupWords.catalogLightroomOpened
                } else if fresh.refusal != nil || Set(fresh.files.map(\.relative)) != Set(catalog.map(\.key)) || catalog.contains(where: { unsafeNow($0) != nil }) {
                    catalogLeft = CleanupWords.catalogChanged
                }
                if let catalogLeft { result.problems.append(catalogLeft) }
            }
            let why: String? = kind == "catalog" && catalogLeft != nil ? catalogLeft
                : kind == "catalog" && catalogBroken ? CleanupWords.catalogRestLeft
                : kind == "xmp" && !originalsGone(item) ? CleanupWords.xmpKept : unsafeNow(item)
            if let why {
                if kind == "raw" {
                    result.left.append(item.key)
                } else if kind == "xmp" || (catalogLeft == nil && !catalogBroken) {
                    result.problems.append("\(item.key): \(why).")
                }
                if kind == "catalog" { catalogBroken = true }
                row.state = "left"
                row.reason = why
                journal.rows[key] = row
                continue
            }
            if kind == "catalog" { catalogStarted = true }
            do {
                try seams.trash(item.url)
                switch kind {
                case "xmp":
                    result.xmps += 1
                    trashExtras(of: item.key)
                    trashPatches(of: item)
                case "catalog":
                    result.catalog += 1
                    catalogMoved.append(item.key)
                default:
                    result.raws += 1
                    trashedRaws.insert(item.key)
                    trashCompanion(of: item.key)
                }
                row.state = "trashed"
                row.reason = nil
            } catch {
                result.problems.append("\(item.key) couldn't be moved to the Trash (\(error.localizedDescription)); it was left.")
                if kind == "catalog" { catalogBroken = true }
                row.state = "left"
                row.reason = error.localizedDescription
            }
            journal.rows[key] = row
            save(.clearing)
        }
        progress(IngestProgress(done: items.count, total: items.count, name: "", bytesDone: bytesTotal, bytesTotal: bytesTotal))
        if catalogBroken, !catalogMoved.isEmpty { result.problems.append(CleanupWords.catalogPartlyMoved(catalogMoved, destination: plan.destination)) }
        // The record's link follows the catalog to Backup Drive (photoshoot.json only; the catalog itself is never written).
        if catalogLeft == nil, result.catalog == catalog.count, !catalog.isEmpty, let linked = shoot.record.lightroomCatalog {
            // Compared as written and as standardised: the catalog is gone now, and standardising drops /private only
            // from a path that exists.
            let folder = LightroomCatalogue.folder(ofWorkbench: plan.workbench)
            if let inside = [folder.path, folder.standardizedFileURL.path].lazy.compactMap({ from in
                [linked, URL(fileURLWithPath: linked).standardizedFileURL.path].first { $0.hasPrefix(from + "/") }.map { String($0.dropFirst(from.count + 1)) }
            }).first {
                let moved = LightroomCatalogue.folder(ofWorkbench: plan.backupDriveShoot).appending(path: inside).path
                if let problem = PhotoshootRecord.linkLightroomCatalog(moved, in: shoot.folder) { result.problems.append(problem) }
            }
        }
        if !stopped, !workbenchHasCopy(shoot) { journal.cleanedAt = now }
        save(stopped ? .stopped : .finished)
        return result
    }
}

/// One clean-up, for one photoshoot (BackupJob's shape): the checks and copies run off the main actor with progress
/// at most every 0.2 s and Stop between two pieces; then it waits for the confirmation, and only `confirm` moves files.
@MainActor
@Observable
final class CleanupJob {
    let shoot: Photoshoot
    let destination: BackupDestination
    private(set) var running = false
    private(set) var stopping = false
    private(set) var clearing = false
    private(set) var bytesDone: Int64 = 0
    private(set) var bytesTotal: Int64 = 0
    private(set) var filesDone = 0
    private(set) var filesTotal = 0
    private(set) var plan: CleanupPlan?
    private(set) var result: CleanupResult?
    private(set) var cancelled = false
    /// Review fix 1: the check no longer holds (a reload, a destination change, LightTable back to the front, or age).
    private(set) var expired = false
    @ObservationIgnored var seams = CleanupSeams()
    @ObservationIgnored var onEnd: ((CleanupJob) -> Void)?
    /// Alpha 54: the check was expired (it timed out, or the sheet or the library ended it).
    @ObservationIgnored var onExpire: ((CleanupJob) -> Void)?
    @ObservationIgnored private var expiry: Task<Void, Never>?
    /// The clock the confirmation's age is read from (the tests move it on).
    @ObservationIgnored var now: () -> Date = { Date() }
    @ObservationIgnored private var token = IngestCancel()
    @ObservationIgnored private var task: Task<Void, Never>?

    init(shoot: Photoshoot, destination: BackupDestination) {
        self.shoot = shoot
        self.destination = destination
    }

    var line: String { "\(clearing ? "Moving to the Trash" : "Checking") \(IngestJob.bytes(bytesDone)) of \(IngestJob.bytes(bytesTotal))" }
    var slotText: String { IngestJob.slotFiles(done: filesDone, total: filesTotal) }
    var awaitingConfirmation: Bool {
        guard !running, !cancelled, !expired, result == nil, let plan, plan.gatePassed else { return false }
        return !plan.expired(now: now())
    }
    /// Alpha 54: checked, and not yet confirmed, cancelled or expired by name, whether or not it has timed out.
    private var checkedAndWaiting: Bool { !running && !cancelled && result == nil && plan?.gatePassed == true }
    /// From the check until it ends, including while the confirmation waits.
    var active: Bool { running || awaitingConfirmation }

    /// Alpha 54: also a check that has timed out; `notify` releases what it held back (backups) at once, which a
    /// library reload does itself once it has read the records again.
    func expire(notify: Bool = true) {
        guard checkedAndWaiting, !expired else { return }
        expired = true
        expiry?.cancel()
        if notify { onExpire?(self) }
    }

    func start() {
        guard !running else { return }
        expiry?.cancel()
        token = IngestCancel()
        running = true
        stopping = false
        clearing = false
        cancelled = false
        expired = false
        plan = nil
        result = nil
        let (shoot, destination, token, seams) = (shoot, destination, token, seams)
        let relay = ProgressRelay(deliver: { [weak self] p in Task { @MainActor in self?.apply(p) } })
        task = Task { [weak self] in
            let plan = await Task.detached(priority: .utility) {
                Cleanup.prepare(shoot, to: destination, cancel: token, seams: seams, progress: relay.send)
            }.value
            self?.prepared(plan)
        }
    }

    /// The one confirmation given: moves what was verified to the Trash. An expired plan is never acted on.
    func confirm() {
        guard awaitingConfirmation, let plan else { return }
        expiry?.cancel()
        token = IngestCancel()
        running = true
        clearing = true
        bytesDone = 0
        let (shoot, token, seams) = (shoot, token, seams)
        let relay = ProgressRelay(deliver: { [weak self] p in Task { @MainActor in self?.apply(p) } })
        task = Task { [weak self] in
            let result = await Task.detached(priority: .utility) { Cleanup.clear(plan, shoot: shoot, cancel: token, seams: seams, progress: relay.send) }.value
            self?.cleared(result)
        }
    }

    /// Cancel at the confirmation: nothing moves; the journal says so (written off the main thread).
    func cancelConfirmation() {
        // Alpha 54: also once the check has timed out with nothing to expire it yet (the button can still be on screen).
        guard checkedAndWaiting else { return }
        expiry?.cancel()
        cancelled = true
        let folder = shoot.folder
        task = Task {
            await Task.detached(priority: .utility) {
                guard var journal = CleanupJournal.read(in: folder), !journal.newer else { return }
                journal.status = .cancelled
                try? CleanupJournal.write(journal, in: folder)
            }.value
        }
        onEnd?(self)
    }

    func stop() {
        guard running else { return }
        stopping = true
        token.cancel()
    }

    func finished() async { await task?.value }

    private func apply(_ p: IngestProgress) {
        guard running else { return }
        bytesDone = p.bytesDone
        bytesTotal = p.bytesTotal
        filesDone = p.done
        filesTotal = p.total
    }

    private func prepared(_ plan: CleanupPlan) {
        self.plan = plan
        running = false
        stopping = false
        guard plan.gatePassed else {
            onEnd?(self)
            return
        }
        // Alpha 54: a check left waiting ends by itself when it times out, releasing what it held back.
        let left = max(0, (seams.checkLifetime ?? CleanupPlan.lifetime) - now().timeIntervalSince(plan.checkedAt))
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(left))
            if !Task.isCancelled { self?.expire() }
        }
    }

    private func cleared(_ result: CleanupResult) {
        self.result = result
        running = false
        stopping = false
        clearing = false
        onEnd?(self)
    }
}
