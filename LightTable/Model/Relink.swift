//
//  Relink.swift
//  LightTable
//
//  Alpha 51: Relink Originals and the Lightroom catalogue folder.
//
//  Relink: once finals are exported and the originals are on Backup Drive, the user may let the Photo Dump copy go and point
//  the photoshoot at the backup. Never automatic. Every original originals.json lists is checked in the chosen folder
//  by its path, size and SHA-256 (off the main thread, cancellable); only when every one matches is the record changed:
//  `photoDumpPath` (the "originals location") becomes the folder and the old one is kept in `previousOriginals` with
//  the date, so it can be undone. No file is touched anywhere. A relinked location is read in place, like a folder
//  added with Add an existing photoshoot, and treated as read-only: no Delete, no ingest, no backup from it.
//
//  Catalogue: New Photoshoot makes `Catalogue/Lightroom` inside the photoshoot's own folder, where he makes the
//  Lightroom catalog; a `.lrcat` found there is offered for linking. LightTable lists the folder by name only and never
//  opens, reads or writes the catalog.
//

import Foundation
import Observation

struct RelinkReport: Equatable {
    var folder: URL
    var total = 0
    var matched = 0
    var missing: [String] = []
    var different: [String] = []
    var unsafe: [String] = []
    var extra: [String] = []

    /// Path and SHA-256 of every original checked, so Relink can be refused if the index changed since.
    var checked: [String: String] = [:]
    /// Alpha 55: originals.json couldn't be read, so nothing was checked.
    var notReady = false

    var everythingMatches: Bool { total > 0 && matched == total && missing.isEmpty && different.isEmpty && unsafe.isEmpty }

    var lines: [String] {
        if notReady { return [OriginalsIndex.notReady("nothing was checked")] }
        var out = ["Matched: \(matched) of \(total)."]
        func list(_ names: [String]) -> String {
            names.prefix(20).joined(separator: ", ") + (names.count > 20 ? ", and \(names.count - 20) more" : "")
        }
        if !missing.isEmpty { out.append("Missing: \(missing.count) (\(list(missing))).") }
        if !different.isEmpty { out.append("Different: \(different.count) (\(list(different))).") }
        if !unsafe.isEmpty { out.append("Not followed: \(unsafe.count) (\(list(unsafe))): the path leaves the chosen folder, passes through a link, or leads back into the RAW Workbench.") }
        if !extra.isEmpty { out.append("Note: \(extra.count) other \(extra.count == 1 ? "file is" : "files are") there too (\(list(extra))); they are left as they are and don't stop the relink.") }
        out.append(everythingMatches ? "Every original is there, the same size and the same bytes." : RelinkWords.notAllMatched)
        return out
    }
}

enum RelinkWords {
    static let button = "Relink Originals…"
    static let undo = "Relink to the Previous Location"
    static let prompt = "Finals are up to date. Link this photoshoot to the backed-up originals?"
    static let lightroomNote = "Lightroom keeps its own links to the originals: in Lightroom, use Find Missing Folder to point it at the new place."
    static let readOnly = "This photoshoot's originals are read from a relinked location, which LightTable never deletes from. Relink to the previous location first."
    static let readOnlyReason = "in a relinked originals location, which LightTable only reads"
    static let notAllMatched = "Relink is offered only when every original matches, so nothing was changed."
    static let ingestRefused = "This photoshoot's originals are read from a relinked location, which LightTable never writes to. Relink to the previous location to import more."
    static let changedSinceCheck = "The originals changed since the check, so nothing was changed. Check again."
    static let busy = "Wait until this photoshoot's import or backup is done, then relink."
    static let sameLocation = "That folder is already this photoshoot's originals location, so nothing was changed."
    static let editRefused = "This photoshoot's originals are read from a relinked location; LightCraft would write its settings files beside them, so nothing was opened."
    static let noOriginalsLocation = "This photoshoot records no originals location, so nothing was relinked."
    static let nothingToUndo = "This photoshoot has no previous originals location, so nothing was changed."
}

