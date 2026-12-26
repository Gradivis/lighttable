//
//  FinalsExportRecord.swift
//  LightTable
//
//  LT-EXPORT-ROWS: the Export sheet writes finals into a
//  photoshoot's Finals folder too, and until now left no finals.json row, so a final's RAW and version could only be
//  guessed from its name. Each file a photoshoot's export makes into its Finals (the folder, or one level down) now gets
//  a row with source "export": the original, its version 2+, what made it (as Export to Finals records it, taken before
//  the render) and how (format, long edge, bit depth, quality). Update finals never makes such a final again; it only
//  says when one is out of date. The low-res PNG copy, print exports and gallery exports get no row. The backfill
//  (record_unrecorded_finals) records finals made before this, by FinalMeta's name match, writing only finals.json.
//

import Foundation
import LightTableKit

/// The photoshoot an export's rows go to: its folder, RAW Workbench, id and Finals folders (FinalsVersions.folders).
struct FinalsPlace: Equatable, Sendable {
    var shootFolder: URL
    var workingCopy: URL
    var photoshoot: String
    var finals: [URL]
}

enum FinalsExportRecord {
    /// A row for one file the sheet is about to make, read before the render (an edit made during it reads as newer):
    /// `exported` is when the line started, until `write` stamps the final.
    static func entry(original: URL, version: PhotoVersion?, workingCopy: URL, settings: ExportSettings, now: Date = .now) -> FinalRecord {
        var entry = FinalsRecord.entry(for: original, workingCopy: workingCopy, source: .export)
        if let version {
            entry.version = version.id
            entry.settingsHash = version.edit.settingsHash
        } else {
            entry.settingsHash = FinalsRecord.settingsHash(sidecar: LightCraft.sidecar(of: original))
        }
        entry.engineVersion = PreviewKey.engineVersion
        entry.engine = EmbeddedFinalExporter.finalsEngine
        entry.exported = now
        entry.format = settings.format.rawValue
        entry.longEdge = settings.longEdge
        entry.bitDepth = settings.bitDepth
        if settings.format == .jpeg || settings.format == .jxl { entry.quality = settings.quality }
        return entry
    }

    /// Whether `folder` is one of the Finals folders or inside one.
    static func isInside(_ folder: URL, _ finals: [URL]) -> Bool {
        let path = folder.standardizedFileURL.path
        return finals.contains { let top = $0.standardizedFileURL.path; return path == top || path.hasPrefix(top + "/") }
    }

    /// The Finals folder a file is in and its key there, as the Finals folder keys it (the name, or `Sub/name` one level
    /// down); nil outside Finals, deeper down, and in the low-res copies' or Collages' folders.
    static func key(_ file: URL, in finals: [URL]) -> (folder: URL, name: String)? {
        let parent = file.deletingLastPathComponent().standardizedFileURL
        for folder in finals {
            let top = folder.standardizedFileURL
            if parent.path == top.path { return (folder, file.lastPathComponent) }
            if parent.deletingLastPathComponent().path == top.path {
                guard ![lowResFolderName, Collages.folderName].contains(parent.lastPathComponent) else { return nil }
                return (folder, parent.lastPathComponent + "/" + file.lastPathComponent)
            }
        }
        return nil
    }

    /// ExportSheetModel.lowResFolderName, here so this file needs no main actor.
    static let lowResFolderName = "Low-res PNG"

    /// Timestamps on some drives are kept to the second or two, so "made after the line started" allows this much.
    static let clockSlack: TimeInterval = 2

    /// Records each made file that is in a Finals folder, stamped as it is now: one coordinated write per records file
    /// (finals.json, finals-v2.json). A file is recorded only when it is there and was written after its line started,
    /// and no numbered copy of it was made then too (the name was taken during the render, so the export went under
    /// the next one): that one is named in a note instead. Never touches a final; a refused write is a note.
    static func write(made: [URL: FinalRecord], place: FinalsPlace, now: Date = .now) -> [ExportSummary.Item] {
        var byFolder: [URL: [String: FinalRecord]] = [:]
        var notes: [ExportSummary.Item] = []
        let paths = Set(made.keys.map(\.standardizedFileURL.path))
        for (file, started) in made.sorted(by: { $0.key.path < $1.key.path }) {
            guard let found = key(file, in: place.finals) else { continue }
            let since = started.exported.timeIntervalSince1970 - clockSlack
            guard let stamp = FileStamp.of(file), stamp.modified >= since, !numberedCopy(of: file, since: since, except: paths) else {
                notes.append(.init(name: file.lastPathComponent, words: Words.notRecorded))
                continue
            }
            var row = started
            (row.finalStamp, row.exported) = (stamp, now)
            byFolder[found.folder, default: [:]][found.name] = row
        }
        for (folder, rows) in byFolder.sorted(by: { $0.key.path < $1.key.path }) {
            do {
                try FinalsRecord.write(rows, in: place.shootFolder, finals: folder, photoshoot: place.photoshoot)
            } catch {
                notes.append(.init(name: FinalsVersions.recordsFileName(for: folder), words: Words.notWritten(rows.count, error.localizedDescription)))
            }
        }
        return notes
    }

