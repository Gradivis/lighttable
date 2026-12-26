//
//  Backup.swift
//  LightTable
//
//  Alpha 51: the BackupJob. A photoshoot's originals are copied from its working copy (never
//  from a card) to a backup destination (Backup Drive), each one verified against the SHA-256 originals.json recorded at
//  ingest: the copy is hashed as it is read and written, read back with the page cache off and hashed again, and put in
//  place (a unique hidden partial file, then RENAME_EXCL) only when both are the recorded one. It reuses alpha 50's
//  `Ingest.copy` and its rules. Per-file state goes to backups.json beside originals.json; photoshoot.json's
//  `backups[].state` carries the summary. Nothing runs while a destination is switched off; the destination's root and
//  the persona (and client) folder must already be there, and only the photoshoot's own folder and its Originals are
//  ever made on it. Nothing on a destination is ever overwritten or deleted, except the job's own partial file.
//

import Foundation
import Observation

/// The stand-ins a test puts in place of the disks: the copy's own (IngestSeams; its `sourcePresent` is the working
/// copy here) and whether the destination's drive is there.
struct BackupSeams: @unchecked Sendable {
    var copy = IngestSeams()
    var destinationPresent: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    /// Slice backup-all: whether Lightroom Classic is open (a catalog in the photoshoot's folder is not copied then).
    var lightroomRunning: () -> Bool = Cleanup.lightroomRunning
}

enum BackupWords {
    static func offline(_ name: String) -> String { "\(name) can't be reached right now (its drive may be offline), so nothing was backed up." }
    static func notSet(_ name: String) -> String { "\(name) has no folder chosen in Settings › Photoshoots, so nothing was backed up." }
    static func missingParent(_ name: String, _ folder: URL) -> String {
        "\(name) has no folder \(PhotoshootPlan.shown(folder)), so nothing was backed up (make it in Finder first; LightTable never makes it)."
    }
    static func madeFolder(_ folder: URL, _ name: String) -> String { "Made the folder \(PhotoshootPlan.shown(folder)) on \(name) for this photoshoot's backup." }
    static func switchedOff(_ name: String) -> String { "Backing up to \(name) is switched off in Settings, so nothing was backed up." }
    static func waiting(_ name: String) -> String { "\(name) is backing up another photoshoot; this one starts as soon as that one is done." }
    static func full(_ name: String) -> String { "\(name) is full, so the backup stopped; every file already checked is kept." }
    static let relinked = "This photoshoot's originals are read from a relinked location, not the RAW Workbench, so there is nothing to back up from."
    static let noDestination = "No backup destination is set up yet (Settings › Photoshoots), so nothing was backed up."
    /// Alpha 55: the state line while originals.json can't be read yet.
    static let indexNotReady = "Backup state not known yet: originals.json is still downloading from iCloud or can't be read"
    /// MULTI-a2.
    static let noOriginalsHere = "This photoshoot has no originals, so there is nothing to back up here; Back Up Now to the Photography Vault takes its Finals, collages and records."
    static let noOriginalsWhat = "No originals: its Finals, collages and records only"
    static let workingCopyGone = "The RAW Workbench folder can't be reached right now (its drive may be offline), so nothing more was backed up."
    static let newerIndex = "backups.json was written by a newer LightTable, so nothing was backed up."
    static func notOurs(_ folder: URL, _ name: String) -> String {
        "A folder called \(folder.lastPathComponent) already exists on \(name) and is not this photoshoot's backup, so nothing was backed up (\(PhotoshootPlan.shown(folder)))."
    }
    static func again(_ name: String) -> String { "This photoshoot is backing up to \(name) now; it backs up again as soon as that run ends, for the files added since." }
    static let clientUnknown = "This photoshoot's client can't be found, so its client folder on the backup is unknown and nothing was backed up."
    static let unsafePath = "its recorded path leaves its folder or passes through a link, so it was not followed"
    static let videoGone = "it is no longer in the photoshoot's Videos folder"
    static let reelNotListed = "it could not be listed in videos.json, so this reel was not copied"
    static let videoChanged = "it changed in the Videos folder since it was recorded; it is recorded again at the next look"
    static let videosGone = "The photoshoot's Videos folder can't be reached right now, so no more videos were backed up."
    /// Review fix 11: what the switch gates (Back Up Now and the automatic start alike).
    static let switchLabel = "Back up originals to this destination"
    static let switchHelp = "While on, Back Up Now copies to it, and a backup also starts by itself after each import that finishes cleanly. While off, nothing is copied to it."
    static let backUpNow = "Back Up Now"
}

