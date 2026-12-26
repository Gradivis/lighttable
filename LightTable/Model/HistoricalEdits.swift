//
//  HistoricalEdits.swift
//  LightTable
//
//  HE1: a photoshoot's Historical Edits folder, beside Finals, for old finals the user keeps but
//  no longer counts as current. Being outside Finals, nothing that reads Finals (the grid, matching, galleries and
//  delivery, Analyse Finals, Update finals) sees them. They stay searchable from what is already known of them, and
//  their licences resolve as before: a final's licence key is its original's sha256, found by the final's name.
//  Files move in or out only by the user's own action, one picked file at a time set, never on their own.
//

import Foundation
import LightTableKit

enum HistoricalEdits {
    static let folderName = "Historical Edits"
    static let help = "Old finals kept for reference: searchable, their licences kept, but not current finals, never analysed, delivered or exported."

    static func folder(in shootFolder: URL) -> URL { shootFolder.appending(path: folderName, directoryHint: .isDirectory) }

    /// The image files in the folder and one level down, as Finals is listed; none when there is no folder.
    static func list(in shootFolder: URL) -> [URL] { Originals.list(folder(in: shootFolder).path).files }

    /// A listed file and its path in the folder (the same path it had, or would have, in Finals).
    struct Item: Hashable, Sendable {
        var url: URL
        var key: String
    }

    static func items(in shootFolder: URL) -> [Item] {
        list(in: shootFolder).map { Item(url: $0, key: Originals.key($0, in: folder(in: shootFolder))) }
    }

    /// Each historical file's original, by its name, exactly as a final's is found in Finals (finals.json's record of
    /// it, else the same name or stem in the RAW Workbench). Keyed by the file's path in the folder.
    static func originals(in shootFolder: URL, workingCopy: URL) -> [String: URL] {
        let folder = folder(in: shootFolder), files = list(in: shootFolder)
        let records = FinalsRecord.allRecords(in: shootFolder)
        let originals = Originals.list(workingCopy.path).files
        var out: [String: URL] = [:]
        for group in Dictionary(grouping: files, by: { $0.deletingLastPathComponent().standardizedFileURL }).values {
            let statuses = FinalsSync.statuses(finals: group, originals: originals, workingCopy: workingCopy, records: records)
            for file in group {
                if let original = statuses[file.lastPathComponent]?.original {
                    out[Originals.key(file, in: folder)] = original
                }
            }
        }
        return out
    }

    /// The photo a historical file is for licences: its original's hash when that is found, else its path alone.
    static func licencePhoto(_ file: URL, shootFolder: URL, workingCopy: URL) -> LicencePhoto {
        let original = originals(in: shootFolder, workingCopy: workingCopy)[Originals.key(file, in: folder(in: shootFolder))]
        return LicencePhoto.identify(file, original: original, workingCopy: workingCopy, shootFolder: shootFolder)
    }

    // MARK: - Moving, only when the user asks

    struct Refusal: LocalizedError, Equatable {
        let reason: String
        var errorDescription: String? { reason }
    }

    /// "Move to Historical Edits": the picked finals, each at the same path inside Historical Edits, with its sidecar.
    @discardableResult
    static func retire(_ finals: [URL], finalsFolder: URL, shootFolder: URL) throws -> [URL] {
        guard hasPlace(finalsFolder: finalsFolder, shootFolder: shootFolder) else {
            throw Refusal(reason: "Nothing was moved: this photoshoot's Finals folder is not inside its own folder, so there is no Historical Edits beside it.")
        }
        let historical = folder(in: shootFolder).standardizedFileURL.path + "/"
        if let already = finals.first(where: { $0.standardizedFileURL.path.hasPrefix(historical) }) {
            throw Refusal(reason: "Nothing was moved: \(already.lastPathComponent) is already in \(folderName).")
        }
        return try move(finals, from: finalsFolder, to: folder(in: shootFolder), into: folderName)
    }

