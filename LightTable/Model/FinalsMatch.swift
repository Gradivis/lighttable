//
//  FinalsMatch.swift
//  LightTable
//
//  Alpha 61: the finals watcher and matching finals to their originals. While a
//  photoshoot's screen is open (and it is not archived), its Finals folder is looked at every two seconds off the main
//  thread, by names, sizes and times only; once a change has held for one more look, the screen reads both sides again.
//  Each final directly in Finals is matched to its original by FinalsSync (its record, else the same stem in one
//  folder, a raw first, else the capture time). What was found is kept under `matching` in finals.json, written only
//  when it changes, so it can still be shown while the originals can't be reached (a drive offline, the RAW Workbench
//  cleaned up). Finals, originals and sidecars are only ever read.
//  Alpha 62: matched by the raw's name inside Lightroom's export name too (FinalsSync), shown
//  simply as "N originals, M exported", and the photoshoot's Collages folder (diptychs, composites) is listed apart and
//  never matched or counted. A layered master (PSD) in Finals is ignored by matching.
//

import Foundation

/// Which finals have an original and which originals have a final, keyed as the two sides key their files.
struct FinalsMatching: Equatable {
    /// Each final with an original: the final's name, and the original's path in the RAW Workbench copy.
    var matched: [String: String] = [:]
    var finalsWithoutOriginal: [String] = []
    /// Every original of a photo with no final (a raw and its camera JPEG are one photo, both listed).
    var originalsWithoutFinal: [String] = []
    /// When these findings were last found to differ from the ones recorded.
    var updated: Date?

    var photosWithoutFinal: Int { Set(originalsWithoutFinal.map(Self.photo)).count }
    /// Alpha 62: the photos with a final; with `photosWithoutFinal`, every photo.
    var photosExported: Int { Set(matched.values.map(Self.photo)).count }

    /// Alpha 62: the keys "Not exported yet" shows: originals with no final; none on the Finals side (originals only).
    func notExported(_ side: PhotoshootSide) -> Set<String> { side == .originals ? Set(originalsWithoutFinal) : [] }

    /// DK3: Rejected originals are in no count ("N originals, M exported" and its Artemis twin).
    func withoutRejected(_ rejected: Set<String>) -> FinalsMatching {
        var counted = self
        counted.originalsWithoutFinal.removeAll(where: rejected.contains)
        return counted
    }

    /// One photo: its folder and stem, in any case, so a raw and its camera JPEG are the same.
    static func photo(_ key: String) -> String {
        let path = key as NSString
        return (path.deletingLastPathComponent + "/" + (path.lastPathComponent as NSString).deletingPathExtension).lowercased()
    }

    func sameFindings(_ other: FinalsMatching) -> Bool {
        (matched, finalsWithoutOriginal, originalsWithoutFinal) == (other.matched, other.finalsWithoutOriginal, other.originalsWithoutFinal)
    }

    /// Fix round (finding 2): with `recorded`, a final matched there keeps that match while its original is not in the
    /// RAW Workbench now (Clean Up moved it, so absence is no loss), and keeps the recorded original when it matches
    /// another file of the same photo; `kept` counts the first kind. Only new finals and new originals change the record.
    static func of(_ statuses: [String: FinalStatus], originals: [URL], workingCopy: URL, updated: Date,
                   keeping recorded: FinalsMatching? = nil) -> (matching: FinalsMatching, kept: Int) {
        var out = FinalsMatching(updated: updated)
        let present = Set(originals.map { Originals.key($0, in: workingCopy) })
        var kept = 0
        for (name, status) in statuses where !Collages.isLayeredMaster(name) {
            let found = status.original.map { Originals.key($0, in: workingCopy) }
            let before = recorded?.matched[name]
            if let found, let before, photo(found) == photo(before) {
                out.matched[name] = before
            } else if let found {
                out.matched[name] = found
            } else if let before, !present.contains(before) {
                out.matched[name] = before
                kept += 1
            } else {
                out.finalsWithoutOriginal.append(name)
            }
        }
        out.finalsWithoutOriginal.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        let covered = Set(out.matched.values.map(photo))
        out.originalsWithoutFinal = present.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.filter { !covered.contains(photo($0)) }
        return (out, kept)
    }