/// Combined pass G: Back up now, on the photoshoot's overview: this photoshoot to the Photography Vault, now.
enum VaultBackupWords {
    static let button = "Back Up Now"
    static let help = "Back up the whole photoshoot to the Photography Vault now: originals with their sidecars, videos, every Finals folder, collages and everything else in its folder, checking each copy. What is already there is not copied again; a newer edit replaces the Vault's copy, which is kept in Previous Edits."
    static let noVault = "No Photography Vault is set up yet (Settings › Photoshoots), so nothing was backed up."
    static let ingesting = "Originals are being added to this photoshoot; back up once that has finished."
    static let running = "A backup is already under way; Back Up Now is ready again once it has finished."
    static let nothingLeft = "Every original and video of this photoshoot is already backed up to the Photography Vault."
    static let nothingYet = "This photoshoot has no originals or videos yet, so there is nothing to back up."
}

/// backups.json, beside originals.json: `{"version": 1, "photoshoot": <id>, "destinations": {<destination id>:
/// {"path": <its Originals folder>, "files": {<path in the working copy>: {state, size, sha256, verified, reason}}}}}`.
enum BackupIndex {
    static let fileName = "backups.json"
    static let version = 1

    enum State: String { case verified, failed }

    struct Row: Equatable {
        var state: State
        var size: Int64
        var sha256: String
        var verified: Date?
        var reason: String?
    }

    struct Destination: Equatable {
        var path: String
        var rows: [String: Row] = [:]
        /// The Videos folder's backup on this destination, by path in Videos; nil
        /// when none is recorded. An originals-only write leaves what the file holds here as it is.
        var videos: Videos?
        /// Slice 3 (alpha 99): the destination id this one stood in for ("photography-vault"), when it is a folder chosen
        /// for one photoshoot while the Vault could not be used. Additive key `alternateFor`; once written it is kept.
        var alternateFor: String?
        var verified: Int { rows.values.filter { $0.state == .verified }.count }
    }

    struct Videos: Equatable {
        var path: String
        var rows: [String: Row] = [:]
    }

    struct File: Equatable {
        var photoshoot = ""
        var destinations: [String: Destination] = [:]
        /// From a newer LightTable (or of an unknown version): read only, never written.
        var newer = false
    }

    private static let stamps: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func url(in shootFolder: URL) -> URL { RecordStore.url(fileName, in: shootFolder) }

    static func read(in shootFolder: URL) -> File {
        var json: [String: Any]?
        var error: NSError?
        FileReads.note(url(in: shootFolder))
        if JSONFile.stillDownloading(url(in: shootFolder)) { return File(newer: true) }
        NSFileCoordinator().coordinate(readingItemAt: url(in: shootFolder), options: [], error: &error) { json = JSONFile.read($0) }
        guard let json else { return File(newer: !JSONFile.isBlank(url(in: shootFolder))) }
        var file = File(photoshoot: json["photoshoot"] as? String ?? "", newer: JSONFile.refusal(json, name: fileName, current: version) != nil)
        for (id, value) in json["destinations"] as? [String: Any] ?? [:] {
            guard let d = value as? [String: Any] else { continue }
            var destination = Destination(path: d["path"] as? String ?? "", rows: rows(d["files"]))
            if let v = d["videos"] as? [String: Any] { destination.videos = Videos(path: v["path"] as? String ?? "", rows: rows(v["files"])) }
            destination.alternateFor = d["alternateFor"] as? String
            file.destinations[id] = destination
        }
        return file
    }

    private static func rows(_ value: Any?) -> [String: Row] {
        var out: [String: Row] = [:]
        for (path, row) in value as? [String: Any] ?? [:] {
            guard let o = row as? [String: Any], let state = (o["state"] as? String).flatMap(State.init) else { continue }
            out[path] = Row(state: state, size: (o["size"] as? NSNumber)?.int64Value ?? -1, sha256: o["sha256"] as? String ?? "",
                            verified: (o["verified"] as? String).flatMap(stamps.date), reason: o["reason"] as? String)
        }
        return out
    }

