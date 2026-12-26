//
//  Picks.swift
//  LightTable
//
//  Alpha 35: a photoshoot's own screen and the first stage of picks (docs/PHOTOSHOOT.md).
//  The originals shown are the image files directly in the one folder photoshoot.json records for them (the working
//  copy New Photoshoot made); nothing else is listed or read. Picks are kept in picks.json beside photoshoot.json,
//  one entry per stage, keyed by file name: stage 1 is "Selected for editing" (from the originals); a later stage
//  picks finals from the edited results. Picking never copies, moves or renames a file. Also Galleries' sort.
//

import Foundation
import UniformTypeIdentifiers

/// HIDDEN-AUDIT: what a walk over photos, finals, originals, videos or their backup copies leaves out: dot-named entries
/// only (OS junk such as `.DS_Store` and `._x`, `.icloud` placeholders, LightTable's own partial and temporary files).
/// Never `.skipsHiddenFiles`: that also drops files and folders carrying the Finder hidden flag (UF_HIDDEN), which some
/// exports set on real finals. The flag is never read or changed.
enum DotNamed {
    static func matches(_ url: URL) -> Bool { url.lastPathComponent.hasPrefix(".") }

    /// The entries `walk` hands out that are not dot-named, never going into a dot-named folder. The caller may still
    /// call `skipDescendants()` on `walk` for the entry it was just given.
    static func visible(_ walk: FileManager.DirectoryEnumerator) -> AnyIterator<URL> {
        AnyIterator {
            while let url = walk.nextObject() as? URL {
                guard matches(url) else { return url }
                // Only for a folder: after a file it skips the rest of that file's folder.
                if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { walk.skipDescendants() }
            }
            return nil
        }
    }
}

/// What is in a photoshoot's Originals folder, read from that one folder and never below it.
enum Originals {
    enum Listing: Equatable {
        /// The record names no folder for the originals.
        case notRecorded
        /// The folder is recorded but cannot be reached now (a drive not mounted, a folder not downloaded yet).
        case unreachable(URL)
        case empty(URL)
        case files(URL, [URL])

        var files: [URL] { if case let .files(_, files) = self { files } else { [] } }

        /// A plain sentence for every state but `files`: none of them is a fault (Organising first).
        var message: String? { message(for: .originals) }

        func message(for side: PhotoshootSide) -> String? {
            let finals = side == .finals
            return switch self {
            case .notRecorded: finals ? "This photoshoot names no Finals folder." : "This photoshoot names no folder for its originals."
            case let .unreachable(folder): "The \(side == .originals ? "Originals" : "Finals") folder can't be reached right now; its drive may be offline: \(PhotoshootPlan.shown(folder)). Nothing in this photoshoot's records has changed."
            case let .empty(folder): "No \(side.title.lowercased()) in \(PhotoshootPlan.shown(folder)) yet."
            case .files: nil
            }
        }
    }

    /// Any image, camera raw files included; video and everything else are left out.
    static func isImage(_ url: URL) -> Bool {
        !LightCraft.isSuperDenoiseDerived(url) && UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false
    }

    /// Combined pass C: camera formats with no system type (Canon CRM, Blackmagic BRAW, MXF, AVCHD's MTS and M2TS),
    /// and the common ones, whatever the system says of them.
    static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "mxf", "mts", "m2ts", "avi", "crm", "braw", "mpg"]

    /// Combined pass C: a video clip. Ingested and backed up as an opaque original (copied, checked, indexed), never
    /// shown in the grid, previewed, picked or matched with finals.
    static func isVideo(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if videoExtensions.contains(ext) { return true }
        guard let type = UTType(filenameExtension: ext), !type.conforms(to: .image) else { return false }
        return type.conforms(to: .movie) || type.conforms(to: .audiovisualContent) && !type.conforms(to: .audio)
    }

    /// What Add from a Card or Folder offers: photos and video clips.
    static func isIngestible(_ url: URL) -> Bool { isImage(url) || isVideo(url) }

    /// The image files in the folder and, since alpha 36, in the folders directly inside it (ingest's capture-date
    /// folders); nothing deeper, nothing dot-named. Sorted by their path in the folder. Alpha 62: `including` other files
    /// too (the Finals folder's extra files), from the same one read of the folder. REJ-3: `skipRejected`, only for a
    /// photoshoot's Originals side, passes over its Rejected folder; every other caller lists it as before.
    static func list(_ path: String, including: (URL) -> Bool = isImage, skipRejected: Bool = false) -> Listing {
        guard !path.isEmpty else { return .notRecorded }
        let folder = URL(fileURLWithPath: path)
        func entries(_ url: URL) -> [URL]? {
            (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey]))?
                .filter { !DotNamed.matches($0) }
        }
        func isFile(_ url: URL) -> Bool { (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
        guard PhotoshootPlan.isFolder(folder), let top = entries(folder) else { return .unreachable(folder) }
        // Alpha 52: the Lightroom catalog's folder in the RAW Workbench is never a capture-date folder. REJ-3: nor is
        // Originals' Rejected. HE1: nor Historical Edits, which sits inside a finals folder recorded as the photoshoot's own.
        let below = top.filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && $0.lastPathComponent != LightroomCatalogue.folderName
                && $0.lastPathComponent != HistoricalEdits.folderName
                && !(skipRejected && Rejects.isFolder($0.lastPathComponent))
        }
            .flatMap { entries($0) ?? [] }
        // SPEED-LIST: each file keyed once, not twice for every comparison.
        let files = (top + below)
            .filter { including($0) && isFile($0) }
            .map { (url: $0, key: key($0, in: folder) as NSString) }
            .sorted { $0.key.localizedStandardCompare($1.key as String) == .orderedAscending }
            .map(\.url)
        return files.isEmpty ? .empty(folder) : .files(folder, files)
    }

    /// An original's name in picks.json and originals.json: its path in the Originals folder (`2026-11-15/IMG_0142.CR3`),
    /// which for a file directly in it is its file name, as alpha 35 wrote it.
    static func key(_ url: URL, in folder: URL) -> String { Ingest.relative(url, in: folder) }

    /// What a tile draws: the original's preview when there is one, else the original itself.
    static func shown(_ url: URL, in folder: URL, previews: [String: URL]) -> URL { previews[key(url, in: folder)] ?? url }
}

