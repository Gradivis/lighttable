//
//  VaultMirror.swift
//  LightTable
//
//  Slice backup-all: Back Up Now to the Photography Vault also brings the rest of the photoshoot across, beside the
//  originals backup in the same Vault folder: everything in the photoshoot's own folder at its own path (Finals, V1
//  Finals, Collages, any other folder, photoshoot.json), a Finals folder kept elsewhere as `Finals`, and the XMP and
//  Super Denoise sidecars from the RAW Workbench into `Originals`. The originals and the recorded videos stay with
//  Backup.run (checked against their recorded checksums); this pass never touches them.
//
//  the decision (2026-12-08): the newest file by modification time is the one kept. A newer source with different
//  contents takes the Vault's place and the copy it replaces is moved to `Previous Edits/<same path>`, where at most one
//  earlier edit per file is kept (an older one there is the only thing ever removed). An older source never displaces
//  the Vault's copy; the same contents are left as they are whatever the dates. An empty source never displaces a copy
//  with something in it, a file iCloud has not downloaded is never read, and the new copy is verified (read back and
//  hashed) and put in place by an atomic swap before anything is moved aside. Nothing in the photoshoot is ever changed.
//

import Darwin
import Foundation

enum VaultMirror {
    static let previousFolderName = "Previous Edits"

    struct Item: Equatable {
        var source: URL
        /// Its path in the Vault's photoshoot folder.
        var label: String
        /// The folder it was found under (checked to be still there when a read fails).
        var root: URL
    }

    struct Outcome: Equatable {
        var copied: [String] = []
        var replaced: [String] = []
        var unchanged = 0
        /// The Vault's copy is newer than the one here, so it was kept.
        var vaultNewer: [String] = []
        /// Empty here while the Vault's copy is not: kept.
        var held: [String] = []
        /// Still in iCloud only, so not read.
        var waiting: [String] = []
        var failed: [String] = []
        var stopped: String?
        var offline = false

        var lines: [String] {
            var parts = ["Photoshoot folder: \(copied.count) copied"]
            if !replaced.isEmpty { parts.append("\(replaced.count) replaced by a newer edit, the earlier one kept in \(VaultMirror.previousFolderName)") }
            parts.append("\(unchanged) unchanged")
            var out = [parts.joined(separator: ", ") + "."]
            out += notes
            return out
        }

        /// What the photoshoot's screen should say after the run, or nil when there is nothing he needs to see.
        var notes: [String] {
            func list(_ items: [String]) -> String { items.prefix(3).joined(separator: ", ") + (items.count > 3 ? ", and \(items.count - 3) more" : "") }
            var out: [String] = []
            if !vaultNewer.isEmpty { out.append("Kept on the \(PhotographyVault.name) because its copy is newer: \(list(vaultNewer)).") }
            if !held.isEmpty { out.append("Not replaced, since the file here is empty and the \(PhotographyVault.name)'s copy is not: \(list(held)).") }
            if !waiting.isEmpty { out.append("Still downloading from iCloud, so not backed up yet: \(list(waiting)).") }
            if !failed.isEmpty { out.append("Not backed up: \(list(failed)).") }
            if offline { out.append("The \(PhotographyVault.name) went offline, so the photoshoot folder was not finished.") }
            if let stopped { out.append(stopped) }
            return out
        }
    }

    // MARK: What goes