    /// The rows merged into the file's own, keeping keys this version does not know in each.
    private static func merged(_ rows: [String: Row], into value: Any?) -> [String: Any] {
        var files = value as? [String: Any] ?? [:]
        for (path, row) in rows {
            var o = files[path] as? [String: Any] ?? [:]
            o["state"] = row.state.rawValue
            o["size"] = row.size
            o["sha256"] = row.sha256
            o["verified"] = row.verified.map(stamps.string) ?? NSNull()
            o["reason"] = row.reason ?? NSNull()
            files[path] = o
        }
        return files
    }

    /// One destination's rows, by coordinated replace (JSONFile.write): other destinations, rows this version can't
    /// read, and keys it does not know are kept. A newer file is refused (throws) and left as it is.
    static func write(_ destination: Destination, id: String, in shootFolder: URL, photoshoot: String, now: Date = .now) throws {
        try JSONFile.write(url(in: shootFolder), version: version) { old in
            var out = old
            var destinations = old["destinations"] as? [String: Any] ?? [:]
            var d = destinations[id] as? [String: Any] ?? [:]
            d["path"] = destination.path
            d["files"] = merged(destination.rows, into: d["files"])
            if let videos = destination.videos {
                var v = d["videos"] as? [String: Any] ?? [:]
                v["path"] = videos.path
                v["files"] = merged(videos.rows, into: v["files"])
                d["videos"] = v
            }
            if let alternateFor = destination.alternateFor { d["alternateFor"] = alternateFor }
            destinations[id] = d
            out["destinations"] = destinations
            out["photoshoot"] = photoshoot
            out["updated"] = stamps.string(from: now)
            return out
        }
    }
}

/// Where a photoshoot's originals go on a destination, and the folders the job may make there (only the photoshoot's
/// own folder and its Originals, inside a persona or client folder that is already there).
struct BackupTarget: Equatable {
    var originals: URL
    var makes: [URL] = []
    var problem: String?
}

struct BackupResult: Equatable {
    var copied = 0
    var alreadyThere = 0
    var failed: [IngestResult.Problem] = []
    var stopped = false
    var offline = false
    var noSpace: String?
    var problem: String?
    /// The one sentence said the first time the photoshoot's folder is made on the destination.
    var madeFolder: String?
    var indexProblem: String?
    var filesTotal = 0
    var bytesTotal: Int64 = 0
    var bytesDone: Int64 = 0
    var destination = ""
    var staleParts: [String] = []
    /// Why the Videos folder could not be looked at or recorded this run (the originals still went).
    var videosProblem: String?
    /// Videos iCloud has not downloaded yet: not read, so not backed up this run.
    var videosWaiting = 0
    /// Slice backup-all: the rest of the photoshoot (Back Up Now to the Photography Vault), when it ran.
    var folder: VaultMirror.Outcome?

    var lines: [String] {
        if let problem { return [problem] }
        var out = [madeFolder].compactMap { $0 }
        out.append("Backed up and verified: \(copied) \(copied == 1 ? "file" : "files").")
        if alreadyThere > 0 { out.append("\(alreadyThere) already backed up.") }
        if !failed.isEmpty {
            out.append("Not backed up: \(failed.count) (" + failed.prefix(5).map { "\($0.name): \($0.reason)" }.joined(separator: "; ")
                       + (failed.count > 5 ? "; and \(failed.count - 5) more" : "") + ").")
        }
        if offline { out.append(BackupWords.offline(destination)) } else if let noSpace { out.append(noSpace) } else if stopped {
            out.append("Stopped before the end. Back Up Now carries on from there.")
        }
        if !staleParts.isEmpty {
            out.append("Left as they are from an earlier run: \(staleParts.count) hidden partial \(staleParts.count == 1 ? "copy" : "copies") on \(destination) (\(staleParts.joined(separator: ", "))).")
        }
        if let indexProblem { out.append("backups.json couldn't be written (\(indexProblem)); the copies are in place and the next backup records them.") }
        if let videosProblem { out.append(videosProblem) }
        if videosWaiting > 0 {
            out.append("\(videosWaiting) \(videosWaiting == 1 ? "video is" : "videos are") still downloading from iCloud, so not backed up yet; Back Up Now takes \(videosWaiting == 1 ? "it" : "them") once downloaded.")
        }
        if let folder { out += folder.lines }
        return out
    }
}