/// Alpha 39: the photoshoot screen's switch. Originals are the working copy, picked for editing; Finals are the
/// photoshoot's own Finals folder, picked as finals. Both are listed the same way (the folder and one level down).
enum PhotoshootSide: String, CaseIterable, Hashable {
    case originals, finals

    /// DK3: the Finals side is called Edits on screen; its folder, stored keys and picks.json stage keep the name Finals.
    var title: String { self == .originals ? "Originals" : "Edits" }
    var stage: PickStage { self == .originals ? .editing : .finals }

    func listing(of record: PhotoshootRecord) -> Originals.Listing { Originals.list(stage.folder(of: record), skipRejected: self == .originals) }
}

/// The originals grid's filter: every original, those selected for editing, (alpha 37) the Rejected ones, or
/// (alpha 62, replacing alpha 61's "Without a final") those not exported yet, which is for originals only.
enum OriginalsFilter: String, CaseIterable, Hashable {
    case all, picked, keepers, flagged, notExported, decideLater

    /// DK3: the tab row each side offers. Not exported yet keeps its code for a later button by
    /// Import from SD; Selected for editing is offered on neither side (Culled Photoshoot is the picks and 3 to 5 star view).
    /// BATCH4: every file in Finals is final, so the Finals side no longer offers Final Selection
    /// (`.picked` keeps its code); a remembered Final Selection falls back to All through `onSwitch`.
    static func tabs(_ side: PhotoshootSide) -> [OriginalsFilter] {
        side == .originals ? [.all, .keepers, .decideLater, .flagged] : [.all]
    }

    /// DK3: a filter the side does not offer (a switch of side, a resumed place) falls back to the side's first tab.
    static func onSwitch(_ filter: OriginalsFilter, to side: PhotoshootSide) -> OriginalsFilter {
        tabs(side).contains(filter) ? filter : .all
    }

    var label: String {
        switch self {
        case .all: "Originals"
        case .picked: "Selected for editing"
        case .keepers: Keepers.filterLabel
        case .flagged: PhotoshootPicks.rejectedLabel
        case .notExported: "Not exported yet"
        case .decideLater: DecisionMode.decideLater
        }
    }

    /// The Rejected filter carries its count; All and the picked filter are named for the side on screen.
    func label(flagged: Int, stage: PickStage = .editing) -> String {
        switch self {
        case .all: stage == .finals ? "All Edits" : label
        case .picked: stage == .finals ? "Final Selection" : stage.label
        case .flagged: "\(label) (\(flagged))"
        case .keepers, .notExported, .decideLater: label
        }
    }

    /// `notExported`: the originals with no final (`FinalsMatching.notExported`).
    /// Decision mode: `ratings` are the side's Quality stars and `picked` the P marks, for the Culled Photoshoot
    /// (`Keepers.isCulled`: picks or 3 stars and above; nothing is exported by it) and Decide Later (1 and 2 stars, not culled).
    /// REJ-2: every filter but Rejected leaves the Rejected originals (`flags`) out; Rejected shows only them.
    func apply(_ files: [URL], in folder: URL, picks: Set<String>, flags: Set<String> = [], notExported: Set<String> = [],
               ratings: [String: Int] = [:], picked: Set<String> = []) -> [URL] {
        let files = Rejects.visible(files, in: folder, rejected: flags, filter: self)
        let culled = { (key: String) in Keepers.isCulled(stars: ratings[key] ?? 0, picked: picked.contains(key), rejected: flags.contains(key)) }
        return switch self {
        case .all: files
        case .picked: files.filter { picks.contains(Originals.key($0, in: folder)) }
        case .keepers: files.filter { culled(Originals.key($0, in: folder)) }
        case .flagged: files
        case .notExported: files.filter { notExported.contains(Originals.key($0, in: folder)) }
        case .decideLater: files.filter { url in
            let key = Originals.key(url, in: folder)
            return DecisionMode.decideLaterStars.contains(ratings[key] ?? 0) && !culled(key)
        }
        }
    }