    private static let dates: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    var json: [String: Any] {
        ["matched": matched, "finalsWithoutOriginal": finalsWithoutOriginal, "originalsWithoutFinal": originalsWithoutFinal,
         "updated": updated.map(Self.dates.string) ?? NSNull()]
    }

    init(matched: [String: String] = [:], finalsWithoutOriginal: [String] = [], originalsWithoutFinal: [String] = [], updated: Date? = nil) {
        (self.matched, self.finalsWithoutOriginal, self.originalsWithoutFinal, self.updated) = (matched, finalsWithoutOriginal, originalsWithoutFinal, updated)
    }

    init(json j: [String: Any]) {
        self.init(matched: (j["matched"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String },
                  finalsWithoutOriginal: (j["finalsWithoutOriginal"] as? [Any] ?? []).compactMap { $0 as? String },
                  originalsWithoutFinal: (j["originalsWithoutFinal"] as? [Any] ?? []).compactMap { $0 as? String },
                  updated: (j["updated"] as? String).flatMap(Self.dates.date))
    }
}

extension FinalsRecord {
    /// Records the matching under `matching` by the same coordinated, atomic replace: every final's record and every key
    /// this version does not know, in the file and inside `matching`, are kept. Refused as every finals.json write is.
    static func writeMatching(_ matching: FinalsMatching, in folder: URL, finals: URL? = nil, photoshoot: String) throws {
        try JSONFile.write(url(in: folder, finals: finals), version: version) { old in
            var out = old
            if out["photoshoot"] == nil { out["photoshoot"] = photoshoot }
            if out["finals"] == nil { out["finals"] = [String: Any]() }
            out["matching"] = (old["matching"] as? [String: Any] ?? [:]).merging(matching.json) { $1 }
            return out
        }
    }
}

enum FinalsWatch {
    struct Seen: Equatable {
        var statuses: [String: FinalStatus] = [:]
        var matching: FinalsMatching?
        /// The matching is finals.json's, as last found, since the folders can't both be read now.
        var fromRecord = false
        /// Finals kept matched from the record although their original is not in the RAW Workbench now.
        var keptFromRecord = 0
        /// Alpha 62: the files in the photoshoot's Collages folder, by path there; nil when it has none.
        var collages: [String]?
        /// COL-M4: the collage recipes there, by name only, so a tile learns of a recipe that lands after its JPEG.
        var recipes: [String] = []
        /// Both, as the one thing the tiles follow.
        var collagesFolder: [[String]?] { [collages, recipes] }
    }

    static let interval: Duration = .seconds(2)

    /// Each final's status and the matching, off the main thread. Found afresh only when the Finals folder can be read
    /// and the RAW Workbench copy has originals in it (an emptied or unreachable one is not every final losing its
    /// original); else the recorded matching. With `record`, new findings are written to finals.json, but never a first
    /// one for a photoshoot with no finals.
    static func read(finalsFolder: URL, workingCopy: URL, shootFolder: URL, photoshoot: String, record: Bool, now: Date = .now) -> Seen {
        let contents = FinalsRecord.read(in: shootFolder, finals: finalsFolder)
        let (collages, recipes) = Collages.contents(in: shootFolder)
        let finalsListing = Originals.list(finalsFolder.path), originals = Originals.list(workingCopy.path).files
        let top = finalsFolder.standardizedFileURL.path
        let finals = finalsListing.files.filter { $0.deletingLastPathComponent().standardizedFileURL.path == top }
        let statuses = FinalsSync.statuses(finals: finals, originals: originals, workingCopy: workingCopy, records: contents.records,
                                           versions: FinalsSync.versionFinder(shootFolder: shootFolder, workingCopy: workingCopy))
        let finalsRead = switch finalsListing {
        case .files, .empty: true
        case .notRecorded, .unreachable: false
        }
        guard finalsRead, !originals.isEmpty else {
            return Seen(statuses: statuses, matching: contents.matching, fromRecord: contents.matching != nil, collages: collages, recipes: recipes)
        }
        let (found, kept) = FinalsMatching.of(statuses, originals: originals, workingCopy: workingCopy, updated: now, keeping: contents.matching)
        if let recorded = contents.matching, recorded.sameFindings(found) {
            return Seen(statuses: statuses, matching: recorded, keptFromRecord: kept, collages: collages, recipes: recipes)
        }
        // LT-PHOTOSHOOT-RENAME: never while the photoshoot is being renamed; the next look after it records it.
        if record, !contents.newer, contents.matching != nil || !finals.isEmpty, !ShootRename.isRenaming(id: photoshoot, folder: shootFolder) {
            // A cache of what the folders say: a refused write (unreadable, newer, downloading) loses nothing.
            try? FinalsRecord.writeMatching(found, in: shootFolder, finals: finalsFolder, photoshoot: photoshoot)
        }
        return Seen(statuses: statuses, matching: found, keptFromRecord: kept, collages: collages, recipes: recipes)
    }