enum Backup {
    /// The destination's folder for this photoshoot: `<root>/<persona>/<photoshoot>/Originals`, or
    /// `<root>/<persona>/<client>/<photoshoot>/Originals` for a client's. Refused when the drive, the persona or client
    /// folder is not there, or a same-named folder there is not this photoshoot's backup; nothing is made here.
    static func target(for shoot: Photoshoot, destination d: BackupDestination, personaFolder: String, clientFolder: String?,
                       seams: BackupSeams = BackupSeams()) -> BackupTarget {
        let name = d.name.isEmpty ? "The backup destination" : d.name
        let none = URL(fileURLWithPath: "/")
        // Review fix 10 (his layout): always <root>/<persona>/<client>/<photoshoot>/Originals; `clientsFolder` unused.
        guard let rootRef = d.root else { return BackupTarget(originals: none, problem: BackupWords.notSet(name)) }
        let root = rootRef.url
        guard seams.destinationPresent(root) else { return BackupTarget(originals: none, problem: BackupWords.offline(name)) }
        let persona = root.appending(path: personaFolder, directoryHint: .isDirectory)
        let parent = clientFolder.map { persona.appending(path: $0, directoryHint: .isDirectory) } ?? persona
        let title = parent.appending(path: shoot.folder.lastPathComponent, directoryHint: .isDirectory)
        let originals = title.appending(path: "Originals", directoryHint: .isDirectory)
        for folder in [persona, parent] where !PhotoshootPlan.isFolder(folder) {
            return BackupTarget(originals: originals, problem: BackupWords.missingParent(name, folder))
        }
        guard PhotoshootPlan.isFolder(title) else { return BackupTarget(originals: originals, makes: [title, originals]) }
        // Review fix 2: a folder of that name is used only when it is this photoshoot's own backup, or empty.
        // An empty path is never compared (URL(fileURLWithPath: "") is the current folder).
        func same(_ path: String) -> Bool { !path.isEmpty && URL(fileURLWithPath: path).standardizedFileURL.path == originals.standardizedFileURL.path }
        let started = BackupIndex.read(in: shoot.folder).destinations[d.id].map { same($0.path) } ?? false
        // MULTI-a review 2: a no-originals row records no path; that it made the photoshoot's folder here is the proof.
        let recorded = shoot.record.backups.contains { $0.destination == d.id && $0.folderCreated && ($0.path.isEmpty || same($0.path)) }
        guard started || recorded || isEmpty(title) else { return BackupTarget(originals: originals, problem: BackupWords.notOurs(title, name)) }
        return BackupTarget(originals: originals, makes: PhotoshootPlan.isFolder(originals) ? [] : [originals])
    }