    /// Whether `<stem>-2` to `<stem>-20` beside the file was written since then (one this run made on purpose, two photos
    /// of one name in a batch, is not).
    private static func numberedCopy(of file: URL, since: Double, except made: Set<String>) -> Bool {
        let stem = file.deletingPathExtension().lastPathComponent, ext = file.pathExtension
        return (2...20).contains { number in
            let copy = file.deletingLastPathComponent().appending(path: "\(stem)-\(number)" + (ext.isEmpty ? "" : "." + ext))
            return !made.contains(copy.standardizedFileURL.path) && (FileStamp.of(copy)?.modified ?? 0) >= since
        }
    }

    enum Words {
        static let notRecorded = "its name was taken while it was made, so the export went under another name and finals.json does not record it"
        static func notWritten(_ count: Int, _ why: String) -> String {
            "\(count == 1 ? "1 final was" : "\(count) finals were") exported, but couldn't be recorded (\(why))"
        }
    }

    // MARK: The backfill (record_unrecorded_finals)

    struct Backfill: Equatable {
        struct Item: Equatable {
            /// The Finals folder it is in, and its key there.
            var folder: URL
            var name: String
            /// Its RAW, by its key in the RAW Workbench, and its version 2+ (nil for main).
            var original: String
            var version: String?
        }

        var items: [Item] = []
        /// Finals with no row that no RAW was found for, by name.
        var unresolved: [String] = []
        /// Finals folders whose records file can't be written now, said once each.
        var refused: [String] = []
    }

    /// Every final in the photoshoot's Finals folders with no row (each folder's own records file), its RAW and version
    /// found as FinalMeta finds them (the finals watcher's matching, else the name; the version by its export name).
    /// The low-res copies are not finals. Only reads.
    static func backfillPlan(record: PhotoshootRecord, shoot: URL) -> Backfill {
        var plan = Backfill()
        let byName = FinalNameMatch(shoot: shoot, workingCopy: record.photoDumpPath)
        for folder in FinalsVersions.folders(of: record) {
            let contents = FinalsRecord.read(in: shoot, finals: folder)
            guard !contents.newer else {
                plan.refused.append(Words.refused(FinalsVersions.recordsFileName(for: folder)))
                continue
            }
            for url in FinalsCaptions.finals(in: [folder]) {
                let name = Originals.key(url, in: folder)
                guard contents.records[name] == nil, !name.hasPrefix(lowResFolderName + "/") else { continue }
                guard let original = contents.matching?.matched[name] ?? byName.original(of: name, in: folder) else {
                    plan.unresolved.append(name)
                    continue
                }
                plan.items.append(Backfill.Item(folder: folder, name: name, original: original, version: byName.version(of: name, original: original)))
            }
        }
        plan.items.sort { ($0.folder.path, $0.name) < ($1.folder.path, $1.name) }
        plan.unresolved.sort()
        return plan
    }

    /// Writes the plan's rows (source export, `adopted` now, no hash, so judged by time and never made again), one
    /// coordinated write per records file; a final that gained a row or went since the plan is left out. Writes only
    /// finals.json and finals-v2.json, never a final. Answers what couldn't be written.
    static func backfill(_ plan: Backfill, record: PhotoshootRecord, shoot: URL, now: Date = .now) -> [String] {
        guard !record.photoDumpPath.isEmpty else { return [Words.noWorkbench] }
        let workingCopy = URL(fileURLWithPath: record.photoDumpPath, isDirectory: true)
        var problems: [String] = []
        for (folder, items) in Dictionary(grouping: plan.items, by: \.folder).sorted(by: { $0.key.path < $1.key.path }) {
            let recorded = FinalsRecord.read(in: shoot, finals: folder).records
            var rows: [String: FinalRecord] = [:]
            for item in items where recorded[item.name] == nil {
                guard let stamp = FileStamp.of(folder.appending(path: item.name)) else { continue }
                var row = FinalsRecord.entry(for: workingCopy.appending(path: item.original), workingCopy: workingCopy, source: .export)
                (row.finalStamp, row.exported, row.adopted, row.version) = (stamp, Date(timeIntervalSince1970: stamp.modified), now, item.version)
                rows[item.name] = row
            }
            guard !rows.isEmpty else { continue }
            do {
                try FinalsRecord.write(rows, in: shoot, finals: folder, photoshoot: record.id)
            } catch {
                problems.append("\(FinalsVersions.recordsFileName(for: folder)): \(error.localizedDescription)")
            }
        }
        return problems
    }
}

extension FinalsExportRecord.Words {
    static func refused(_ file: String) -> String { "\(file) can't be changed now (it is being downloaded, or is from a newer LightTable), so its finals were left out" }
    static let noWorkbench = "This photoshoot has no RAW Workbench, so nothing was recorded."
}