    /// Every file to bring across, by its path in the Vault's photoshoot folder; the same path found in two places
    /// resolves to the newer. `waiting` and `failed` are found while listing.
    static func items(_ record: PhotoshootRecord, shootFolder: URL, vaultShoot: URL, lightroomRunning: Bool = false)
        -> (items: [Item], waiting: [String], failed: [String]) {
        var chosen: [String: (item: Item, mtime: Double)] = [:]
        var waiting: [String] = [], failed: [String] = [], refused: [String] = []
        var catalogueSkipped = false
        func add(_ item: Item) {
            guard let s = Cleanup.stamp(item.source) else { return }
            if let had = chosen[item.label], had.mtime >= s.mtime { return }
            chosen[item.label] = (item, s.mtime)
        }

        let shoot = shootFolder.standardizedFileURL
        let workbench = record.photoDumpPath.isEmpty ? nil : URL(fileURLWithPath: record.photoDumpPath, isDirectory: true).standardizedFileURL
        let finals = record.finalsPath.isEmpty ? nil : URL(fileURLWithPath: record.finalsPath, isDirectory: true).standardizedFileURL
        // The recorded videos are Backup.run's (checked against videos.json); anything else in Videos comes here.
        let videos = Set(VideosIndex.read(in: shootFolder).keys.map { VideosFolder.folderName + "/" + $0 })
        var skip: [URL] = []
        // A RAW Workbench inside the photoshoot's folder: its originals go to Originals and its sidecars below; its
        // Lightroom catalog stays with Send Finals (that copies the Workbench's catalog only while Lightroom is closed).
        if let workbench, inside(workbench, shoot) { skip.append(workbench) }
        let sameFolder = workbench?.path == shoot.path
        let originals = sameFolder ? Set(OriginalsIndex.read(in: shootFolder).values.map(\.path)) : []
        let catalogue = LightroomCatalogue.folderName + "/"

        walk(shoot, prefix: "", skipping: skip, waiting: &waiting, failed: &failed) { url, relative in
            if relative == BackupIndex.fileName || videos.contains(relative) { return }
            // REEL-1: a reel with no row yet is Backup.run's too, which gives it one before its copy.
            if relative.hasPrefix(VideosFolder.folderName + "/"), VideosIndex.isUnlistedReel(url, in: shootFolder) { return }
            if sameFolder, originals.contains(relative) { return }
            // A catalog in the photoshoot's own Catalogue folder: never while Lightroom is open (the copy could be torn),
            // and never its lock and journal files.
            if relative.hasPrefix(catalogue) {
                if Cleanup.isTransient(url.lastPathComponent) { return }
                if lightroomRunning { catalogueSkipped = true; return }
            }
            if relative == previousFolderName || relative.hasPrefix(previousFolderName + "/") {
                refused.append("\(relative) (its name is the \(PhotographyVault.name)'s own folder for earlier edits)")
                return
            }
            add(Item(source: url, label: relative, root: shoot))
        }
        if catalogueSkipped { refused.append("\(LightroomCatalogue.folderName) (Lightroom is open; close it and Back Up Now again)") }
        failed += refused
        if let finals, !inside(finals, shoot) {
            walk(finals, prefix: "Finals/", skipping: [], waiting: &waiting, failed: &failed) { url, relative in
                add(Item(source: url, label: relative, root: finals))
            }
        }
        if let workbench {
            for item in VaultCopy.items(record, vaultShoot: vaultShoot, catalog: false).items where item.label.hasPrefix("Originals/") {
                add(Item(source: item.source, label: item.label, root: workbench))
            }
        }
        let items = chosen.values.map(\.item).sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        return (items, waiting.sorted(), failed.sorted())
    }

    private static func inside(_ url: URL, _ folder: URL) -> Bool { url.path.hasPrefix(folder.path + "/") }

    /// OS junk and LightTable's own temporary files (all hidden: partial copies, writes in progress).
    static func isJunk(_ name: String) -> Bool { name.hasPrefix(".") || name == "Icon\r" }