    /// Nothing in it but Finder's own `.DS_Store`. Review fix F3 (alpha 52): a tree of empty folders someone made is
    /// not empty (it is adopted only when backups.json or the record says it is ours), nor is a folder that can't be read.
    private static func isEmpty(_ folder: URL) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return false }
        return names.allSatisfy { $0 == ".DS_Store" }
    }

    /// Copies every original originals.json lists (and Batch delete has not removed) from the working copy to the
    /// destination. Runs on the caller's thread: call it off the main one. Resumable: a file already verified at its
    /// place (backups.json's row with the recorded SHA-256, and a regular file of that size there) is never read again.
    static func run(_ shoot: Photoshoot, to d: BackupDestination, personaFolder: String, clientFolder: String?,
                    cancel: IngestCancel = IngestCancel(), seams: BackupSeams = BackupSeams(), now: @escaping () -> Date = { .now }, whole: Bool = false,
                    progress: (IngestProgress) -> Void = { _ in }) -> BackupResult {
        let name = d.name.isEmpty ? "The backup destination" : d.name
        var result = BackupResult(destination: name)
        if shoot.record.originalsRelinked { result.problem = BackupWords.relinked; return result }
        let dump = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        // MULTI-a2: a photoshoot that never had a RAW Workbench folder or an original (a finals-only one) is backed up
        // with Back Up Now to the Vault only: its own folder, Finals, collages and records, no Originals copy.
        let bare = noOriginals(shoot)
        if bare, !whole { result.problem = BackupWords.noOriginalsHere; return result }
        guard bare || (!shoot.record.photoDumpPath.isEmpty && seams.copy.sourcePresent(dump) && PhotoshootPlan.isFolder(dump)) else {
            result.problem = BackupWords.workingCopyGone
            return result
        }
        let file = BackupIndex.read(in: shoot.folder)
        if file.newer { result.problem = BackupWords.newerIndex; return result }
        var target = target(for: shoot, destination: d, personaFolder: personaFolder, clientFolder: clientFolder, seams: seams)
        if let problem = target.problem {
            result.problem = problem
            result.offline = problem == BackupWords.offline(name)
            return result
        }
        let madeTitle = target.makes.count == 2
        // No originals: no empty Originals folder is made on the destination; the photoshoot's folder still is.
        let originalsFolder = target.originals
        if bare { target.makes.removeAll { $0 == originalsFolder } }
        // MULTI-a review: a no-originals row records no Originals folder (none is made), so it is never offered for
        // relinking, and it counts as backed up only while the photoshoot still has no RAW Workbench folder.
        let recordPath = bare ? "" : target.originals.path
        let root = d.root?.url ?? target.originals
        guard let index = OriginalsIndex.readChecked(in: shoot.folder, workingCopy: OriginalsIndex.workingCopy(of: shoot)) else {
            result.problem = OriginalsIndex.notReady("nothing was backed up")
            return result
        }
        // The Videos folder: files he added by hand are registered first, then every video in videos.json is copied
        // beside Originals as an original is, checked against its recorded checksum.
        let videosFolder = VideosFolder.folder(in: shoot.folder)
        let registration = VideosIndex.register(in: shoot.folder, photoshoot: shoot.record.id, cancel: cancel)
        result.videosProblem = registration.problem
        result.videosWaiting = registration.waiting.count
        let videoRead = VideosIndex.readChecked(in: shoot.folder)
        if videoRead == nil, result.videosProblem == nil { result.videosProblem = VideosIndex.notReady }
        let videoIndex = videoRead ?? [:]
        // REEL-1: reels made since the last backup have no row yet; each gets one just before its own copy, after the rest.
        let reels = VideosIndex.unlistedReels(in: shoot.folder)
        func sorted(_ entries: [OriginalEntry]) -> [OriginalEntry] {
            entries.filter { $0.removed == nil }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        }
        var work: [(e: OriginalEntry, video: Bool)] = sorted(Array(index.values)).map { ($0, false) } + sorted(Array(videoIndex.values)).map { ($0, true) } + reels.map { ($0, true) }
        var dest = file.destinations[d.id] ?? BackupIndex.Destination(path: target.originals.path)
        dest.path = target.originals.path
        let videosTarget = target.originals.deletingLastPathComponent().appending(path: VideosFolder.folderName, directoryHint: .isDirectory)
        if !videoIndex.isEmpty || !reels.isEmpty { dest.videos = BackupIndex.Videos(path: videosTarget.path, rows: dest.videos?.rows ?? [:]) }
        result.filesTotal = work.count
        result.bytesTotal = work.reduce(0) { $0 + $1.e.size }

        func row(_ e: OriginalEntry, _ video: Bool) -> BackupIndex.Row? { video ? dest.videos?.rows[e.path] : dest.rows[e.path] }
        func base(_ video: Bool) -> (from: URL, to: URL) { video ? (videosFolder, videosTarget) : (dump, target.originals) }
        func regular(_ url: URL, size: Int64) -> Bool? {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { return nil }
            return (info.st_mode & S_IFMT) == S_IFREG && Int64(info.st_size) == size
        }
        func there(_ e: OriginalEntry, _ video: Bool) -> Bool {
            guard let row = row(e, video), row.state == .verified, row.sha256 == e.sha256 else { return false }
            return regular(base(video).to.appending(path: e.path), size: e.size) == true
        }
        // Free space first, as ingest does: every file not yet verified there, in full, and a gigabyte kept free.
        let needed = work.filter { !there($0.e, $0.video) }.reduce(0) { $0 + $1.e.size }
        let measured = target.makes.first?.deletingLastPathComponent() ?? target.originals
        if let free = seams.copy.freeSpace(measured), needed > 0, needed > free - Ingest.reserve {
            result.noSpace = "Not enough free space on \(name): it needs \(IngestJob.bytes(needed)) plus 1 GB kept free, and \(IngestJob.bytes(free)) is free. Nothing was copied."
            return result
        }
        for folder in target.makes {
            do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) } catch {
                result.problem = "Couldn't make \(PhotoshootPlan.shown(folder)) on \(name): \(error.localizedDescription)"
                return result
            }
        }
        if let first = target.makes.first { result.madeFolder = BackupWords.madeFolder(first, name) }
        // Review fix 9: hidden partial copies an earlier run left there are listed, never touched.
        result.staleParts = Ingest.staleParts(in: target.originals)
        // A chosen folder is kept in backups.json only: in photoshoot.json it would read as backed up and as a relink target.
        let recordsInPhotoshoot = !AlternateBackup.isAlternate(d.id)
        if recordsInPhotoshoot {
            try? PhotoshootRecord.setBackup(.init(destination: d.id, name: d.name, path: recordPath, state: .copying, folderCreated: madeTitle),
                                            in: shoot.folder)
        }

        var lastFlush = Date()
        var dirty = 0
        func flush() {
            do { try BackupIndex.write(dest, id: d.id, in: shoot.folder, photoshoot: shoot.record.id, now: now()) } catch {
                result.indexProblem = error.localizedDescription
            }
            seams.copy.indexWritten?()
            dirty = 0
            lastFlush = Date()
        }
        func mark(_ e: OriginalEntry, _ video: Bool, _ state: BackupIndex.State, _ reason: String? = nil) {
            let row = BackupIndex.Row(state: state, size: e.size, sha256: e.sha256, verified: state == .verified ? now() : nil, reason: reason)
            if video { dest.videos?.rows[e.path] = row } else { dest.rows[e.path] = row }
            dirty += 1
            if dirty >= Ingest.batchFiles || Date().timeIntervalSince(lastFlush) >= Ingest.batchSeconds { flush() }
        }
        func fail(_ e: OriginalEntry, _ video: Bool, _ reason: String) {
            mark(e, video, .failed, reason)
            result.failed.append(.init(name: e.name, reason: reason))
        }

        let tag = seams.copy.partialTag ?? UUID().uuidString
        var bytesDone: Int64 = 0, skipped: Int64 = 0
        func report(_ at: Int, _ fileName: String, _ extra: Int64 = 0) {
            progress(IngestProgress(done: at, total: work.count, name: fileName, bytesDone: bytesDone + extra, bytesTotal: result.bytesTotal,
                                    skippedBytes: skipped))
        }
        for (at, (e, video)) in work.enumerated() {
            var e = e
            if cancel.isCancelled { result.stopped = true; break }
            if there(e, video) {
                result.alreadyThere += 1
                bytesDone += e.size
                skipped += e.size
                report(at + 1, e.name)
                continue
            }
            guard seams.destinationPresent(root) else { result.offline = true; result.stopped = true; break }
            report(at, e.name)
            defer { bytesDone += e.size }
            if video, reels.contains(e) {
                do {
                    let row = try VideosIndex.list(e, in: shoot.folder, photoshoot: shoot.record.id, cancel: cancel, now: now())
                    work.removeAll { $0.video && $0.e.path == e.path }
                    // Deleted since this run began: it was never copied, so it is not expected.
                    guard let row else { continue }
                    work.append((row, true))
                    e = row
                } catch is CancellationError {
                    result.stopped = true
                    break
                } catch {
                    result.failed.append(.init(name: e.name, reason: "\(BackupWords.reelNotListed) (\(error.localizedDescription))"))
                    continue
                }
            }
            let (from, to) = base(video)
            // Review fix 8: a recorded path that is absolute, holds `..` or passes through a link is never followed.
            guard let source = OriginalPath.safe(e.path, in: from), let out = OriginalPath.safe(e.path, in: to) else {
                result.failed.append(.init(name: e.path, reason: BackupWords.unsafePath))
                continue
            }
            var info = stat()
            guard stat(source.path, &info) == 0 else { fail(e, video, video ? BackupWords.videoGone : "it is not in the RAW Workbench"); continue }
            guard Int64(info.st_size) == e.size else {
                fail(e, video, video ? BackupWords.videoChanged : "it is not the size recorded when it was imported")
                continue
            }
            if let same = regular(out, size: e.size) {
                // Something is already at its place: counted only when it is the recorded bytes, never written over.
                if same, (try? Ingest.hash(out, cancel: cancel)) == e.sha256 {
                    mark(e, video, .verified)
                    result.alreadyThere += 1
                } else {
                    fail(e, video, "a different file named \(e.name) is already there; nothing was overwritten")
                }
                continue
            }
            do {
                // The folders inside Originals (or Videos), one level at a time (never above the photoshoot's folder).
                var folder = to
                if video, !PhotoshootPlan.isFolder(folder) { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) }
                for part in (e.path as NSString).pathComponents.dropLast() {
                    folder = folder.appending(path: part, directoryHint: .isDirectory)
                    if !PhotoshootPlan.isFolder(folder) { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) }
                }
                let mtime = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
                var written: Int64 = 0
                _ = try Ingest.copy(source, into: out, expected: (e.size, mtime), tag: tag, source: from, cancel: cancel, seams: seams.copy,
                                    afterWrite: nil, chunkRead: {}, recorded: e.sha256, wrote: { written += $0; report(at, e.name, written) })
                mark(e, video, .verified)
                result.copied += 1
            } catch Ingest.Halt.cardRemoved {
                result.problem = video ? BackupWords.videosGone : BackupWords.workingCopyGone
                result.stopped = true
                break
            } catch Ingest.Halt.noSpace {
                result.noSpace = BackupWords.full(name)
                result.stopped = true
                break
            } catch is CancellationError {
                result.stopped = true
                break
            } catch {
                if !seams.destinationPresent(root) { result.offline = true; result.stopped = true; break }
                fail(e, video, error.localizedDescription)
            }
        }
        flush()
        result.bytesDone = bytesDone
        let verified = work.filter { row($0.e, $0.video)?.state == .verified && row($0.e, $0.video)?.sha256 == $0.e.sha256 }.count
        let state: PhotoshootRecord.BackupState = verified == work.count && !work.isEmpty ? .verified
            : result.failed.isEmpty || result.stopped ? .pending : .failed
        if recordsInPhotoshoot {
            try? PhotoshootRecord.setBackup(.init(destination: d.id, name: d.name, path: recordPath, state: state, folderCreated: madeTitle),
                                            in: shoot.folder)
        }
        // Slice backup-all: Back Up Now then brings the rest of the photoshoot beside its originals, after the record
        // above, so the copy of photoshoot.json there says what this run did.
        if whole, result.problem == nil, !result.offline, result.noSpace == nil, !result.stopped {
            let vaultShoot = target.originals.deletingLastPathComponent(), bytesAll = result.bytesTotal, (done, skippedSoFar) = (bytesDone, skipped)
            result.folder = VaultMirror.run(shoot.record, shootFolder: shoot.folder, vaultShoot: vaultShoot, root: root, cancel: cancel, seams: seams) { at, total, label in
                progress(IngestProgress(done: at, total: total, name: label, bytesDone: done, bytesTotal: bytesAll, skippedBytes: skippedSoFar))
            }
        }
        // MULTI-a2: with no originals, the photoshoot's folder is what is backed up, so it is verified once that copy
        // ended clean (and any videos with it).
        if bare, recordsInPhotoshoot, verified == work.count, let folder = result.folder,
           folder.failed.isEmpty, folder.waiting.isEmpty, folder.stopped == nil, !folder.offline {
            try? PhotoshootRecord.setBackup(.init(destination: d.id, name: d.name, path: recordPath, state: .verified, folderCreated: madeTitle),
                                            in: shoot.folder)
        }
        return result
    }

    /// MULTI-a2: no RAW Workbench folder ever recorded and no original in originals.json (missing or empty): a
    /// finals-only photoshoot. originals.json that can't be read yet is not this.
    static func noOriginals(_ shoot: Photoshoot) -> Bool {
        shoot.record.photoDumpPath.isEmpty && !shoot.record.originalsRelinked && OriginalsIndex.readChecked(in: shoot.folder)?.isEmpty == true
    }

    /// The photoshoot's backup state as one short line.
    static func status(destination: String, total: Int, verified: Int, offline: Bool) -> String {
        if offline { return "\(destination) is offline" }
        if verified == 0 || total == 0 { return "Not backed up" }
        // Combined pass C: files, as the index counts video clips too and the grid shows photos only.
        if verified < total { return "\(verified) of \(total) files backed up to \(destination)" }
        return "Backed up to \(destination)"
    }

    /// The state line for a photoshoot and one destination, read from its files (off the main thread).
    static func status(of shoot: Photoshoot, destination d: BackupDestination, seams: BackupSeams = BackupSeams()) -> String {
        guard let counts = counts(of: shoot, destination: d) else { return BackupWords.indexNotReady }
        let offline = d.root.map { !seams.destinationPresent($0.url) } ?? true
        if counts.total == 0, noOriginals(shoot), !offline {
            let done = shoot.record.backups.contains { $0.destination == d.id && shoot.record.counts($0) }
            return done ? "No originals; its folder was last backed up to \(d.name)" : "No originals; its folder is not backed up yet"
        }
        return status(destination: d.name, total: counts.total, verified: counts.verified, offline: offline)
    }

    /// The originals in the index and how many are verified on the destination with the same checksum; nil while
    /// originals.json can't be read (off the main thread). Combined pass G: Back up now's "nothing left".
    static func counts(of shoot: Photoshoot, destination d: BackupDestination) -> (total: Int, verified: Int)? {
        guard let index = OriginalsIndex.readChecked(in: shoot.folder, workingCopy: OriginalsIndex.workingCopy(of: shoot)) else { return nil }
        let originals = index.values.filter { $0.removed == nil }
        let recorded = BackupIndex.read(in: shoot.folder).destinations[d.id]
        let rows = recorded?.rows ?? [:]
        let verified = originals.filter { rows[$0.path]?.state == .verified && rows[$0.path]?.sha256 == $0.sha256 }.count
        // The Videos folder: what videos.json records, and any file there not recorded yet (it is backed up next time).
        let videos = VideosIndex.read(in: shoot.folder).filter { $0.value.removed == nil }
        let unrecorded = (VideosFolder.files(in: shoot.folder) ?? []).filter { videos[$0.path] == nil }.count
        let videoRows = recorded?.videos?.rows ?? [:]
        let videosVerified = videos.values.filter { videoRows[$0.path]?.state == .verified && videoRows[$0.path]?.sha256 == $0.sha256 }.count
        return (originals.count + videos.count + unrecorded, verified + videosVerified)
    }
}