    /// Picks whose file is not in the folder now: kept in picks.json and shown as missing, never dropped.
    static func missing(_ files: [URL], in folder: URL, picks: Set<String>) -> [String] {
        picks.subtracting(files.map { Originals.key($0, in: folder) }).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Counts only picks whose file is in the folder now, and says how many are missing. REJ-2: `files` leave out the
    /// Rejected originals (`rejected`), and a Rejected pick is neither counted nor missing.
    static func count(_ files: [URL], in folder: URL, picks: Set<String>, rejected: Set<String> = [], stage: PickStage = .editing) -> String {
        let picks = picks.subtracting(rejected)
        let gone = missing(files, in: folder, picks: picks).count
        return "\(picked.apply(files, in: folder, picks: picks).count) of \(files.count) \(stage.label.lowercased())" + (gone > 0 ? " · \(gone) missing" : "")
    }

    /// BATCH2: on the Finals side every file in the Finals folder is final (it was exported there),
    /// so the count is of the files, not of picks.
    static func exportedCount(_ files: [URL]) -> String { "\(files.count) exported as finals" }

    /// Alpha 39: the missing tiles a filter shows. All shows only files that are there; a missing pick shows under the
    /// picked filter and a missing flag under the flagged one.
    static func missingShown(_ filter: OriginalsFilter, _ files: [URL], in folder: URL, picks: Set<String>, flags: Set<String>) -> [String] {
        switch filter {
        case .all, .keepers, .decideLater, .notExported: []
        case .picked: missing(files, in: folder, picks: picks)
        case .flagged: missing(files, in: folder, picks: flags)
        }
    }

    /// What P and U act on: the highlighted originals, or with none highlighted the one under the pointer.
    static func targets(highlighted: Set<URL>, pointer: URL?) -> Set<URL> {
        highlighted.isEmpty ? Set([pointer].compactMap { $0 }) : highlighted
    }
}

/// REJ-2: Rejected originals (`flags.deletion`) leave every list but the Rejected filter at once, so
/// they are never previewed, prefetched or counted there.
enum Rejects {
    /// The files `filter` may list: under Rejected only the Rejected ones, under every other filter all but them.
    static func visible(_ files: [URL], in folder: URL, rejected: Set<String>, filter: OriginalsFilter) -> [URL] {
        let only = filter == .flagged
        guard !rejected.isEmpty else { return only ? [] : files }
        return files.filter { rejected.contains(Originals.key($0, in: folder)) == only }
    }

    /// REJ-3: the folder directly inside the Originals folder that Rejected originals may be kept in. The photoshoot's
    /// Originals listing (`PhotoshootSide.listing`) never scans it, and Ingest never makes a capture-date folder of it.
    static let folderName = "Rejected"

    static func isFolder(_ name: String) -> Bool { name.caseInsensitiveCompare(folderName) == .orderedSame }

