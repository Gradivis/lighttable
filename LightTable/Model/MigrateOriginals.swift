//
//  MigrateOriginals.swift
//  LightTable
//
//  MIGRATE-WB (IMPORT-WB's plan, 2026-12-10): Copy Originals to RAW Workbench, for a photoshoot that already reads its
//  originals in place off the Workbench (as Add an Existing Photoshoot made them before IMPORT-WB). A dry run first,
//  writing nothing; then each original and its sidecars copied into the folder AUTO-RAWWB would make, keeping their
//  paths inside the folder (so picks.json and originals.json keep their keys), each checked by Ingest's own copy
//  (SHA-256 while reading, and of the copy read back with the page cache off). Only once every file checks out are
//  originals.json and then photoshoot.json written, each after a copy beside it. The source is only read; the copy is
//  never removed again. Undo points the photoshoot back at the old folder.
//

import Foundation
import LightTableKit

enum MigrateWords {
    static let button = "Copy Originals to RAW Workbench…"
    static let help = "For a photoshoot that reads its originals where they are, off the RAW Workbench: lists what it would copy first, then copies them in, each checked; the folder they are in now is never changed"
    static let undo = "Point Back at the Previous Originals"
    static let undoHelp = "After Copy Originals to RAW Workbench: reads the originals from where they were before again; the copy stays on the RAW Workbench"
    static let undone = "This photoshoot reads its originals from where they were before again. The copy on the RAW Workbench was left as it is."
    static let editRefused = "Its originals are being copied onto the RAW Workbench now; edit it once that has ended."
    static let editorOpen = "A photo of this photoshoot is open in the editor or has edits not saved yet. Close the editor first, so no edit is missed. Nothing was copied."
    static let destinationChanged = "Where the copy would go has changed since it was asked (the RAW Workbench setting changed), so nothing was copied. Ask again."
}

struct OriginalsMigration: Equatable {
    let source: URL
    let destination: URL
    let parentToMake: URL?
    /// Paths inside the source, the originals first, then their sidecars.
    var files: [String] = []
    var originals = 0
    var sidecars = 0
    var bytes: Int64 = 0
    var freeSpace: Int64?
    var done = false

    static let backupName = "migrate-originals"

    var lines: [String] {
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        let free = freeSpace.map { ", \(ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)) free there" } ?? ""
        return ["\(done ? "Copied" : "Copies") \(originals) originals and \(sidecars) sidecars (\(size)) from \(PhotoshootPlan.shown(source))",
                "into \(PhotoshootPlan.shown(destination))\(free), each checked by its SHA-256; nothing in \(PhotoshootPlan.shown(source)) is changed.",
                "The paths inside the folder are kept, so picks.json and originals.json keep their keys; photoshoot.json is changed last, after a copy of it is kept beside it."]
    }
}