/// One backup, for one photoshoot to one destination (IngestJob's shape): the copy runs off the main actor, its
/// progress comes back at most every 0.2 s, and Stop is seen between two pieces of a file.
@MainActor
@Observable
final class BackupJob {
    /// MCP slice 2: tells this run from a later one of the same photoshoot (Artemis's Stop question names it).
    let id = UUID()
    let shoot: Photoshoot
    let destination: BackupDestination
    private(set) var running = false
    private(set) var stopping = false
    private(set) var bytesDone: Int64 = 0
    private(set) var bytesTotal: Int64 = 0
    private(set) var filesDone = 0
    private(set) var filesTotal = 0
    private(set) var result: BackupResult?
    @ObservationIgnored var seams = BackupSeams()
    /// Slice backup-all: Back Up Now to the Photography Vault, which also brings the rest of the photoshoot.
    @ObservationIgnored var whole = false
    @ObservationIgnored var onEnd: ((BackupJob) -> Void)?
    @ObservationIgnored private var token = IngestCancel()
    @ObservationIgnored private var task: Task<Void, Never>?

    init(shoot: Photoshoot, destination: BackupDestination) {
        self.shoot = shoot
        self.destination = destination
    }

    var line: String { "Backing up \(IngestJob.bytes(bytesDone)) of \(IngestJob.bytes(bytesTotal))" }
    var slotText: String { IngestJob.slotFiles(done: filesDone, total: filesTotal) }

