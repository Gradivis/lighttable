//
//  MergeBack.swift
//  LightTable
//
//  Slice 2b (data safety): when the RAW Workbench is back, a photoshoot's temporary copy (TemporaryWorkingFolder.swift)
//  is merged into it by the ordinary ingest, with the copy's Originals folder as the source, as a card would be: every
//  file checksum-verified, nothing overwritten, what is already there skipped, and originals.json recorded. Only files
//  the plan calls pending are given to the ingest, so a same-named file with other bytes in the Workbench (a clash) is
//  never copied, not even beside it under a suffix; it is listed instead. The temporary copy is only ever read: it is
//  never moved, emptied or deleted by LightTable, and stays until the user removes it himself.
//

import Foundation

enum MergeBackWords {
    static let button = "Merge into the Workbench"
    static let merging = "Merging..."
    static let demo = "Not for the example photoshoot, so nothing was merged."
    static let relinked = "This photoshoot's originals are relinked and only ever read, so nothing was merged."
    static let away = "This photoshoot's RAW Workbench folder can't be written to now, so nothing was merged."
    static let noCopy = "This photoshoot has no temporary copy to merge, so nothing was done."
    static let busy = "Something else is running on this photoshoot (an import, a backup or a clean up), so nothing was merged; try again when it has finished."
    static let nothing = "Nothing in the temporary copy is waiting to go into the Workbench, so nothing was done."

    static func offer(_ count: Int) -> String {
        "Your temporary copy has \(count) \(count == 1 ? "photo" : "photos") not yet in the Workbench."
    }

    static func merged(_ place: String) -> String {
        "Everything in your temporary copy is in the Workbench. It is still in \(place); delete it yourself when you are happy."
    }

    /// Up to five names, then "and N more".
    static func clashes(_ names: [String]) -> String {
        let shown = names.prefix(5).joined(separator: ", ")
        let more = names.count > 5 ? " and \(names.count - 5) more" : ""
        return "Not copied, because the Workbench already has a different file with the same name: \(shown)\(more)."
    }
}

/// How a photoshoot's temporary copy stands against its RAW Workbench, decided read-only from the copy's originals.json
/// and the photoshoot's own (names and SHA-256), plus one lstat per Workbench row looked at. Nothing is hashed.
struct MergeBackPlan: Equatable, Sendable {
    /// Paths in the copy's Originals folder still to go into the Workbench.
    var pending: [String] = []
    /// Paths in the copy whose bytes are in the Workbench: a row of the same name (a suffixed `-2` copy included) and
    /// the same SHA-256, its file there at its recorded size, or deleted there on purpose with Batch delete.
    var merged: [String] = []
    /// Names in the copy that the Workbench has as other bytes (or that are not a safe path); never copied.
    var clashes: [String] = []

    /// Where the two indexes and the Workbench files are, taken on the main thread and read off it.
    struct Source: Sendable {
        let copy: URL
        let shootFolder: URL
        let workbench: URL
        let workingCopy: URL?
    }

    /// Nil while either originals.json can't be read (still downloading, damaged or newer): unknown is not merged.
    static func read(_ source: Source) -> MergeBackPlan? {
        guard let copy = OriginalsIndex.readChecked(in: source.copy),
              let bench = OriginalsIndex.readChecked(in: source.shootFolder, workingCopy: source.workingCopy) else { return nil }
        return of(copy: copy, workbench: bench) { fileSize(source.workbench.appending(path: $0)) }
    }

    static func of(copy: [String: OriginalEntry], workbench: [String: OriginalEntry], benchSize: (String) -> Int64?) -> MergeBackPlan {
        var byBase: [String: [OriginalEntry]] = [:]
        for row in workbench.values { byBase[Ingest.baseName(row.name), default: []].append(row) }
        var plan = MergeBackPlan()
        for row in copy.values.sorted(by: { $0.path < $1.path }) where row.removed == nil {
            guard isSafe(row.path) else {
                plan.clashes.append(row.name)
                continue
            }
            let kin = byBase[Ingest.baseName(row.name)] ?? []
            // Already in the Workbench: the same bytes under the same base name, there on disk at its size (or deleted on purpose).
            let isMerged = kin.contains { entry in
                guard entry.sha256 == row.sha256 else { return false }
                if entry.removed != nil { return true }
                return benchSize(entry.path) == entry.size
            }
            if isMerged {
                plan.merged.append(row.path)
                continue
            }
            // A clash: the same name with other bytes, or another file at this path.
            let sameNameOtherBytes = kin.contains { entry in
                entry.removed == nil && entry.name == row.name && entry.sha256 != row.sha256
            }
            var otherSizeAtPath = false
            if let onDisk = benchSize(row.path) { otherSizeAtPath = onDisk != row.size }
            if sameNameOtherBytes || otherSizeAtPath {
                plan.clashes.append(row.name)
            } else {
                plan.pending.append(row.path)
            }
        }
        return plan
    }