enum Relink {
    /// Every original not removed by Batch delete, checked in `folder` by relative path, size and SHA-256. Runs on the
    /// caller's thread (call it off the main one); nil once `cancel` is set.
    static func check(_ index: [String: OriginalEntry], in folder: URL, excluding: URL? = nil, cancel: IngestCancel = IngestCancel(),
                      progress: (IngestProgress) -> Void = { _ in }) -> RelinkReport? {
        let rows = index.values.filter { $0.removed == nil }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        var report = RelinkReport(folder: folder.standardizedFileURL, total: rows.count)
        report.checked = Dictionary(uniqueKeysWithValues: rows.map { ($0.path, $0.sha256) })
        let bytesTotal = rows.reduce(0) { $0 + $1.size }
        var done: Int64 = 0
        let base = OriginalPath.real(folder.path)
        let old = excluding.flatMap { OriginalPath.real($0.path) }
        for (at, e) in rows.enumerated() {
            if cancel.isCancelled { return nil }
            progress(IngestProgress(done: at, total: rows.count, name: e.name, bytesDone: done, bytesTotal: bytesTotal))
            defer { done += e.size }
            // Review fix 7a and 8: a recorded path is never followed out of the chosen folder, through a link, or
            // back into the old working copy.
            guard let url = OriginalPath.safe(e.path, in: folder) else { report.unsafe.append(e.path); continue }
            var info = stat()
            guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { report.missing.append(e.path); continue }
            if let resolved = OriginalPath.real(url.path) {
                let outside = base.map { !resolved.hasPrefix($0 + "/") } ?? true
                let backHome = old.map { resolved == $0 || resolved.hasPrefix($0 + "/") } ?? false
                if outside || backHome { report.unsafe.append(e.path); continue }
            }
            guard Int64(info.st_size) == e.size else { report.different.append(e.path); continue }
            do {
                if try Ingest.hash(url, cancel: cancel) == e.sha256 { report.matched += 1 } else { report.different.append(e.path) }
            } catch is CancellationError {
                return nil
            } catch {
                report.different.append(e.path)
            }
        }
        // Review fix 7e: other image files there are a note, never a reason to refuse.
        let known = Set(index.keys)
        report.extra = Originals.list(folder.path).files.map { Originals.key($0, in: folder) }.filter { !known.contains($0) }.sorted()
        progress(IngestProgress(done: rows.count, total: rows.count, name: "", bytesDone: bytesTotal, bytesTotal: bytesTotal))
        return report
    }