    func start(personaFolder: String, clientFolder: String?) {
        guard !running else { return }
        token = IngestCancel()
        running = true
        stopping = false
        result = nil
        let (shoot, destination, token, seams, whole) = (shoot, destination, token, seams, whole)
        let relay = ProgressRelay(deliver: { [weak self] p in Task { @MainActor in self?.apply(p) } })
        task = Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                Backup.run(shoot, to: destination, personaFolder: personaFolder, clientFolder: clientFolder, cancel: token, seams: seams,
                           whole: whole, progress: relay.send)
            }.value
            self?.end(result)
        }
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

    private func end(_ result: BackupResult) {
        bytesTotal = result.bytesTotal
        bytesDone = result.bytesDone
        filesTotal = result.filesTotal
        filesDone = result.copied + result.alreadyThere
        self.result = result
        running = false
        stopping = false
        onEnd?(self)
    }
}

/// Review fix 8: a path from originals.json made safe to use under a folder.
enum OriginalPath {
    /// `base` joined with `relative`, or nil when it is empty, absolute, holds an empty, `.` or `..` part, or any part
    /// of it that exists under `base` is a symbolic link (so it can never lead outside `base`).
    static func safe(_ relative: String, in base: URL) -> URL? {
        guard !relative.isEmpty, !relative.hasPrefix("/"), !relative.hasPrefix("~") else { return nil }
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        var url = base
        for part in parts {
            url = url.appending(path: part)
            var info = stat()
            if lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFLNK { return nil }
        }
        return url
    }

    /// The path with every link resolved, or nil when it can't be.
    static func real(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
