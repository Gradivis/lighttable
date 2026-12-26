//
//  Registrations.swift
//  LightTable
//
//  Alpha 56: what LightTable lists and where, and the three plain tools for a folder that
//  moved. A registration is only a listing (a remembered folder and its bookmark); forgetting one touches nothing on
//  disk. Re-point changes where a listing points after the folder moved, once the record there has the same id.
//  Relocate Originals changes only `photoDumpPath` in photoshoot.json. No file is ever moved, copied or deleted here.
//

import Foundation

struct Registration: Identifiable, Hashable {
    enum Kind: String { case photoshoot, gallery }
    /// `dead`: the folder can't be found though its drive is there (moved, renamed, or a bookmark that no longer
    /// resolves); `offline`: its drive isn't connected.
    enum State: String { case listed, downloading, offline, dead = "dead_bookmark" }

    let kind: Kind
    let path: String
    let state: State

    var id: String { kind.rawValue + ":" + path }
    var folder: URL { URL(fileURLWithPath: path, isDirectory: true) }
    var name: String { folder.lastPathComponent }

    /// A folder that is not there: offline when its volume is not mounted, else dead.
    static func missingState(_ path: String, mounted: (String) -> Bool = volumeMounted) -> State {
        mounted(path) ? .dead : .offline
    }

    /// Whether the volume a path is on is mounted now (a path outside /Volumes is on this Mac's own disk).
    static func volumeMounted(_ path: String) -> Bool {
        let parts = URL(fileURLWithPath: path).standardizedFileURL.pathComponents
        guard parts.count > 2, parts[1] == "Volumes" else { return true }
        return FileManager.default.fileExists(atPath: "/Volumes/" + parts[2])
    }
}

enum RegistrationWords {
    static let forgetPhotoshoot = "Remove This Photoshoot\u{2026}"
    static let forgetGallery = "Remove Gallery\u{2026}"
    static let repoint = "Re-point\u{2026}"
    static let relocateOriginals = "Relocate Originals\u{2026}"
    static let takeDown = "Also take the online copy down"
    static let notAvailable = "Not available yet"

    static func quoted(_ name: String) -> String { "\u{201C}\(name)\u{201D}" }

    static func forgetQuestion(_ r: Registration) -> String {
        switch r.kind {
        case .photoshoot:
            // ST1 Q5: once its records are kept on this Mac, their copies in its folder are taken away (the photos never).
            RecordStore.isMigrated(r.folder)
                ? "Remove \(quoted(r.name))? LightTable stops listing it and its photos are not touched. Its ratings, picks and analysis stay on this Mac; their copies in its folder are taken away until you add it again with Add an Existing Photoshoot."
                : "Remove \(quoted(r.name))? Nothing on disk is touched: LightTable only stops listing it. You can add it again at any time with Add an Existing Photoshoot."
        case .gallery:
            "Remove \(quoted(r.name))? Nothing on disk is touched: LightTable only stops listing it, and an online copy, if it has one, stays as it is. You can add it again at any time with \(PhotoshootWords.importGallery)."
        }
    }

    static func busy(_ name: String) -> String {
        "LightTable is working on \(quoted(name)) now (an import, a backup, a Clean Up or a Vault copy), so nothing was changed. Try again once it is done."
    }

    static func state(_ r: Registration) -> String {
        switch r.state {
        case .listed: "Listed"
        case .downloading: PhotoshootWords.photoshootDownloading
        case .offline: "Offline: its drive isn't connected"
        case .dead: "Can't be found: the folder may have moved or been renamed"
        }
    }

    static let notListed = "That isn't listed in LightTable any more, so nothing was changed."
}

/// What Re-point found in the folder chosen, before anything is changed.
struct RepointCheck: Equatable {
    let registration: Registration
    let newFolder: URL
    var foundID: String?
    var expectedID: String?
    var originalsRecorded = 0
    var originalsFound = 0
    var originalsFolder = ""
    var finals = 0
    /// Review: the folder it is listed at is still there (a copy was chosen, not a moved folder).
    var oldStillThere = false
    /// Review: another listed one has the same id (one of the two is a copy of the other's folder).
    var sharesID = false
    /// Why it can't be applied, or nil.
    var problem: String?