    /// REJ-3: the file for `key` (its path in the Originals folder, which stays its name in picks.json): there, else in
    /// the Rejected folder at the same path; nil when it is in neither.
    static func resolve(_ key: String, in originalsFolder: URL) -> URL? {
        [originalsFolder, originalsFolder.appending(path: folderName, directoryHint: .isDirectory)]
            .map { $0.appending(path: key) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

/// FILTER1: a click on a filmstrip tile, by its modifiers.
enum StripClick: Equatable {
    case plain, command, range, addRange

    static func resolve(command: Bool, shift: Bool) -> StripClick {
        switch (command, shift) {
        case (false, false): .plain
        case (true, false): .command
        case (false, true): .range
        case (true, true): .addRange
        }
    }
}

/// Alpha 41: the one selection on a photoshoot's screen, the files checked on the side shown. Every action applies to
/// exactly these. It is independent of the filter and sort (a hidden file stays checked) and of picks and flags, which
/// are data shown as marks; the screen drops it on switching Originals | Finals and on leaving the photoshoot.
struct CheckedSet: Equatable {
    private(set) var files: Set<URL> = []
    /// The last file clicked, checked or not: where a ⇧-click range starts and what the info panel describes.
    private(set) var last: URL?

    var count: Int { files.count }
    var isEmpty: Bool { files.isEmpty }
    func contains(_ url: URL) -> Bool { files.contains(url) }

    /// A click checks or unchecks one file; a ⇧-click checks every file shown from the last one clicked to this one.
    mutating func click(_ url: URL, extending: Bool, shown: [URL]) {
        if extending, let last, let from = shown.firstIndex(of: last), let to = shown.firstIndex(of: url) {
            files.formUnion(shown[min(from, to)...max(from, to)])
        } else if files.contains(url) {
            files.remove(url)
        } else {
            files.insert(url)
        }
        last = url
    }

    /// FILTER1, the edit screen's filmstrip: Finder's click model over the photos the strip shows (`shown`, in strip order).
    /// The anchor is `last`. A plain click (and an arrow) leaves nothing checked and moves the anchor; ⌘ toggles one photo
    /// (a first ⌘ keeps the anchor photo in); ⇧ checks the range from the anchor to the photo, instead of what was checked;
    /// ⌘⇧ adds that range to what is checked. ⇧ and ⌘⇧ leave the anchor where it was. With no anchor in the strip the photo
    /// on screen (`current`) is the anchor.
    mutating func stripClick(_ click: StripClick, on url: URL, shown: [URL], current: URL) {
        let anchor = last.flatMap { shown.contains($0) ? $0 : nil } ?? current
        switch click {
        case .plain:
            files = []
            last = url
        case .command:
            if files.isEmpty { files.insert(anchor) }
            if files.contains(url) { files.remove(url) } else { files.insert(url) }
            last = url
        case .range, .addRange:
            guard let from = shown.firstIndex(of: anchor), let to = shown.firstIndex(of: url) else { return }
            let range = Set(shown[min(from, to)...max(from, to)])
            files = click == .addRange ? files.union(range) : range
            last = anchor
        }
    }

    /// ⌘A and Select All: checks every file shown, leaving checked any the filter hides.
    mutating func checkAll(_ shown: [URL]) { files.formUnion(shown) }

    mutating func clear() {
        files = []
        last = nil
    }

    /// After the folder is listed again: files that have gone are no longer checked.
    mutating func keep(_ present: [URL]) {
        files.formIntersection(present)
        if let last, !present.contains(last) { self.last = nil }
    }

    func hidden(shown: [URL]) -> Int { files.subtracting(shown).count }

    /// P, U and X: the checked files, or with none checked the one under the pointer (alpha 36).
    func targets(pointer: URL?) -> Set<URL> { OriginalsFilter.targets(highlighted: files, pointer: pointer) }

    /// A right-click: every checked file when the one clicked is checked, else that one alone (alpha 37).
    func menuTargets(_ clicked: URL) -> Set<URL> { files.contains(clicked) ? files : [clicked] }

    /// What the action bar's buttons act on: the checked photos, else the highlighted one (`highlighted`: one is shown).
    static func summary(count: Int, hidden: Int, highlighted: Bool = false) -> String {
        guard count > 0 else { return highlighted ? "The highlighted photo" : "No photo highlighted" }
        return "\(count) checked" + (hidden > 0 ? " · \(hidden) hidden by the filter" : "")
    }
}

/// Alpha 41: what the action bar, a tile's right-click menu and the P, U and X keys do to the checked files.
enum CheckedAction: CaseIterable {
    case pick, unpick, flag, unflag

    static let finalsCannotFlag = "Rejecting is for originals only."

    /// BATCH2: the four actions are not offered in the Finals view (a file there is final by being
    /// there). BATCH4: nor by the P, U and X keys or the right-click menu there, and the bar's buttons leave no gap.
    static func offered(on side: PhotoshootSide) -> Bool { side == .originals }

    static func offeredInBar(on side: PhotoshootSide) -> Bool { offered(on: side) }

    /// One word per slot on both sides, so switching Originals | Finals changes the words and never the layout.
    func label(_ side: PhotoshootSide) -> String {
        let finals = side == .finals
        return switch self {
        case .pick: finals ? "Select as Final" : "Select for Editing"
        case .unpick: finals ? "Deselect as Final" : "Remove from Editing"
        case .flag: "Reject"
        case .unflag: "Un-reject"
        }
    }

    /// Review fix 2.1: a failed save, said by what the mark now is, as picks.json holds it. A failed set leaves the
    /// files without the mark; a failed clear leaves it on, which for a deletion flag means the next Batch Delete lists them.
    /// Review fix 3.1: `changing` is how many of the `count` files the action would have changed (nil when the picks
    /// were not read yet, which gives neutral words); only those are spoken of, the rest being as picks.json holds them.
    /// Alpha 54 (review 2c): `pending`, other changes still waiting to be written, so the file may not be what is shown.
    func unsaved(_ error: Error, count: Int, changing: Int?, side: PhotoshootSide, pending: Bool = false) -> String {
        let head = "Couldn't save \(label(side)): \(error.localizedDescription)."
        let waiting = " Other changes may still be waiting to be saved."
        guard let changing, changing > 0 else { return head + (pending ? " Not saved." + waiting : " The marks shown are what picks.json holds.") }
        let mark = switch self {
        case .pick, .unpick: side == .finals ? "selected as final" : "selected for editing"
        case .flag, .unflag: "rejected"
        }
        let state = [.pick, .flag].contains(self) ? "not \(mark)" : "still \(mark)"
        if changing == count { return head + " \(count == 1 ? "It is" : "They are") \(state)." }
        let some = " Of the \(count), the \(changing) that would have changed \(changing == 1 ? "is" : "are") \(state)"
        return head + some + (pending ? "." + waiting : "; the other marks are as picks.json holds them.")
    }

    /// `checked`: the buttons act on checked photos; false, on the highlighted one (the action bar with nothing checked).
    func help(count: Int, side: PhotoshootSide, checked: Bool = true) -> String {
        let finals = side == .finals
        if finals, [.flag, .unflag].contains(self) { return Self.finalsCannotFlag }
        let files = checked ? "\(count) checked \(finals ? "final" : "original")\(count == 1 ? "" : "s")"
            : "highlighted \(finals ? "final" : "original")"
        return switch self {
        case .pick: finals ? "Select the \(files) as final (P)" : "Select the \(files) for editing (P), raising any under 3 stars to 3 stars"
        case .unpick: finals ? "Take the \(files) out of the selection as final (U)"
            : "Remove the \(files) from the selection for editing and Final Selection (U); one with 3 to 5 stars goes down to 2 stars"
        case .flag: "Reject the \(files): they go in the next Batch delete run (X). Nothing is moved until that run is confirmed."
        case .unflag: "Un-reject the \(files): take them out of the next Batch delete run"
        }
    }

    /// Whether it would change anything for these files; never with none, and flags never on the Finals side.
    /// 212-P1: `picked` (the originals' P mark, Final Selection) counts for Unpick, which takes it off too.
    func applies(to names: Set<String>, side: PhotoshootSide, picks: Set<String>, flags: Set<String>, picked: Set<String> = []) -> Bool {
        guard !names.isEmpty else { return false }
        let originals = side == .originals
        return switch self {
        case .pick: !names.isSubset(of: picks)
        case .unpick: !names.isDisjoint(with: originals ? picks.union(picked) : picks)
        case .flag: originals && !names.isSubset(of: flags)
        case .unflag: originals && !names.isDisjoint(with: flags)
        }
    }

    /// Decision mode: X rejects the files, or un-rejects them when every one is Rejected already.
    static func flagToggle(_ names: Set<String>, flags: Set<String>) -> CheckedAction {
        !names.isEmpty && names.isSubset(of: flags) ? .unflag : .flag
    }

    struct FinalsCannotBeFlagged: LocalizedError {
        var errorDescription: String? { CheckedAction.finalsCannotFlag }
    }
}

extension Library {
    /// Alpha 41: the one way the photoshoot's screen changes picks and flags: an action on exactly `names`, written to
    /// picks.json beside photoshoot.json (an example's only in memory). No photo file is touched. Alpha 53: the marks
    /// change at once; the task ends when picks.json is written, throwing what a failed or refused write threw. A failure
    /// is also kept as the photoshoot's `picksProblem` until dismissed (review fix 4).
    @discardableResult
    func apply(_ action: CheckedAction, to names: Set<String>, side: PhotoshootSide, in shoot: Photoshoot) -> Task<Void, Error> {
        if let refused = refusedPicksWrite(action.label(side), in: shoot) { return refused }
        // Only the files whose mark this would change are spoken of; nil (picks not read yet) gives neutral words.
        // 212-P1: on the Originals, Unpick takes the P mark (Final Selection) off as well, so it is never left on for good.
        let finalPicked = action == .unpick && side == .originals ? names.intersection(picks(.picked, of: shoot)) : []
        let current = action == .pick || action == .unpick ? picks(side.stage, of: shoot) : flags(of: shoot)
        let changing = action == .pick || action == .flag ? names.subtracting(current) : names.intersection(current).union(finalPicked)
        let changed = picksReady(shoot) ? changing.count : nil
        let notice = { (error: Error, pending: Bool) in action.unsaved(error, count: names.count, changing: changed, side: side, pending: pending) }
        switch action {
        case .pick, .unpick:
            let restar = side == .originals && picksReady(shoot)
                ? PickRating.changes(changing, picked: action == .pick, ratings: ratings(.originals, of: shoot), rejected: flags(of: shoot)) : [:]
            var pick = queuePicked(names, action == .pick, stage: side.stage, in: shoot, notice: notice)
            if !finalPicked.isEmpty {
                pick = queuePicked(finalPicked, false, stage: .picked, in: shoot, notice: notice, taste: false,
                                   following: LeadWrite(task: pick, notice: notice))
            }
            guard !restar.isEmpty else { return pick }
            // PICK3: the stars through the one rating path, after the pick, never selecting by SCAN1. They follow the pick, and
            // the task ends when every write has, so the notice left is about the pick when it failed.
            let lead = LeadWrite(task: pick, notice: notice)
            let stars = Dictionary(grouping: restar, by: \.value).map { stars, group in
                mark(Set(group.map(\.key)), .rating(stars), side: .originals, in: shoot, selectRated: false, exclusive: false, following: lead)
            }
            return Task {
                var results: [Result<Void, Error>] = []
                for task in stars { results.append(await task.result) }
                for result in results { try result.get() }
            }
        case .flag, .unflag:
            guard side == .originals else { return Task { throw CheckedAction.FinalsCannotBeFlagged() } }
            return queueFlagged(names, action == .flag, in: shoot, notice: notice)
        }
    }

    /// Review fix 3.1: with picks.json unreadable nothing is written, and the notice says exactly that. Nil when it reads.
    func refusedPicksWrite(_ what: String, in shoot: Photoshoot) -> Task<Void, Error>? {
        guard picksReadProblem(of: shoot) != nil else { return nil }
        // Alpha 54: evicted by iCloud says so (one stat, only when an action is made on unreadable picks).
        let url = RecordStore.url(PhotoshootPicks.fileName, in: shoot.folder)
        if JSONFile.isEvicted(url) {
            let error = JSONFile.StillDownloading(name: PhotoshootPicks.fileName)
            noteUnsaved("Couldn't save \(what): \(error.localizedDescription).", for: shoot)
            return Task { throw error }
        }
        noteUnsaved("Couldn't save \(what): this photoshoot's picks.json can't be read, so nothing was changed.", for: shoot)
        return Task { throw JSONFile.Unreadable(name: PhotoshootPicks.fileName) }
    }
}

/// A stage of picks, each its own key in picks.json. Stage 1 chooses from the originals what is worth editing; stage 2
/// (alpha 39) chooses from the edited results in Finals which are finals, the files galleries can be made from. `picked`
/// (DK2): originals picked for final selection with P in decision mode, kept on the original whether or not a final exists.
enum PickStage: String, CaseIterable {
    case editing, finals, picked

    var label: String {
        switch self {
        case .editing: "Selected for editing"
        case .finals: "Selected as final"
        case .picked: "Picked for final selection"
        }
    }

    /// Alpha 41: the tile's neutral mark for a file in the stage (never a circle, which is the checked state's).
    var mark: String {
        switch self {
        case .editing: "pencil"
        case .finals: "star.fill"
        case .picked: "hand.thumbsup"
        }
    }

    /// The folder the stage's names are paths in: the working copy, or the Finals folder.
    func folder(of record: PhotoshootRecord) -> String {
        switch self {
        case .editing, .picked: record.photoDumpPath
        case .finals: record.finalsPath
        }
    }
}

/// picks.json, beside a photoshoot's photoshoot.json (which names no photo, so picks do not go in it):
/// `{"version": 1, "photoshoot": <id>, "stages": {"editing": {"label", "folder", "files": {<file name>: {"selected": <ISO 8601>}}, "updated"}}}`.
struct PhotoshootPicks: Equatable {
    static let fileName = "picks.json"
    static let version = 1

    /// Per stage, each picked file's name and when it was picked.
    var stages: [PickStage: [String: Date]] = [:]
    /// Alpha 37: originals flagged for deletion, by the same keys, and when each was flagged. Independent of the stages
    /// (an original can be both picked and flagged); kept under `flags.deletion` beside `stages`.
    var flagged: [String: Date] = [:]
    static let deletionFlag = "deletion"
    /// Stored as `flags.deletion.label` in picks.json, unchanged since alpha 37; never shown (REJ-1: shown as `rejectedLabel`).
    static let deletionLabel = "Flagged for deletion"
    /// REJ-1: the flag for deletion is called Rejected wherever it is shown.
    static let rejectedLabel = "Rejected"
    /// Alpha 57: star ratings (1 to 5; none is absent) and content flags, per side, by the same keys (PhotoMarks.swift).
    var ratings: [PhotoshootSide: [String: Int]] = [:]
    var content: [PhotoshootSide: [String: Set<String>]] = [:]
    /// ED1: the Preset last applied to each photo, by the same keys (PhotoMarks.swift).
    var presets: [PhotoshootSide: [String: LastPreset]] = [:]
    /// SP2: each photo's print layer, by the same keys (PrintLayer.swift); unreadable ones are absent here and kept in the file.
    var prints: [PhotoshootSide: [String: PrintLayer]] = [:]
    /// Slice C1a: the Finals side's webshop blocks and channel lists, by the same keys (Webshop.swift).
    var webshop: [String: Webshop] = [:]
    var channels: [String: [ChannelRecord]] = [:]
    /// SCAN1: one-off sweeps already run on this photoshoot, by name (`sweeps` in picks.json: name -> when). It lives in the
    /// photoshoot's own folder, so it goes wherever the photoshoot does (iCloud, a reinstall) and a sweep never repeats.
    var sweeps: Set<String> = []
    static let ratedSweep = "ratedForEditing"
    /// Decision mode: the original (by key) on screen when decision mode last moved on or was left, for resuming there
    /// (`decisionMode.originals.last` in picks.json). Never a mark: nothing is counted or filtered by it.
    var decisionLast: String?
    static let decisionKey = "decisionMode"

    func names(_ stage: PickStage) -> Set<String> { Set(stages[stage].map { Array($0.keys) } ?? []) }

    private static let dates: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// Alpha 53: the tests' hold on a read or write in flight, to prove a refresh landing late never loses a pick.
    enum Phase { case read, write }
    nonisolated(unsafe) static var gate: ((Phase, URL) -> Void)?

    /// Empty when picks.json can't be read; `readChecked` says which.
    static func read(in folder: URL) -> PhotoshootPicks { readChecked(in: folder) ?? PhotoshootPicks() }

    /// Review fix 3 (alpha 53): nil when picks.json is there but can't be read (not JSON, not readable, an iCloud copy
    /// not downloaded, a coordinator error), never "no picks". A missing or blank file is a photoshoot with none yet.
    static func readChecked(in folder: URL) -> PhotoshootPicks? {
        var json: [String: Any]?
        var error: NSError?
        var unreadable = false
        let url = RecordStore.url(fileName, in: folder)
        FileReads.note(url)
        // Alpha 54 review A: evicted (dataless, or the old placeholder): not ready, asked for, tried again on refresh.
        if JSONFile.stillDownloading(url) {
            gate?(.read, folder)
            return nil
        }
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { url in
            json = JSONFile.read(url)
            if json == nil { unreadable = FileManager.default.fileExists(atPath: url.path) && !JSONFile.isBlank(url) }
        }
        defer { gate?(.read, folder) }
        // Alpha 55: a stray `.picks.json.icloud` beside no file is not an eviction (JSONFile.isEvicted said so above).
        if json == nil, error != nil { unreadable = unreadable || FileManager.default.fileExists(atPath: url.path) }
        if unreadable { return nil }
        var picks = PhotoshootPicks()
        let stages = json?["stages"] as? [String: Any] ?? [:]
        for stage in PickStage.allCases {
            guard let files = (stages[stage.rawValue] as? [String: Any])?["files"] as? [String: Any] else { continue }
            picks.stages[stage] = files.reduce(into: [:]) { out, entry in
                out[entry.key] = ((entry.value as? [String: Any])?["selected"] as? String).flatMap(dates.date) ?? .distantPast
            }
        }
        let flags = ((json?["flags"] as? [String: Any])?[deletionFlag] as? [String: Any])?["files"] as? [String: Any] ?? [:]
        picks.flagged = flags.reduce(into: [:]) { out, entry in
            out[entry.key] = ((entry.value as? [String: Any])?["flagged"] as? String).flatMap(dates.date) ?? .distantPast
        }
        picks.readMarks(json)
        picks.sweeps = Set((json?["sweeps"] as? [String: Any])?.keys.map { $0 } ?? [])
        picks.decisionLast = ((json?[decisionKey] as? [String: Any])?[PhotoshootSide.originals.rawValue] as? [String: Any])?["last"] as? String
        return picks
    }

    /// Decision mode: records where it is in the Originals, by coordinated replace, keeping every other key (inside
    /// `decisionMode` too) as it is. A `decisionMode` or side of another shape (another tool's) is never replaced.
    static func setDecisionPosition(_ key: String, in folder: URL, photoshoot: String, now: Date = .now) throws -> PhotoshootPicks? {
        gate?(.write, folder)
        try JSONFile.write(RecordStore.url(fileName, in: folder), version: version) { old in
            var out = old
            guard var mode = old[decisionKey].map({ $0 as? [String: Any] }) ?? [:],
                  var side = mode[PhotoshootSide.originals.rawValue].map({ $0 as? [String: Any] }) ?? [:] else {
                throw JSONFile.Unreadable(name: fileName)
            }
            side["last"] = key
            side["updated"] = dates.string(from: now)
            mode[PhotoshootSide.originals.rawValue] = side
            out[decisionKey] = mode
            out["version"] = 1
            out["photoshoot"] = photoshoot
            return out
        }
        return readChecked(in: folder)
    }

    /// SCAN1: records that sweep `name` has run, by coordinated replace, keeping everything else as it is.
    static func markSwept(_ name: String, in folder: URL, photoshoot: String, now: Date = .now) throws -> PhotoshootPicks? {
        gate?(.write, folder)
        try JSONFile.write(RecordStore.url(fileName, in: folder), version: version) { old in
            var out = old
            var sweeps = old["sweeps"] as? [String: Any] ?? [:]
            if sweeps[name] == nil { sweeps[name] = dates.string(from: now) }
            out["sweeps"] = sweeps
            out["version"] = 1
            out["photoshoot"] = photoshoot
            return out
        }
        return readChecked(in: folder)
    }

    /// Flags or unflags `names` for deletion by coordinated replace, leaving the stages, other kinds of flag and keys it
    /// does not know as they are. Touches no photo file. A file flagged again keeps the time it was first flagged.
    static func flag(_ names: Set<String>, flagged: Bool, in folder: URL, photoshoot: String, originals: String,
                     now: Date = .now) throws -> PhotoshootPicks? {
        gate?(.write, folder)
        try JSONFile.write(RecordStore.url(fileName, in: folder), version: version) { old in
            var out = old
            var flags = old["flags"] as? [String: Any] ?? [:]
            var entry = flags[deletionFlag] as? [String: Any] ?? [:]
            var files = entry["files"] as? [String: Any] ?? [:]
            for name in names {
                if flagged {
                    if files[name] == nil { files[name] = ["flagged": dates.string(from: now)] }
                } else {
                    files[name] = nil
                }
            }
            entry["label"] = deletionLabel
            entry["folder"] = originals
            entry["files"] = files
            entry["updated"] = dates.string(from: now)
            flags[deletionFlag] = entry
            out["version"] = 1
            out["photoshoot"] = photoshoot
            out["flags"] = flags
            return out
        }
        return readChecked(in: folder)
    }

    /// Picks or unpicks `names` in one stage by coordinated replace, leaving other stages and keys it does not know as
    /// they are. A file picked again keeps the time it was first picked.
    static func set(_ names: Set<String>, picked: Bool, stage: PickStage, in folder: URL, photoshoot: String, originals: String,
                    now: Date = .now, sweep: String? = nil) throws -> PhotoshootPicks? {
        gate?(.write, folder)
        try JSONFile.write(RecordStore.url(fileName, in: folder), version: version) { old in
            var out = old
            var stages = old["stages"] as? [String: Any] ?? [:]
            var entry = stages[stage.rawValue] as? [String: Any] ?? [:]
            var files = entry["files"] as? [String: Any] ?? [:]
            for name in names {
                if picked {
                    if files[name] == nil { files[name] = ["selected": dates.string(from: now)] }
                } else {
                    files[name] = nil
                }
            }
            entry["label"] = stage.label
            entry["folder"] = originals
            entry["files"] = files
            entry["updated"] = dates.string(from: now)
            stages[stage.rawValue] = entry
            out["version"] = 1
            out["photoshoot"] = photoshoot
            out["stages"] = stages
            // SCAN1: a sweep's selection and its record are one write.
            if let sweep {
                var sweeps = old["sweeps"] as? [String: Any] ?? [:]
                if sweeps[sweep] == nil { sweeps[sweep] = dates.string(from: now) }
                out["sweeps"] = sweeps
            }
            return out
        }
        return readChecked(in: folder)
    }
}

/// How Galleries orders its cards.
enum GallerySort: String, CaseIterable, Hashable {
    case name, date, client, photos

    /// Date, newest first, until another is chosen; the choice is remembered (alpha 36).
    static let initial: GallerySort = .date
    static let defaultsKey = "gallerySort"

    var label: String {
        switch self {
        case .name: "Name"
        case .date: "Date"
        case .client: "Client"
        case .photos: "Photo count"
        }
    }

    func sorted(_ galleries: [Gallery]) -> [Gallery] {
        func byName(_ a: Gallery, _ b: Gallery) -> Bool { a.name.localizedStandardCompare(b.name) == .orderedAscending }
        return galleries.sorted { a, b in
            switch self {
            case .name: return byName(a, b)
            case .date:
                let (x, y) = (a.created ?? .distantPast, b.created ?? .distantPast)
                return x == y ? byName(a, b) : x > y
            case .client:
                switch (a.client?.name, b.client?.name) {
                case let (x?, y?) where x.localizedStandardCompare(y) != .orderedSame: return x.localizedStandardCompare(y) == .orderedAscending
                case (_?, nil): return true
                case (nil, _?): return false
                default: return byName(a, b)
                }
            case .photos: return a.photos.count == b.photos.count ? byName(a, b) : a.photos.count > b.photos.count
            }
        }
    }
}

extension Gallery {
    /// When the gallery was first written (`created` in gallery.json), else its folder's creation date. Read only.
    var created: Date? {
        (sidecarValue("created") as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
            ?? (try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate)
    }
}

extension HomeFilter {
    /// Gallery cards name their persona only when every persona's are shown together.
    var showsPersonaOnCards: Bool { persona == .all }
}