    /// A path from originals.json kept inside its folder: relative, with no `..`.
    static func isSafe(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.split(separator: "/").contains("..")
    }

    /// A regular file's size, without following a link; nil when there is none.
    static func fileSize(_ url: URL) -> Int64? {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return Int64(info.st_size)
    }
}

/// What the merge banner shows. The view is LightTable/Views/MergeBackBanner.swift; the decision lives here so the tests
/// can reach it. Derived from the data each time, so a clash list survives the job ending and a relaunch.
enum MergeBackState: Equatable {
    case hidden
    case offerMerge(Int)
    case merging
    case merged
    case clashes([String])

    static func of(connected: Bool, demo: Bool, relinked: Bool, hasCopy: Bool, merging: Bool, plan: MergeBackPlan?) -> MergeBackState {
        guard connected, !demo, !relinked, hasCopy else { return .hidden }
        if merging { return .merging }
        guard let plan else { return .hidden }
        if !plan.pending.isEmpty { return .offerMerge(plan.pending.count) }
        if !plan.clashes.isEmpty { return .clashes(plan.clashes) }
        return plan.merged.isEmpty ? .hidden : .merged
    }
}

extension Library {
    /// Where this photoshoot's merge plan is read from, or nil when it has no temporary copy recorded.
    func mergeBackSource(for shoot: Photoshoot) -> MergeBackPlan.Source? {
        let shoot = photoshoot(shoot.id) ?? shoot
        guard !shoot.isDemo, !shoot.record.photoDumpPath.isEmpty, let copy = temporaryShootFolder(for: shoot) else { return nil }
        return .init(copy: copy, shootFolder: shoot.folder, workbench: URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true),
                     workingCopy: OriginalsIndex.workingCopy(of: shoot))
    }

    /// Why the temporary copy can't be merged into the Workbench now, in one sentence, or nil.
    func mergeBackRefusal(_ shoot: Photoshoot) -> String? {
        let shoot = photoshoot(shoot.id) ?? shoot
        guard !shoot.isDemo else { return MergeBackWords.demo }
        guard !shoot.record.originalsRelinked else { return MergeBackWords.relinked }
        guard !shoot.record.photoDumpPath.isEmpty, !workbenchAway(shoot) else { return MergeBackWords.away }
        // With the Workbench connected the routing is the photoshoot itself, so the copy can't be the working copy.
        guard workingShoot(for: shoot).id == shoot.id else { return MergeBackWords.away }
        guard temporaryShootFolder(for: shoot) != nil, hasTemporaryCopy(for: shoot) else { return MergeBackWords.noCopy }
        guard !photoshootBusy(shoot.folder), !cleanupActive(for: shoot) else { return MergeBackWords.busy }
        return nil
    }

    /// Starts the ordinary ingest of the plan's pending files, from the copy's Originals into the Workbench. Nil when
    /// started (the job is `ingestJob(for:)`), else the one sentence why not. Clashes are never given to the ingest.
    @discardableResult
    func startMergeBack(_ shoot: Photoshoot, plan: MergeBackPlan, seams: IngestSeams = IngestSeams()) -> String? {
        let shoot = photoshoot(shoot.id) ?? shoot
        if let refusal = mergeBackRefusal(shoot) { return refusal }
        guard let source = mergeBackSource(for: shoot) else { return MergeBackWords.noCopy }
        let originals = source.copy.appending(path: "Originals", directoryHint: .isDirectory)
        let files = plan.pending.filter(MergeBackPlan.isSafe).map { originals.appending(path: $0) }
        guard !files.isEmpty else { return MergeBackWords.nothing }
        guard let job = startIngest(files, from: originals, into: shoot, seams: seams) else { return ingestRefusal ?? MergeBackWords.busy }
        return job.shoot.id == shoot.id ? nil : MergeBackWords.away
    }
}
