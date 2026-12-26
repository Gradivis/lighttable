//
//  FinalsVersions.swift
//  LightTable
//
//  FV2 (finals-v2): a second round of finals for a photoshoot. Start V2 renames the photoshoot's `Finals` folder to
//  `V1 Finals` and makes an empty `V2 Finals` beside it, both directly in the photoshoot's folder; photoshoot.json's
//  `finalsPath` then names V2 Finals, so every export, Update finals, collage and new gallery uses V2. A photoshoot with
//  only `Finals` is unchanged. There is no V3. Nothing is ever deleted or overwritten: Start V2 refuses when anything is
//  in the way, and puts the folder back if it cannot finish.
//
//  Records follow the folders: finals.json stays with the finals it describes (Finals, then V1 Finals) and V2 Finals
//  keeps its own `finals-v2.json`, so a V2 final can never take over a V1 final's record or matching.
//

import Foundation

enum FinalsVersions {
    static let finals = "Finals"
    static let v1 = "V1 Finals"
    static let v2 = "V2 Finals"
    /// V2 Finals' own record of finals, beside finals.json.
    static let v2RecordsFileName = "finals-v2.json"

    /// A Finals folder's name as LightTable makes it: `Finals`, `V1 Finals` or `V2 Finals`, in any case.
    static func isFinalsFolderName(_ name: String) -> Bool {
        [finals, v1, v2].contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    static func isV2(_ finalsFolder: URL?) -> Bool {
        finalsFolder?.lastPathComponent.caseInsensitiveCompare(v2) == .orderedSame
    }

    /// The photoshoot's V1 Finals, when its finals folder is V2 Finals; nil for a photoshoot with only Finals.
    static func v1Folder(finalsPath: String) -> URL? {
        guard !finalsPath.isEmpty else { return nil }
        let finals = URL(fileURLWithPath: finalsPath, isDirectory: true)
        return isV2(finals) ? finals.deletingLastPathComponent().appending(path: v1, directoryHint: .isDirectory) : nil
    }

    static func isVersioned(_ record: PhotoshootRecord) -> Bool { v1Folder(finalsPath: record.finalsPath) != nil }

    /// The record file of the finals in `finalsFolder`: finals-v2.json for V2 Finals, else finals.json.
    static func recordsFileName(for finalsFolder: URL?) -> String { isV2(finalsFolder) ? v2RecordsFileName : FinalsRecord.fileName }

    /// Every Finals folder of the photoshoot, current first: `[V2, V1]`, or `[Finals]`.
    static func folders(of record: PhotoshootRecord) -> [URL] {
        guard !record.finalsPath.isEmpty else { return [] }
        let current = URL(fileURLWithPath: record.finalsPath, isDirectory: true)
        return [current] + [v1Folder(finalsPath: record.finalsPath)].compactMap { $0 }
    }
}

enum FinalsVersionWords {
    static let startV2 = "Start V2\u{2026}"
    static let startV2Help = "Keep the finals made so far as V1 and start a new round of finals (V2)"
    static let tabV1 = "V1"
    static let tabV2 = "V2"
    static func question(_ name: String) -> String {
        "Start V2 for \u{201C}\(name)\u{201D}? Its Finals folder is renamed V1 Finals and an empty V2 Finals is made beside it. "
            + "Nothing in it is moved, renamed or deleted. New finals and exports go to V2 Finals; V1 stays as it is, on its own tab."
    }
    static let done = "V2 started: the earlier finals are in V1 Finals, and new finals go to V2 Finals."
    static let example = "The examples can't start V2."
    static let already = "This photoshoot has started V2 already. There is no V3."
    static let notOwnFinals = "This photoshoot's Finals folder is not a folder named Finals directly in its own folder, so V2 can't be started here."
    static let noFinals = "This photoshoot's Finals folder isn't there, so nothing was done."
    static func inTheWay(_ name: String) -> String { "There is already something named \u{201C}\(name)\u{201D} in the photoshoot's folder, so nothing was done." }
    static let busy = "Something is still running on this photoshoot (an export, backup, import or clean-up). Try again when it has finished."
    static let record = "photoshoot.json can't be changed now (it is being downloaded, or is from a newer LightTable), so nothing was done."
    static func failed(_ why: String) -> String { "V2 couldn't be started (\(why)). Nothing was changed." }
    static func undoFailed(_ why: String) -> String {
        "V2 couldn't be started, and the Finals folder couldn't be put back by itself (\(why)). Its files are all in V1 Finals; rename it Finals in Finder."
    }
}

/// Start V2: checked, then done in three steps (rename, make, record), undone if a later step fails.
enum StartV2 {
    struct Plan: Equatable {
        var finals: URL
        var v1: URL
        var v2: URL
        var shootFolder: URL
    }