    /// Each regular file under `folder`; links are never followed (each is listed as failed), hidden files are
    /// skipped, and an old-style iCloud placeholder `.<name>.icloud` is listed as waiting.
    static func walk(_ folder: URL, prefix: String, skipping: [URL], waiting: inout [String], failed: inout [String],
                             _ found: (URL, String) -> Void) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
            if PhotoshootPlan.isFolder(folder) { failed.append("\(prefix.isEmpty ? folder.lastPathComponent : prefix) (the folder can't be read)") }
            return
        }
        for name in names.sorted() {
            let url = folder.appending(path: name)
            if name.hasPrefix("."), name.hasSuffix(".icloud"), name.count > 8 {
                waiting.append(prefix + String(name.dropFirst().dropLast(7)))
                continue
            }
            if isJunk(name) || skipping.contains(where: { $0.path == url.standardizedFileURL.path }) { continue }
            var info = stat()
            guard lstat(url.path, &info) == 0 else { continue }
            switch info.st_mode & S_IFMT {
            case S_IFDIR: walk(url, prefix: prefix + name + "/", skipping: skipping, waiting: &waiting, failed: &failed, found)
            case S_IFREG:
                if JSONFile.isDataless(url) {
                    try? FileManager.default.startDownloadingUbiquitousItem(at: url)
                    waiting.append(prefix + name)
                } else {
                    found(url, prefix + name)
                }
            case S_IFLNK: failed.append("\(prefix + name) (a link, not followed)")
            default: continue
            }
        }
    }

    // MARK: Putting it there

    /// Off the main thread. The Vault's photoshoot folder must already be there (Backup.run made it).
    static func run(_ record: PhotoshootRecord, shootFolder: URL, vaultShoot: URL, root: URL, cancel: IngestCancel = IngestCancel(),
                    seams: BackupSeams = BackupSeams(), progress: (Int, Int, String) -> Void = { _, _, _ in }) -> Outcome {
        var out = Outcome()
        let listed = items(record, shootFolder: shootFolder, vaultShoot: vaultShoot, lightroomRunning: seams.lightroomRunning())
        out.waiting = listed.waiting
        out.failed = listed.failed
        let tag = seams.copy.partialTag ?? UUID().uuidString
        files: for (i, item) in listed.items.enumerated() {
            if cancel.isCancelled { out.stopped = "Stopped before the end of the photoshoot folder; Back Up Now carries on from there."; break }
            guard seams.destinationPresent(root) else { out.offline = true; break }
            progress(i, listed.items.count, item.label)
            do {
                switch try place(item, vaultShoot: vaultShoot, tag: tag, cancel: cancel, seams: seams) {
                case .copied: out.copied.append(item.label)
                case .replaced: out.replaced.append(item.label)
                case .unchanged: out.unchanged += 1
                case .vaultNewer: out.vaultNewer.append(item.label)
                case .held: out.held.append(item.label)
                }
            } catch Ingest.Halt.noSpace {
                out.stopped = BackupWords.full(PhotographyVault.name)
                break files
            } catch is CancellationError {
                out.stopped = "Stopped before the end of the photoshoot folder; Back Up Now carries on from there."
                break files
            } catch let failure as Ingest.Failure where failure.message == noRoomMarker {
                out.stopped = BackupWords.full(PhotographyVault.name)
                break files
            } catch {
                if !seams.destinationPresent(root) { out.offline = true; break files }
                out.failed.append("\(item.label) (\(error.localizedDescription))")
            }
        }
        return out
    }

    enum Placed { case copied, replaced, unchanged, vaultNewer, held }

    private static let noRoomMarker = "no room on the Photography Vault"

    /// LOCAL-WB: `previous` is the folder (inside `vaultShoot`) the replaced copy goes to, and `keepEvery` never lets it
    /// replace an earlier one there (a checkout's sync back keeps every replaced file; nothing on the master is removed).
    static func place(_ item: Item, vaultShoot: URL, tag: String, cancel: IngestCancel, seams: BackupSeams,
                      previous previousFolder: String = previousFolderName, keepEvery: Bool = false) throws -> Placed {
        guard let target = OriginalPath.safe(item.label, in: vaultShoot) else { throw Ingest.Failure(message: BackupWords.unsafePath) }
        guard let s = Cleanup.stamp(item.source), s.regular else { throw Ingest.Failure(message: "it can't be read here") }
        let there = Cleanup.stamp(target)
        if let there {
            guard there.regular else { throw Ingest.Failure(message: "something other than a file is at its place on the Vault") }
            if VaultCopy.same(s, there) { return .unchanged }
            if s.size == 0, there.size > 0 { return .held }
            if s.size == there.size, try Ingest.hash(item.source, cancel: cancel) == Ingest.hash(target, cancel: cancel) { return .unchanged }
            if s.mtime <= there.mtime { return .vaultNewer }
        }
        // Room for the new copy first, so nothing is moved aside when the new one can't be placed.
        if let free = seams.copy.freeSpace(vaultShoot), s.size > free - Ingest.reserve { throw Ingest.Failure(message: noRoomMarker) }
        try makeFolders(above: target, under: vaultShoot)
        guard let there else {
            _ = try Ingest.copy(item.source, into: target, expected: (s.size, s.mtime), tag: tag, source: item.root, cancel: cancel,
                                seams: seams.copy, afterWrite: nil, chunkRead: {}, keepMode: true, wrote: { _ in })
            return .copied
        }
        // The new copy is verified under a hidden name beside the old, then the two are swapped in one step, so the
        // name never holds a partial file and is never empty; only then is the old one moved to Previous Edits.
        let staged = target.deletingLastPathComponent().appending(path: ".\(target.lastPathComponent).\(tag).lighttable-new")
        _ = try Ingest.copy(item.source, into: staged, expected: (s.size, s.mtime), tag: tag, source: item.root, cancel: cancel,
                            seams: seams.copy, afterWrite: nil, chunkRead: {}, keepMode: true, wrote: { _ in })
        guard let now = Cleanup.stamp(target), VaultCopy.same(now, there) else {
            seams.copy.discard(staged)
            throw Ingest.Failure(message: "the Vault's copy changed while the new one was made; nothing was replaced")
        }
        guard renamex_np(staged.path, target.path, UInt32(RENAME_SWAP)) == 0 else {
            let why = String(cString: strerror(errno))
            seams.copy.discard(staged)
            throw Ingest.Failure(message: "the new copy couldn't be put in place (\(why)); the Vault's copy is as it was")
        }
        // `staged` now holds the replaced copy.
        guard let previous = OriginalPath.safe(previousFolder + "/" + item.label, in: vaultShoot) else {
            throw Ingest.Failure(message: "replaced, but the earlier copy was left at \(staged.lastPathComponent) (no safe place in \(previousFolder))")
        }
        do {
            try makeFolders(above: previous, under: vaultShoot)
            if let kept = Cleanup.stamp(previous), !kept.regular { throw Ingest.Failure(message: "something other than a file is there") }
            // A plain rename: the one earlier edit kept there before this one is replaced (the decision: one per file).
            let moved = keepEvery ? renamex_np(staged.path, previous.path, UInt32(RENAME_EXCL)) : rename(staged.path, previous.path)
            guard moved == 0 else { throw Ingest.Failure(message: String(cString: strerror(errno))) }
        } catch {
            throw Ingest.Failure(message: "replaced, but the earlier copy was left at \(staged.lastPathComponent) beside it (\(error.localizedDescription))")
        }
        return .replaced
    }

    /// Each missing folder between `base` (already there) and the target's own, one level at a time, never through a link.
    private static func makeFolders(above target: URL, under base: URL) throws {
        let root = VolumeGuard.clean(base.path), parent = VolumeGuard.clean(target.deletingLastPathComponent().path)
        guard parent.hasPrefix(root + "/") else { return }
        var folder = base
        for part in parent.dropFirst(root.count + 1).split(separator: "/") {
            folder = folder.appending(path: String(part), directoryHint: .isDirectory)
            var info = stat()
            if lstat(folder.path, &info) == 0 {
                guard (info.st_mode & S_IFMT) == S_IFDIR else { throw Ingest.Failure(message: "\(part) on the Vault is not a folder") }
            } else {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            }
        }
    }
}