    /// Fix round (finding 3): from a photoshoot record's paths. No Finals or RAW Workbench folder recorded is read as
    /// unreachable (the recorded matching, or none), never as a folder at an empty path.
    static func read(finalsPath: String, photoDumpPath: String, shootFolder: URL, photoshoot: String, record: Bool) -> Seen {
        guard !finalsPath.isEmpty, !photoDumpPath.isEmpty else {
            let recorded = FinalsRecord.read(in: shootFolder, finals: finalsPath.isEmpty ? nil : URL(fileURLWithPath: finalsPath, isDirectory: true)).matching
            let (collages, recipes) = Collages.contents(in: shootFolder)
            return Seen(matching: recorded, fromRecord: recorded != nil, collages: collages, recipes: recipes)
        }
        return read(finalsFolder: URL(fileURLWithPath: finalsPath, isDirectory: true), workingCopy: URL(fileURLWithPath: photoDumpPath, isDirectory: true),
                    shootFolder: shootFolder, photoshoot: photoshoot, record: record)
    }

    /// The watcher's look: each image the Finals side lists, by its key there, with its size and time; alpha 62: and,
    /// with `shootFolder`, each file in its Collages folder, recipes too (one more listing, no file opened).
    static func look(_ finalsFolder: URL, shootFolder: URL? = nil) -> [String: FileStamp] {
        var out: [String: FileStamp] = [:]
        for url in Originals.list(finalsFolder.path).files { out[Originals.key(url, in: finalsFolder)] = FileStamp.of(url) }
        if let shootFolder {
            let folder = Collages.folder(in: shootFolder)
            for url in Originals.list(folder.path, including: { Collages.isListed($0) || Collages.isRecipe($0) }).files { out[Collages.folderName + "/" + Originals.key(url, in: folder)] = FileStamp.of(url) }
            // 207-A: and the finals' record, so an export recording its finals refreshes the view and the counts.
            out[recordKey] = FileStamp.of(FinalsRecord.url(in: shootFolder, finals: finalsFolder))
        }
        return out
    }

    /// The look's key for finals.json; a key no file in a folder can have.
    static let recordKey = "\u{0}finals.json"

    /// 207-A: looks after which a folder still changing (a long export) is read anyway, so the view keeps up with it.
    static let longestWait = 4

    /// Says when to read again: once a look differs from the last one acted on and the look before it was the same, so a
    /// final still being written is waited on for one look. The first look is where it starts. 207-A: a folder that
    /// keeps changing (an export writing one final after another) is read anyway after `longestWait` looks.
    struct Settle {
        private var applied: [String: FileStamp]?
        private var last: [String: FileStamp]?
        private var waited = 0