    /// The plan, or one sentence saying why not. Reads only.
    static func check(_ shoot: Photoshoot, probe: VolumeProbe = .live) -> Result<Plan, Refusal> {
        if shoot.isDemo { return .failure(Refusal(FinalsVersionWords.example)) }
        if FinalsVersions.isVersioned(shoot.record) { return .failure(Refusal(FinalsVersionWords.already)) }
        if let refusal = VolumeGuard(name: "Photoshoot", probe: probe, requireLocal: false).refusal(shoot.folder.path, recorded: nil) {
            return .failure(Refusal(refusal))
        }
        // Paths are kept as the record writes them (a standardised path would lose /private on a temporary folder).
        let finals = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        let folder = finals.deletingLastPathComponent()
        guard !shoot.record.finalsPath.isEmpty, finals.lastPathComponent == FinalsVersions.finals,
              folder.standardizedFileURL.path == shoot.folder.standardizedFileURL.path else {
            return .failure(Refusal(FinalsVersionWords.notOwnFinals))
        }
        guard isRealFolder(finals) else { return .failure(Refusal(FinalsVersionWords.noFinals)) }
        let v1 = folder.appending(path: FinalsVersions.v1, directoryHint: .isDirectory)
        let v2 = folder.appending(path: FinalsVersions.v2, directoryHint: .isDirectory)
        for taken in [v1, v2] where anythingAt(taken) {
            return .failure(Refusal(FinalsVersionWords.inTheWay(taken.lastPathComponent)))
        }
        let record = RecordStore.url(PhotoshootRecord.fileName, in: folder)
        if JSONFile.stillDownloading(record) { return .failure(Refusal(FinalsVersionWords.record)) }
        guard let json = JSONFile.read(record), JSONFile.refusal(json, name: PhotoshootRecord.fileName, current: PhotoshootRecord.currentVersion) == nil else {
            return .failure(Refusal(FinalsVersionWords.record))
        }
        return .success(Plan(finals: finals, v1: v1, v2: v2, shootFolder: folder))
    }

    struct Refusal: Error, Equatable {
        var words: String
        init(_ words: String) { self.words = words }
    }

    /// Renames Finals to V1 Finals (never over anything), makes V2 Finals (never over anything), then points
    /// photoshoot.json at V2 Finals and its Finals gallery links at V1 Finals. Nil when done, else one sentence.
    /// `rename` and `writeRecord` are seams for tests.
    static func apply(_ plan: Plan, rename: (String, String) -> Int32 = { renamex_np($0, $1, UInt32(RENAME_EXCL)) },
                      writeRecord: (Plan) throws -> Void = StartV2.writeRecord) -> String? {
        var moveError: NSError?
        var moved = false
        NSFileCoordinator().coordinate(writingItemAt: plan.finals, options: .forMoving, writingItemAt: plan.v1, options: .forReplacing,
                                       error: &moveError) { from, to in
            moved = rename(from.path, to.path) == 0
        }
        guard moved else { return FinalsVersionWords.failed(moveError?.localizedDescription ?? String(cString: strerror(errno))) }
        func putBack(_ why: String) -> String {
            // Only an empty folder this made is removed (rmdir never removes one with anything in it).
            rmdir(plan.v2.path)
            return rename(plan.v1.path, plan.finals.path) == 0 ? FinalsVersionWords.failed(why) : FinalsVersionWords.undoFailed(why)
        }
        do {
            try FileManager.default.createDirectory(at: plan.v2, withIntermediateDirectories: false)
        } catch {
            return rename(plan.v1.path, plan.finals.path) == 0 ? FinalsVersionWords.failed(error.localizedDescription)
                : FinalsVersionWords.undoFailed(error.localizedDescription)
        }
        do { try writeRecord(plan) } catch { return putBack(error.localizedDescription) }
        return nil
    }

    /// `finalsPath` names V2 Finals; each gallery link to `Finals` (and its sidecar) follows the folder to V1 Finals.
    /// Every other key is kept.
    static func writeRecord(_ plan: Plan) throws {
        try JSONFile.write(RecordStore.url(PhotoshootRecord.fileName, in: plan.shootFolder), version: PhotoshootRecord.currentVersion) { old in
            var out = old
            out["finalsPath"] = plan.v2.path
            if let links = old["galleries"] as? [[String: Any]] {
                out["galleries"] = links.map { link in
                    var link = link
                    if let folder = link["folder"] as? String { link["folder"] = movedToV1(folder) }
                    if let sidecar = link["sidecar"] as? String { link["sidecar"] = movedToV1(sidecar) }
                    return link
                }
            }
            return out
        }
    }

    /// A path relative to the photoshoot's folder, with a first component `Finals` read as `V1 Finals`.
    static func movedToV1(_ relative: String) -> String {
        if relative == FinalsVersions.finals { return FinalsVersions.v1 }
        let prefix = FinalsVersions.finals + "/"
        return relative.hasPrefix(prefix) ? FinalsVersions.v1 + "/" + relative.dropFirst(prefix.count) : relative
    }

    static func isRealFolder(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    static func anythingAt(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }
}