    /// Review fix 7d: a copy of photoshoot.json before each relink and each undo, never over an existing one.
    @discardableResult
    static func keepCopy(of shootFolder: URL, before what: String, now: Date) throws -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let record = RecordStore.url(PhotoshootRecord.fileName, in: shootFolder)
        var name = "\(PhotoshootRecord.fileName).before-\(what)-\(f.string(from: now))"
        var n = 1
        while FileManager.default.fileExists(atPath: shootFolder.appending(path: name + ".bak").path) {
            n += 1
            name = "\(PhotoshootRecord.fileName).before-\(what)-\(f.string(from: now))-\(n)"
        }
        let copy = shootFolder.appending(path: name + ".bak")
        try FileManager.default.copyItem(at: record, to: copy)
        return copy
    }

    /// The folder offered first: a destination's Originals folder this photoshoot is fully backed up to.
    static func suggestion(for shoot: Photoshoot) -> URL? {
        shoot.record.backups.first { $0.state == .verified && !$0.path.isEmpty && !AlternateBackup.isAlternate($0.destination) }.map { URL(fileURLWithPath: $0.path, isDirectory: true) }
    }

    /// Points the photoshoot's originals at the checked folder, keeping the old location in `previousOriginals`. Only
    /// photoshoot.json changes (coordinated replace, every other key kept). Nil when done, else one sentence.
    static func apply(_ report: RelinkReport, to shoot: Photoshoot, now: Date = .now) -> String? {
        guard !shoot.isDemo else { return "Not for the example photoshoot." }
        guard report.everythingMatches else { return RelinkWords.notAllMatched }
        let new = report.folder.standardizedFileURL.path
        guard !shoot.record.photoDumpPath.isEmpty else { return RelinkWords.noOriginalsLocation }
        guard Library.workingCopyKey(new) != Library.workingCopyKey(shoot.record.photoDumpPath) else { return RelinkWords.sameLocation }
        // Review fix 7c: the very same originals (every path and checksum) as when the check ran.
        guard let index = OriginalsIndex.readChecked(in: shoot.folder, workingCopy: OriginalsIndex.workingCopy(of: shoot)) else { return OriginalsIndex.notReady("nothing was changed") }
        let current = index.values.filter { $0.removed == nil }
        guard Dictionary(uniqueKeysWithValues: current.map { ($0.path, $0.sha256) }) == report.checked else { return RelinkWords.changedSinceCheck }
        do {
            try keepCopy(of: shoot.folder, before: "relink", now: now)
            try JSONFile.write(RecordStore.url(PhotoshootRecord.fileName, in: shoot.folder), version: PhotoshootRecord.currentVersion) { old in
                var out = old
                var list = old["previousOriginals"] as? [[String: Any]] ?? []
                list.append(["path": old["photoDumpPath"] as? String ?? shoot.record.photoDumpPath, "until": PhotoshootRecord.stamp(now)])
                out["previousOriginals"] = list
                out["photoDumpPath"] = new
                return out
            }
            return nil
        } catch {
            return "The photoshoot couldn't be relinked: \(error.localizedDescription)"
        }
    }

    /// Back to the location before the last relink. Nil when done, else one sentence.
    static func undo(_ shoot: Photoshoot, now: Date = .now) -> String? {
        guard shoot.record.originalsRelinked else { return RelinkWords.nothingToUndo }
        do {
            try keepCopy(of: shoot.folder, before: "undo", now: now)
            try JSONFile.write(RecordStore.url(PhotoshootRecord.fileName, in: shoot.folder), version: PhotoshootRecord.currentVersion) { old in
                var out = old
                var list = old["previousOriginals"] as? [[String: Any]] ?? []
                guard let last = list.popLast(), let path = last["path"] as? String, !path.isEmpty else {
                    throw PhotoshootMaker.Failure(message: RelinkWords.nothingToUndo)
                }
                out["photoDumpPath"] = path
                out["previousOriginals"] = list.isEmpty ? nil : list
                return out
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

/// The check behind Relink Originals…, off the main thread, with byte progress and Stop.
@MainActor
@Observable
final class RelinkCheck {
    private(set) var running = false
    private(set) var bytesDone: Int64 = 0
    private(set) var bytesTotal: Int64 = 0
    private(set) var report: RelinkReport?
    @ObservationIgnored private var token = IngestCancel()
    @ObservationIgnored private var task: Task<Void, Never>?

    var line: String { "Checking \(IngestJob.bytes(bytesDone)) of \(IngestJob.bytes(bytesTotal))" }

    func start(_ shoot: Photoshoot, folder: URL) {
        guard !running else { return }
        token = IngestCancel()
        running = true
        report = nil
        bytesDone = 0
        bytesTotal = 0
        // Alpha 56 (review finding iii): no URL made from an empty path, and marks healed only against the working copy.
        let token = token, shootFolder = shoot.folder, healing = OriginalsIndex.workingCopy(of: shoot)
        let workingCopy = shoot.record.photoDumpPath.isEmpty ? nil : URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        let relay = ProgressRelay(deliver: { [weak self] p in Task { @MainActor in self?.apply(p) } })
        task = Task { [weak self] in
            let report = await Task.detached(priority: .userInitiated) { () -> RelinkReport? in
                guard let index = OriginalsIndex.readChecked(in: shootFolder, workingCopy: healing) else { return RelinkReport(folder: folder.standardizedFileURL, notReady: true) }
                return Relink.check(index, in: folder, excluding: workingCopy, cancel: token, progress: relay.send)
            }.value
            self?.end(report)
        }
    }

    func stop() { token.cancel() }

    func finished() async { await task?.value }

    private func apply(_ p: IngestProgress) {
        guard running else { return }
        bytesDone = p.bytesDone
        bytesTotal = p.bytesTotal
    }

    private func end(_ report: RelinkReport?) {
        self.report = report
        running = false
    }
}

enum LightroomCatalogue {
    /// The folder's name, as the user named it.
    static let folderName = "Catalogue"
    static let lightroomName = "Lightroom"
    static let makeButton = "Make the Catalogue Folder"
    /// FBB1: the header's catalog button, the SF Symbol he pasted (U+10001A), left of Show in Finder.
    static let symbol = "l.circle"
    static let help = "Create your Lightroom catalog here: makes its folder inside this photoshoot's folder (then in Lightroom, File › New Catalog there, and link it)"

    static func catalogueFolder(of shootFolder: URL) -> URL { shootFolder.appending(path: folderName, directoryHint: .isDirectory) }
    static func folder(of shootFolder: URL) -> URL { catalogueFolder(of: shootFolder).appending(path: lightroomName, directoryHint: .isDirectory) }

    /// Makes Catalogue/Lightroom inside the photoshoot's own folder, each level only when missing and never with
    /// intermediates. Nil when done (or already there), else one sentence.
    static func make(in shootFolder: URL) -> String? {
        guard PhotoshootPlan.isFolder(shootFolder) else { return "The photoshoot's folder can't be reached, so the folder for the Lightroom catalog wasn't made." }
        for folder in [catalogueFolder(of: shootFolder), folder(of: shootFolder)] where !PhotoshootPlan.isFolder(folder) {
            do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) } catch {
                return "Couldn't make \(PhotoshootPlan.shown(folder)): \(error.localizedDescription)"
            }
        }
        return nil
    }

    /// The `.lrcat` files in Catalogue/Lightroom, by name only (never opened).
    static func found(in shootFolder: URL) -> [URL] { list(folder(of: shootFolder)) }

    private static func list(_ folder: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { ($0 as NSString).pathExtension.lowercased() == "lrcat" && !$0.hasPrefix(".") }
            .filter { name in
                var info = stat()
                return lstat(folder.appending(path: name).path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
            }
            .sorted().map { folder.appending(path: $0) }
    }

    /// Alpha 52: the photoshoot's catalog folder, `<its RAW Workbench folder>/Catalogue/Lightroom`, beside the photos it
    /// catalogs (a catalog kept in iCloud Drive risks eviction and sync damage while Lightroom has it open).
    static func folder(ofWorkbench workbench: URL) -> URL {
        workbench.appending(path: folderName, directoryHint: .isDirectory).appending(path: lightroomName, directoryHint: .isDirectory)
    }

    /// Nil when the photoshoot records no RAW Workbench folder or is relinked (its catalog then went with the originals).
    static func folder(for shoot: Photoshoot) -> URL? {
        guard !shoot.isDemo, !shoot.record.photoDumpPath.isEmpty, !shoot.record.originalsRelinked else { return nil }
        return folder(ofWorkbench: URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true))
    }

    /// Makes Catalogue/Lightroom inside the photoshoot's RAW Workbench folder only, each level only when missing.
    static func make(for shoot: Photoshoot) -> String? {
        guard let lightroom = folder(for: shoot) else { return "This photoshoot has no RAW Workbench folder, so the folder for the Lightroom catalog wasn't made." }
        let workbench = lightroom.deletingLastPathComponent().deletingLastPathComponent()
        guard PhotoshootPlan.isFolder(workbench) else { return "The RAW Workbench folder can't be reached, so the folder for the Lightroom catalog wasn't made." }
        for folder in [lightroom.deletingLastPathComponent(), lightroom] where !PhotoshootPlan.isFolder(folder) {
            do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) } catch {
                return "Couldn't make \(PhotoshootPlan.shown(folder)): \(error.localizedDescription)"
            }
        }
        return nil
    }

    /// The catalogs in the workbench's folder, else in alpha 51's folder inside the photoshoot's own (read only).
    static func found(for shoot: Photoshoot) -> [URL] {
        if let lightroom = folder(for: shoot) {
            let here = list(lightroom)
            if !here.isEmpty { return here }
        }
        return shoot.isDemo ? [] : found(in: shoot.folder)
    }

    static func made(for lightroom: URL) -> String { "Made \(PhotoshootPlan.shown(lightroom)) for the Lightroom catalog." }

    static func made(_ shootFolder: URL) -> String { "Made \(PhotoshootPlan.shown(folder(of: shootFolder))) for the Lightroom catalog." }
    static func offer(_ file: URL) -> String { "Link \(file.lastPathComponent) to this photoshoot?" }
}