    static let changedSinceCheck = "The record in that folder changed since the check, so nothing was changed. Check again."

    var canApply: Bool { problem == nil }

    var lines: [String] {
        if let problem { return [problem] }
        var out: [String] = []
        switch registration.kind {
        case .photoshoot:
            out.append("photoshoot.json there has the same id, so it is this photoshoot.")
            out.append(originalsFolder.isEmpty ? "It records no originals location."
                       : "Originals: \(originalsFound) of \(originalsRecorded) recorded originals found at \(originalsFolder), by name and size.")
            out.append("Finals: \(finals).")
        case .gallery:
            out.append("gallery.json there has the same id, so it is this gallery.")
            out.append("Finals: \(finals).")
        }
        if oldStillThere {
            out.append("The folder it is listed at now is still there (\(registration.path)); it is left as it is and no longer listed.")
        }
        if sharesID {
            out.append("Another listed \(registration.kind == .photoshoot ? "photoshoot" : "gallery") has the same id (a copy of a folder); each keeps its own listing.")
        }
        out.append("Only LightTable's listing changes; nothing in either folder is moved, copied or written.")
        return out
    }
}

enum Repoint {
    /// Off the main thread: reads the record in `newFolder` and counts what is there. `listed` holds the paths of
    /// every other registration; `listedIDs` the ids of every other listed gallery or photoshoot.
    static func check(_ r: Registration, expectedID: String?, newFolder: URL, listed: Set<String>, listedIDs: Set<String>) -> RepointCheck {
        let new = newFolder.standardizedFileURL
        var c = RepointCheck(registration: r, newFolder: new, expectedID: expectedID)
        let what = r.kind == .photoshoot ? "photoshoot" : "gallery"
        let file = r.kind == .photoshoot ? PhotoshootRecord.fileName : Gallery.sidecarName
        let add = r.kind == .photoshoot ? "Add an Existing Photoshoot" : PhotoshootWords.importGallery
        if Library.pathKey(new) == Library.pathKey(r.folder) {
            c.problem = "That is the folder this \(what) is listed at already, so nothing was changed."
            return c
        }
        if listed.contains(Library.pathKey(new)) {
            c.problem = "That folder is already listed in LightTable, so nothing was changed."
            return c
        }
        guard PhotoshootPlan.isFolder(new) else {
            c.problem = "The folder isn't there: \(PhotoshootPlan.shown(new))."
            return c
        }
        let url = new.appending(path: file)
        if JSONFile.stillDownloading(url) {
            c.problem = "\(file) in that folder is still being downloaded from iCloud, so nothing was checked. Try again in a moment."
            return c
        }
        switch r.kind {
        case .photoshoot:
            guard let record = PhotoshootRecord.read(url) else {
                c.problem = "That folder has no \(file) LightTable can read, so it isn't this photoshoot. Nothing was changed."
                return c
            }
            c.foundID = record.id
            c.originalsFolder = record.photoDumpPath
            if !record.photoDumpPath.isEmpty, let index = OriginalsIndex.readChecked(in: new) {
                let rows = index.values.filter { $0.removed == nil }
                c.originalsRecorded = rows.count
                let at = URL(fileURLWithPath: record.photoDumpPath, isDirectory: true)
                c.originalsFound = rows.filter { OriginalsIndex.stillThere($0, in: at) }.count
            }
            let finals = record.galleries.first.map { $0.folder == "." ? new : new.appending(path: $0.folder) }
            c.finals = finals.map { Originals.list($0.path).files.count } ?? 0
        case .gallery:
            let read = Gallery.readSidecarChecked(new)
            guard let sidecar = read.sidecar, !read.unreadable else {
                c.problem = "That folder has no \(file) LightTable can read, so it isn't this gallery. Nothing was changed."
                return c
            }
            c.foundID = (sidecar["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            c.finals = FolderScan.photos(in: new).count
        }
        guard let expectedID else {
            c.problem = "LightTable doesn't know this \(what)'s id (it hasn't been read since alpha 56), so it can't check that folder holds the same \(what). Nothing was changed. Remove it, then add the folder with \(add)."
            return c
        }
        guard let found = c.foundID, found == expectedID else {
            c.problem = "The \(file) in that folder has another id, so it is a different \(what). Nothing was changed."
            return c
        }
        // Review: a copy has the same id as its original, so the same id listed elsewhere is said, never refused.
        c.sharesID = listedIDs.contains(found)
        c.oldStillThere = FileManager.default.fileExists(atPath: r.path)
        return c
    }
}

/// What Relocate Originals found in the folder chosen, before anything is changed.
struct RelocateCheck: Equatable {
    let oldPath: String
    let newFolder: URL
    var recorded = 0
    var found = 0
    var problem: String?

    var canApply: Bool { problem == nil }

    var lines: [String] {
        if let problem { return [problem] }
        return ["Originals: \(found) of \(recorded) recorded originals found there, by name and size."
                + (found < recorded ? " The others are not there (or differ in size); they stay recorded as they are." : ""),
                "Only photoshoot.json's originals location changes (a copy of photoshoot.json is kept beside it first); no file is moved, copied or deleted."]
    }
}

enum RelocateOriginals {
    static let relinked = "This photoshoot is relinked to another copy of its originals; use Relink to the Previous Location, which has its own undo, so nothing was changed."

    /// Why this photoshoot's originals location can't be changed at all, or nil.
    static func refusal(_ shoot: Photoshoot) -> String? {
        if shoot.isDemo { return "Not for the example photoshoot." }
        if shoot.record.originalsRelinked { return relinked }
        if shoot.record.photoDumpPath.isEmpty { return RelinkWords.noOriginalsLocation.replacingOccurrences(of: "relinked", with: "relocated") }
        return nil
    }

    /// Off the main thread: how many of the originals originals.json records (not removed) are in `newFolder`.
    /// IMPORT-WB: a folder on a network drive, a removable disk or in a cloud folder is refused (`kind`).
    static func check(_ shoot: Photoshoot, newFolder: URL,
                      kind: (URL) -> OriginalsSource.Kind = { OriginalsSource.kind($0, workbenchRoots: []) }) -> RelocateCheck {
        let new = newFolder.standardizedFileURL
        var c = RelocateCheck(oldPath: shoot.record.photoDumpPath, newFolder: new)
        if let refusal = refusal(shoot) { c.problem = refusal; return c }
        if Library.workingCopyKey(new.path) == Library.workingCopyKey(shoot.record.photoDumpPath) {
            c.problem = RelinkWords.sameLocation
            return c
        }
        guard PhotoshootPlan.isFolder(new) else { c.problem = "The folder isn't there: \(PhotoshootPlan.shown(new))."; return c }
        if [.network, .removable, .cloud].contains(kind(new)) { c.problem = OriginalsCopyWords.relocateRefused; return c }
        guard let index = OriginalsIndex.readChecked(in: shoot.folder) else { c.problem = OriginalsIndex.notReady("nothing was checked"); return c }
        let rows = index.values.filter { $0.removed == nil }
        c.recorded = rows.count
        c.found = rows.filter { OriginalsIndex.stillThere($0, in: new) }.count
        if c.recorded > 0, c.found == 0 { c.problem = "None of this photoshoot's \(c.recorded) recorded originals are in that folder, so it was not relocated." }
        return c
    }

    /// Writes only `photoDumpPath`, after a copy of photoshoot.json beside it. Nil when done, else one sentence.
    static func apply(_ check: RelocateCheck, to shoot: Photoshoot, now: Date = .now) -> String? {
        if let refusal = refusal(shoot) { return refusal }
        guard check.canApply else { return check.problem }
        let url = RecordStore.url(PhotoshootRecord.fileName, in: shoot.folder)
        guard let current = PhotoshootRecord.read(url), current.photoDumpPath == check.oldPath, !current.originalsRelinked else {
            return "The photoshoot's record changed since the check, so nothing was changed. Check again."
        }
        do {
            try Relink.keepCopy(of: shoot.folder, before: "relocate", now: now)
            try JSONFile.write(url, version: PhotoshootRecord.currentVersion) { old in
                var out = old
                out["photoDumpPath"] = check.newFolder.path
                return out
            }
            return nil
        } catch {
            return "The originals location couldn't be changed: \(error.localizedDescription)"
        }
    }
}