extension Library {
    /// Why its originals can't be copied onto the Workbench now, thrown; else the plan. Nothing is written.
    /// `claimed`: the migration itself asks, having marked the photoshoot `migrating` already.
    func originalsMigrationPlan(_ shoot: Photoshoot, seams: IngestSeams = IngestSeams(), claimed: Bool = false) async throws -> OriginalsMigration {
        guard let shoot = photoshoot(shoot.id), !shoot.isDemo else { throw ToolError("That photoshoot is not listed any more (examples can't be changed). Nothing was copied.") }
        if shoot.record.originalsRelinked { throw ToolError(RelocateOriginals.relinked) }
        if isCheckedOut(shoot) { throw ToolError(LocalWorkbenchWords.checkedOut(shoot.record.name)) }
        guard !shoot.record.photoDumpPath.isEmpty else { throw ToolError("This photoshoot records no originals folder, so there is nothing to copy.") }
        if (!claimed && migrating.contains(shoot.id)) || photoshootJobsRunning(shoot.folder) || cleanupActive(for: shoot) || workingCopyBusy(shoot)
            || batchDeleteRunning || ingestJob(for: shoot)?.running == true {
            throw ToolError(RegistrationWords.busy(summary(of: shoot).name))
        }
        let source = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        guard PhotoshootPlan.isFolder(source) else { throw ToolError("\(PhotoshootPlan.shown(source)) can't be reached now, so nothing was copied.") }
        if EditSessions.shared.holds(inside: source) { throw ToolError(MigrateWords.editorOpen) }
        guard OriginalsIndex.readChecked(in: shoot.folder) != nil else { throw ToolError(OriginalsIndex.notReady("nothing was copied")) }
        let (destination, parent) = try workbenchToMake(for: shoot)
        // Never the photoshoot's own folder or one holding it, a Workbench folder inside the source, another photoshoot's
        // originals, the Vault or a backup destination: the walk below copies whatever is under the source.
        if let refusal = originalsSourceRefusal(source, shootFolder: shoot.folder, into: destination, insideOwnFolderAllowed: true) {
            throw ToolError(refusal)
        }
        guard await originalsKindOffMain(source) != .workbench else { throw ToolError("Its originals are on the \(RawWorkbench.name) already, so nothing was copied.") }
        var plan = OriginalsMigration(source: source, destination: destination, parentToMake: parent)
        let limit = artemisSourceLimit
        guard let listed = await Task.detached(priority: .userInitiated, operation: { Library.migrationFiles(in: source, limit: limit) }).value else {
            throw ToolError("That folder holds more than \(limit.formatted()) files and folders, so nothing was copied.")
        }
        plan.files = listed.files
        plan.originals = listed.originals
        plan.sidecars = listed.sidecars
        plan.bytes = listed.bytes
        guard plan.originals > 0 else { throw ToolError("There are no originals in \(PhotoshootPlan.shown(source)), so nothing was copied.") }
        var there = (parent ?? destination).deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: there.path), there.path != "/" { there = there.deletingLastPathComponent() }
        let place = there
        plan.freeSpace = await Task.detached(priority: .userInitiated) { seams.freeSpace(place) }.value
        if let free = plan.freeSpace, free < plan.bytes {
            throw ToolError("There is not enough space on the \(RawWorkbench.name) for \(ByteCountFormatter.string(fromByteCount: plan.bytes, countStyle: .file)), so nothing was copied.")
        }
        return plan
    }

    /// The dry run (`dryRun`), or the copy, then originals.json and photoshoot.json. `afterWrite` is Ingest.copy's seam.
    /// `expecting`: the destination the question showed; Do It refuses when it would now be another.
    func migrateOriginalsToWorkbench(_ shoot: Photoshoot, dryRun: Bool, expecting: URL? = nil, seams: IngestSeams = IngestSeams(),
                                     afterWrite: ((URL) -> Void)? = nil, now: Date = .now) async throws -> OriginalsMigration {
        if dryRun { return try await originalsMigrationPlan(shoot, seams: seams) }
        // Claimed before the first await, so a second copy, an ingest or an edit can't start in between.
        let id = shoot.id
        if migrating.contains(id) { throw ToolError(RegistrationWords.busy(summary(of: shoot).name)) }
        migrating.insert(id)
        defer { migrating.remove(id) }
        let recorded = (photoshoot(id) ?? shoot).record.photoDumpPath
        let held = recorded.isEmpty ? nil : URL(fileURLWithPath: recorded, isDirectory: true)
        if let held { SidecarWriter.freeze(held) }
        defer { if let held { SidecarWriter.thaw(held) } }
        var plan = try await originalsMigrationPlan(shoot, seams: seams, claimed: true)
        if let expecting, expecting.standardizedFileURL.path != plan.destination.standardizedFileURL.path {
            throw ToolError(MigrateWords.destinationChanged)
        }
        let fm = FileManager.default
        var made: [URL] = []
        for dir in [plan.parentToMake, plan.destination].compactMap({ $0 }) {
            do { try fm.createDirectory(at: dir, withIntermediateDirectories: false) } catch {
                for dir in made.reversed() { rmdir(dir.path) }
                throw ToolError("\(PhotoshootPlan.shown(dir)) couldn't be made (\(error.localizedDescription)), so nothing was copied.")
            }
            made.append(dir)
        }
        let (source, destination, files, label) = (plan.source, plan.destination, plan.files, Ingest.label(of: plan.source))
        let copied = await Task.detached(priority: .userInitiated) { () -> Result<[OriginalEntry], ToolError> in
            Library.copyKeepingPaths(files, from: source, into: destination, label: label, seams: seams, afterWrite: afterWrite, now: now)
        }.value
        let entries: [OriginalEntry]
        switch copied {
        case let .success(copiedEntries): entries = copiedEntries
        case let .failure(error):
            // Only folders this call made, and only when nothing is in them (rmdir), so a retry is not blocked.
            for dir in made.reversed() { rmdir(dir.path) }
            throw error
        }
        let url = RecordStore.url(PhotoshootRecord.fileName, in: shoot.folder)
        guard let current = photoshoot(shoot.id), current.record.photoDumpPath == source.path, !current.record.originalsRelinked else {
            throw ToolError("The photoshoot's originals folder changed while it was copying, so it was not changed. The copies are in \(PhotoshootPlan.shown(destination)); nothing was deleted.")
        }
        do {
            let index = OriginalsIndex.read(in: shoot.folder)
            let indexURL = RecordStore.url(OriginalsIndex.fileName, in: shoot.folder)
            if fm.fileExists(atPath: indexURL.path) {
                let kept = try Relink.keepCopy(of: shoot.folder, before: OriginalsMigration.backupName, now: now).lastPathComponent
                try fm.copyItem(at: indexURL, to: shoot.folder.appending(path: kept.replacingOccurrences(of: PhotoshootRecord.fileName, with: OriginalsIndex.fileName)))
            } else {
                _ = try Relink.keepCopy(of: shoot.folder, before: OriginalsMigration.backupName, now: now)
            }
            try OriginalsIndex.add(entries.filter { index[$0.path] == nil }, in: shoot.folder, photoshoot: current.record.id)
            try JSONFile.write(url, version: PhotoshootRecord.currentVersion) { old in
                var out = old
                out["photoDumpPath"] = destination.standardizedFileURL.path
                return out
            }
        } catch {
            throw ToolError("Every file was copied and checked into \(PhotoshootPlan.shown(destination)), but the photoshoot's records couldn't be changed: \(error.localizedDescription) It still reads \(PhotoshootPlan.shown(source)).")
        }
        reloadPhotoshoots()
        plan.done = true
        return plan
    }

    /// The newest copy of photoshoot.json Copy Originals to RAW Workbench kept, or nil: by its time stamp, then its
    /// count (Relink.keepCopy's `-2`, `-3` for copies within one second; a plain name sort puts `-2.bak` first).
    nonisolated static func lastMigrationBackup(in folder: URL) -> URL? {
        let prefix = "\(PhotoshootRecord.fileName).before-\(OriginalsMigration.backupName)-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        func order(_ name: String) -> (String, Int) {
            let parts = name.dropFirst(prefix.count).dropLast(".bak".count).split(separator: "-")
            let count = parts.count > 2 ? Int(parts[2]) ?? 1 : 1
            return (parts.prefix(2).joined(separator: "-"), count)
        }
        return names.filter { $0.hasPrefix(prefix) && $0.hasSuffix(".bak") }.max { order($0) < order($1) }.map { folder.appending(path: $0) }
    }

    /// Point Back at the Previous Originals: photoshoot.json's originals folder back to the one before the copy, only
    /// when nothing else in it changed since. The copy stays on the Workbench. Nil when done, else one sentence.
    func undoMigrateOriginals(_ shoot: Photoshoot, now: Date = .now) -> String? {
        guard let shoot = photoshoot(shoot.id), !shoot.isDemo else { return "That photoshoot is not listed any more, so nothing was changed." }
        if photoshootBusy(shoot.folder) || cleanupActive(for: shoot) || workingCopyBusy(shoot) || batchDeleteRunning || ingestJob(for: shoot)?.running == true {
            return RegistrationWords.busy(summary(of: shoot).name)
        }
        let url = RecordStore.url(PhotoshootRecord.fileName, in: shoot.folder)
        guard let bak = Self.lastMigrationBackup(in: shoot.folder), let before = JSONFile.read(bak), let now0 = JSONFile.read(url),
              let previous = before["photoDumpPath"] as? String, !previous.isEmpty else {
            return "No copy of photoshoot.json from before Copy Originals to \(RawWorkbench.name) is here, so nothing was changed."
        }
        // The version stamp too: the copy rewrites it as this build's, which is no change made since.
        var a = before, b = now0
        (a["photoDumpPath"], a["version"], b["photoDumpPath"], b["version"]) = (nil, nil, nil, nil)
        guard (now0["photoDumpPath"] as? String) != previous, NSDictionary(dictionary: a).isEqual(to: b) else {
            return "The photoshoot's record changed since its originals were copied, so it was not pointed back. Relocate Originals can point it at a folder."
        }
        do {
            _ = try Relink.keepCopy(of: shoot.folder, before: "undo-\(OriginalsMigration.backupName)", now: now)
            try JSONFile.write(url, version: PhotoshootRecord.currentVersion) { old in
                var out = old
                out["photoDumpPath"] = previous
                return out
            }
        } catch {
            return "It couldn't be pointed back: \(error.localizedDescription)"
        }
        reloadPhotoshoots()
        return nil
    }

    /// The originals (Ingest's kinds of file) and their sidecars (an editor's settings, by the original's name or stem),
    /// by path inside `source`, dot-named files left out; nil past `limit` entries.
    nonisolated static func migrationFiles(in source: URL, limit: Int) -> (files: [String], originals: Int, sidecars: Int, bytes: Int64)? {
        guard let walk = FileManager.default.enumerator(at: source, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                                        options: [.skipsPackageDescendants]) else { return ([], 0, 0, 0) }
        var originals: [String] = [], others: [String] = [], sizes: [String: Int64] = [:], seen = 0
        for url in DotNamed.visible(walk) {
            seen += 1
            if seen > limit { return nil }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true else { continue }
            let rel = Ingest.relative(url, in: source)
            sizes[rel] = Int64(values?.fileSize ?? 0)
            if Originals.isIngestible(url) { originals.append(rel) } else { others.append(rel) }
        }
        let names = Set(originals + originals.map { ($0 as NSString).deletingPathExtension })
        let sidecars = others.filter {
            BatchDelete.sidecarExtensions.contains(($0 as NSString).pathExtension.lowercased()) && names.contains(($0 as NSString).deletingPathExtension)
        }
        let order = { (a: String, b: String) in a.localizedStandardCompare(b) == .orderedAscending }
        let files = originals.sorted(by: order) + sidecars.sorted(by: order)
        return (files, originals.count, sidecars.count, files.reduce(0) { $0 + (sizes[$1] ?? 0) })
    }

    /// Each file into the same path under `destination`, by Ingest's checked copy; an original read-only, a sidecar
    /// keeping its own permissions. Stops at the first file that fails, saying which; what was copied stays.
    nonisolated static func copyKeepingPaths(_ files: [String], from source: URL, into destination: URL, label: String, seams: IngestSeams,
                                             afterWrite: ((URL) -> Void)?, now: Date) -> Result<[OriginalEntry], ToolError> {
        let fm = FileManager.default, tag = seams.partialTag ?? UUID().uuidString, cancel = IngestCancel()
        var entries: [OriginalEntry] = []
        for rel in files {
            let file = source.appending(path: rel), target = destination.appending(path: rel)
            do {
                var info = stat()
                guard stat(file.path, &info) == 0 else { throw Ingest.Failure(message: "it can't be read") }
                let mtime = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                let original = Originals.isIngestible(file)
                let sha = try Ingest.copy(file, into: target, expected: (Int64(info.st_size), mtime), tag: tag, source: source, cancel: cancel,
                                          seams: seams, afterWrite: afterWrite, chunkRead: {}, keepMode: !original, wrote: { _ in })
                guard original else { continue }
                let facts = Originals.isVideo(target) ? CaptureFacts() : CaptureFacts.read(target)
                entries.append(OriginalEntry(path: rel, size: Int64(info.st_size), modified: Date(timeIntervalSince1970: mtime), captured: facts.captured,
                                             bodySerial: facts.bodySerial, imageUniqueID: facts.imageUniqueID, fileNumber: CaptureFacts.fileNumber(file.lastPathComponent),
                                             shutterCount: facts.shutterCount, sha256: sha, ingested: now, source: label))
            } catch {
                let why = (error as? Ingest.Failure)?.message ?? error.localizedDescription
                return .failure(ToolError("\(rel) was not copied: \(why). The \(entries.count) checked so far are in \(PhotoshootPlan.shown(destination)); nothing was deleted, and the photoshoot still reads \(PhotoshootPlan.shown(source)). Move that folder aside to try again."))
            }
        }
        return .success(entries)
    }
}