        mutating func changed(_ look: [String: FileStamp]) -> Bool {
            defer { last = look }
            guard let applied else {
                self.applied = look
                return false
            }
            guard look != applied else { waited = 0; return false }
            guard look == last || waited >= FinalsWatch.longestWait else { waited += 1; return false }
            self.applied = look
            waited = 0
            return true
        }
    }
}

enum FinalsMatchWords {
    static let title = "Finals and originals"
    static let help = "Each final directly in the Finals folder is matched to its original in the RAW Workbench by name, in any case: the same name, or the raw's name inside the export's name (\"Nova Nights 5DM39758.jpeg\"). Collages are never matched or counted. While this photoshoot is open LightTable looks at the Finals and Collages folders every two seconds, and only ever reads them."
    static let unknown = "Not known yet: the Finals folder or the RAW Workbench can't be read."

    /// Alpha 62 (simplified): always three lines, so nothing below them moves: how many originals and how many of them
    /// are exported, how many finals could not be matched (empty when none), and the state.
    static func lines(_ m: FinalsMatching?, fromRecord: Bool, watched: Bool = true, kept: Int = 0) -> [String] {
        let status: String
        if m == nil {
            status = "Not known yet"
        } else if fromRecord {
            status = "As last found" + (m?.updated.map { ", \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "")
        } else {
            status = !watched ? "Not watched: archived" : kept > 0 ? "Watching; \(kept.formatted()) as last found" : "Watching the Finals folder"
        }
        guard let m else { return ["\u{2013} originals, \u{2013} exported", "", status] }
        let unmatched = m.finalsWithoutOriginal.count
        return ["\((m.photosExported + m.photosWithoutFinal).formatted()) originals, \(m.photosExported.formatted()) exported",
                unmatched == 0 ? "" : "\(unmatched.formatted()) final\(unmatched == 1 ? "" : "s") could not be matched to an original", status]
    }

    static func detail(original key: String, _ m: FinalsMatching) -> String {
        let photo = FinalsMatching.photo(key)
        guard let final = m.matched.filter({ FinalsMatching.photo($0.value) == photo }).keys.sorted().first else { return "Not exported yet" }
        return "Exported: \(final)"
    }

    static func detail(final name: String, _ m: FinalsMatching) -> String {
        if Collages.isLayeredMaster(name) { return "A layered master: not matched" }
        return m.matched[name].map { "Original: \($0)" } ?? "No original found"
    }
}

/// Alpha 62: the photoshoot's Collages folder, beside Finals in its own folder, for diptychs, composites and anything
/// else that is not one final of one original. New Photoshoot makes it empty; an existing photoshoot gets one when its
/// screen opens, under the guards of `ensure`. LightTable lists and shows it (CollagesDisplay.swift) and never matches
/// or counts it. Since COL-M2 (CollageMaker.swift) it writes only its own new collage files and their recipes there;
/// nothing else in it is ever written, moved, renamed or deleted.
enum Collages {
    static let folderName = "Collages"
    static let help = "Diptychs, composites and other files that are not one photo each. Shown as tiles, double-click to open one large: never matched to an original or counted. LightTable only adds its own new collages here and never changes anything else."

    static func folder(in shootFolder: URL) -> URL { shootFolder.appending(path: folderName, directoryHint: .isDirectory) }

    /// A layered master in Finals (a PSD) is not a final: matching leaves it out.
    static func isLayeredMaster(_ name: String) -> Bool { ["psd", "psb"].contains((name as NSString).pathExtension.lowercased()) }

    /// Every file but the gallery's own sidecar and its kept copies, and (COL-M2) a collage's recipe, which goes with
    /// its JPEG.
    static func isListed(_ url: URL) -> Bool {
        !url.lastPathComponent.hasPrefix(Gallery.sidecarName) && !url.lastPathComponent.hasSuffix(CollageFiles.recipeSuffix)
    }

    static func isRecipe(_ url: URL) -> Bool { url.lastPathComponent.hasSuffix(CollageFiles.recipeSuffix) }

    /// The folder's files (and one level down), by path there; nil when there is no Collages folder or it can't be read.
    static func list(in shootFolder: URL) -> [String]? { contents(in: shootFolder).files }

    /// `list`, and the recipes beside them, from one listing; no file is opened.
    static func contents(in shootFolder: URL) -> (files: [String]?, recipes: [String]) {
        let folder = folder(in: shootFolder)
        switch Originals.list(folder.path, including: { isListed($0) || isRecipe($0) }) {
        case let .files(_, files):
            let key = { (url: URL) in Originals.key(url, in: folder) }
            return (files.filter { !isRecipe($0) }.map(key), files.filter(isRecipe).map(key))
        case .empty: return ([], [])
        case .notRecorded, .unreachable: return (nil, [])
        }
    }

    /// Makes the empty folder, never over one there and never anything above it.
    static func make(in shootFolder: URL) throws {
        try FileManager.default.createDirectory(at: folder(in: shootFolder), withIntermediateDirectories: false)
    }

    /// For a photoshoot from before Collages: makes the empty folder beside Finals, only when the photoshoot's own folder
    /// is reachable and holds its photoshoot.json, nothing (a file, a link, a folder) is at that name, Finals is a real
    /// folder inside the photoshoot's folder (never the folder itself, as in a portfolio photoshoot) and the originals are
    /// not the photoshoot's folder either, and the photoshoot's originals are not relinked. Writes nothing else.
    /// Returns whether it made the folder.
    static func ensure(in shootFolder: URL, record: PhotoshootRecord) -> Bool {
        guard blocker(in: shootFolder, record: record) == nil else { return false }
        var info = stat()
        guard lstat(folder(in: shootFolder).path, &info) != 0, errno == ENOENT else { return false }
        return (try? make(in: shootFolder)) != nil
    }

    /// Why this photoshoot may have no Collages folder made or written to (ensure's guards); nil when it may.
    static func blocker(in shootFolder: URL, record: PhotoshootRecord) -> String? {
        if record.originalsRelinked { return "its originals were relinked" }
        guard PhotoshootPlan.isFolder(shootFolder),
              FileManager.default.fileExists(atPath: shootFolder.appending(path: PhotoshootRecord.fileName).path) else {
            return "its folder or its photoshoot.json can't be reached"
        }
        let own = shootFolder.standardizedFileURL.path
        let finals = URL(fileURLWithPath: record.finalsPath).standardizedFileURL
        guard !record.finalsPath.isEmpty, finals.path.hasPrefix(own + "/"), PhotoshootPlan.isFolder(finals) else {
            return "its Finals is not a real folder inside the photoshoot's folder"
        }
        if !record.photoDumpPath.isEmpty, URL(fileURLWithPath: record.photoDumpPath).standardizedFileURL.path == own {
            return "its originals are read from the photoshoot's own folder"
        }
        return nil
    }

    /// COL-M2: the Collages folder a collage may be written into: a real folder (never a link or a file of that name),
    /// made by `ensure` when there is none. Nil, with the reason, when the guards say no.
    static func writableFolder(in shootFolder: URL, record: PhotoshootRecord) -> Result<URL, CollageFiles.Refusal> {
        if let reason = blocker(in: shootFolder, record: record) { return .failure(.init(reason: reason)) }
        let folder = folder(in: shootFolder)
        var info = stat()
        if lstat(folder.path, &info) == 0 {
            return info.st_mode & S_IFMT == S_IFDIR ? .success(folder) : .failure(.init(reason: "something that is not a folder is called Collages there"))
        }
        return ensure(in: shootFolder, record: record) ? .success(folder) : .failure(.init(reason: "its Collages folder could not be made"))
    }
}

extension Library {
    /// When a photoshoot's screen opens: makes its Collages folder if it has none (Collages.ensure's rules). Off the main
    /// thread; never for an example or an archived photoshoot.
    func prepareCollagesFolder(_ shoot: Photoshoot) async {
        guard !shoot.isDemo, !isArchived(shoot) else { return }
        let (folder, record) = (shoot.folder, shoot.record)
        _ = await Task.detached(priority: .utility) { Collages.ensure(in: folder, record: record) }.value
    }
}