    /// Historical Edits is always the photoshoot folder's own, where every reader looks. Finals is either a folder in it
    /// or, for older photoshoots whose record names the photoshoot folder itself as the finals folder (finals listed
    /// from it and one level down, so in its Finals subfolder), that folder; Finals listings skip Historical Edits.
    static func hasPlace(finalsFolder: URL, shootFolder: URL) -> Bool {
        func path(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
        let shoot = path(shootFolder)
        return path(finalsFolder) == shoot || path(finalsFolder.deletingLastPathComponent()) == shoot
    }

    /// "Move Back to Finals": the picked historical files, each back at the same path inside Finals, with its sidecar.
    @discardableResult
    static func restore(_ files: [URL], finalsFolder: URL, shootFolder: URL) throws -> [URL] {
        try move(files, from: folder(in: shootFolder), to: finalsFolder, into: "Finals")
    }

    /// Every file (and its sidecar, when no file staying behind shares it) renamed into `to` at the same path, never
    /// over anything: any name taken there refuses the whole move before a file is touched, and a rename failing midway
    /// (a name taken meanwhile) puts back the ones already moved. Nothing is copied, written or deleted.
    static func move(_ files: [URL], from: URL, to: URL, into name: String) throws -> [URL] {
        let fm = FileManager.default
        let source = from.standardizedFileURL
        let picked = Set(files.map(\.standardizedFileURL))
        guard !picked.isEmpty else { return [] }
        var pairs: [(from: URL, to: URL)] = []
        for file in picked.sorted(by: { $0.path < $1.path }) {
            let key = Originals.key(file, in: source)
            guard file.path.hasPrefix(source.path + "/"), fm.fileExists(atPath: file.path) else {
                throw Refusal(reason: "Nothing was moved: \(file.lastPathComponent) is not in \(source.lastPathComponent) now.")
            }
            pairs.append((file, to.appending(path: key)))
            guard let sidecar = SidecarReader.sidecar(of: file)?.standardizedFileURL else { continue }
            let neighbours = (try? fm.contentsOfDirectory(at: file.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? []
            if let other = neighbours.map(\.standardizedFileURL).first(where: {
                $0 != sidecar && !picked.contains($0) && SidecarReader.sidecar(of: $0)?.standardizedFileURL == sidecar
            }) {
                throw Refusal(reason: "Nothing was moved: \(file.lastPathComponent) shares its sidecar with \(other.lastPathComponent), which is staying. Move both, or neither.")
            }
            if !pairs.contains(where: { $0.from == sidecar }) {
                pairs.append((sidecar, to.appending(path: Originals.key(sidecar, in: source))))
            }
        }
        var info = stat()
        let clashes = pairs.filter { lstat($0.to.path, &info) == 0 }.map(\.to.lastPathComponent)
        guard clashes.isEmpty else {
            throw Refusal(reason: "Nothing was moved: \(name) already has \(clashes.joined(separator: ", ")). Rename or move \(clashes.count == 1 ? "it" : "them") first.")
        }
        try makeFolder(to)
        var done: [(from: URL, to: URL)] = []
        for pair in pairs {
            let parent = pair.to.deletingLastPathComponent()
            if parent.standardizedFileURL != to.standardizedFileURL {
                try makeFolder(parent)
            }
            guard renamex_np(pair.from.path, pair.to.path, UInt32(RENAME_EXCL)) == 0 else {
                let reason = String(cString: strerror(errno))
                let stuck = done.reversed().filter { renamex_np($0.to.path, $0.from.path, UInt32(RENAME_EXCL)) != 0 }.map(\.to.path)
                throw Refusal(reason: "\(pair.from.lastPathComponent) couldn't be moved (\(reason)). "
                    + (stuck.isEmpty ? "Every file is where it was." : "These could not be put back and are now at: \(stuck.joined(separator: ", "))."))
            }
            done.append(pair)
        }
        return pairs.map(\.to)
    }

    /// One folder level; a folder already there is fine, anything else there is refused by the system.
    private static func makeFolder(_ url: URL) throws {
        var folder: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &folder), folder.boolValue { return }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    }
}


/// HE1's words. FIN2: "Move to Historical Edits" and "Move back to Finals" are the agreed wording.
enum HistoricalEditsWords {
    static let menuItem = "Move to Historical Edits"
    static let move = "Move"
    static let moveBack = "Move back to Finals"
    static let notMoved = "Nothing was moved"
    static let empty = "Nothing in Historical Edits. Old finals moved here stay searchable and keep their licences, but are not current finals."
    static let explanation = "They stay searchable and keep their licences, but are no longer current finals: not analysed, delivered or exported. Their sidecars go with them; Move back to Finals puts them back. Nothing is replaced: if a name is taken, nothing moves."
    static let help = "Move the checked finals (or the highlighted one) to Historical Edits, after one question"

    static func question(_ count: Int) -> String { "Move \(count == 1 ? "this final" : "\(count) finals") to Historical Edits?" }

    /// FIN2: The user marks finals only where he sees them, so the actions exist only in the Finals view.
    static func offered(on side: PhotoshootSide) -> Bool { side == .finals }

    /// The files the question asks about: the ones there now, in path order.
    static func targets(_ files: some Sequence<URL>, missing: some Sequence<URL>) -> [URL] {
        let gone = Set(missing)
        return files.filter { !gone.contains($0) }.sorted { $0.path < $1.path }
    }
}

extension Library {
    /// HE1: where a historical file is (its photoshoot), for the search's click; nil when no photoshoot holds it.
    func photoshoot(holdingHistorical url: URL) -> Photoshoot? {
        let path = Self.pathKey(url)
        return photoshoots.first { path.hasPrefix(Self.pathKey(HistoricalEdits.folder(in: $0.folder)) + "/") }
    }
}
