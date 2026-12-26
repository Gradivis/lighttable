//
//  EditPresetRemove.swift
//  LightTableKit
//
//  LRPRESET-REMOVE (2026-12-18): deleting Presets, one or a whole family, from the Presets folder. Nothing is ever
//  removed outright: a file whose every preset goes is moved to the Trash whole; a file that keeps some of its presets
//  has its untouched bytes put in the Trash first (as "<name> (before deleting Presets).lcpreset") and is then written
//  without them through one coordinated replace, as EditPresetRename does. Every file is read and checked before any
//  is moved or written, so a file changed since the listing leaves everything as it was. Built-in presets (the files
//  the app was shipped with) are never in a plan. The iCloud copy follows by itself: RecordMirror sets aside the
//  copy of a file gone from the Presets folder and copies a rewritten one again; it never copies back the other way.
//

import Foundation

public enum EditPresetRemove {
    public enum Target: Equatable, Sendable {
        /// One preset, by id.
        case preset(String)
        /// A family by its whole group name; a parent ("Lightroom") takes every family nested under it too.
        case family(String)
    }

    public struct Plan: Equatable, Sendable {
        /// What was asked, as asked.
        public var targets: [Target]
        /// The presets that go, in listing order.
        public var presets: [EditPreset]
        /// Built-in presets the targets named, which stay.
        public var keptBuiltIn: Int

        public init(targets: [Target], presets: [EditPreset], keptBuiltIn: Int) {
            self.targets = targets
            self.presets = presets
            self.keptBuiltIn = keptBuiltIn
        }
    }

    public struct Outcome: Equatable, Sendable {
        /// Files moved to the Trash whole.
        public var trashed: [URL] = []
        /// Files written without some of their presets (their earlier bytes in the Trash).
        public var rewritten: [URL] = []
        public var removed = 0
    }

    public enum Failure: Error, Equatable, Sendable {
        /// The file no longer holds the preset as listed (changed or removed since): nothing was moved or written.
        case changedSince(String)
        /// The file is still in iCloud, not on this Mac yet: its download was asked for, nothing was moved or written.
        case notDownloaded(String)
        case cannotWrite(String)
    }

    public static let backupSuffix = " (before deleting Presets)"

    /// The Mac's own Trash.
    @Sendable public static func moveToTrash(_ url: URL) throws {
        #if os(macOS)
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        #else
        throw Failure.cannotWrite(url.lastPathComponent)
        #endif
    }

    public static func matches(_ group: String, family: String) -> Bool {
        group == family || group.hasPrefix(family + "/")
    }

    /// The presets `targets` name in `listing`, built-in ones left out. Nil when nothing would go.
    public static func plan(_ targets: [Target], listing: EditPresetListing, builtIn: Set<String>) -> Plan? {
        let named = listing.presets.filter { preset in
            targets.contains { target in
                switch target {
                case let .preset(id): preset.id == id
                case let .family(name): matches(preset.group, family: name)
                }
            }
        }
        let going = named.filter { !builtIn.contains($0.file.lastPathComponent) }
        guard !going.isEmpty else { return nil }
        return Plan(targets: targets, presets: going, keptBuiltIn: named.count - going.count)
    }

    /// Moves to `trash` (the Trash; tests pass a folder) and rewrites as the plan says.
    @discardableResult
    public static func remove(_ plan: Plan, trash: (URL) throws -> Void) throws -> Outcome {
        var files: [URL: Set<String>] = [:]
        for preset in plan.presets { files[preset.file, default: []].insert(preset.id) }
        let order = files.keys.sorted { $0.path < $1.path }

        var rewrites: [URL: Data] = [:]
        for file in order {
            try requireDownloaded(file)
            if let kept = try without(files[file]!, data: read(file), file: file) { rewrites[file] = kept }
        }

        var outcome = Outcome()
        for file in order {
            if let kept = rewrites[file] {
                try trashCopy(of: file, trash: trash)
                try replace(file, ids: files[file]!, expected: kept)
                outcome.rewritten.append(file)
            } else {
                do { try trash(file) } catch { throw Failure.cannotWrite("\(file.lastPathComponent): \(error.localizedDescription)") }
                outcome.trashed.append(file)
            }
            outcome.removed += files[file]!.count
        }
        return outcome
    }

    private static func requireDownloaded(_ file: URL) throws {
        let status = try? file.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus
        guard let status, status != .current else { return }
        try? FileManager.default.startDownloadingUbiquitousItem(at: file)
        throw Failure.notDownloaded(file.lastPathComponent)
    }

    private static func read(_ file: URL) throws -> Data {
        do { return try Data(contentsOf: file) } catch { throw Failure.changedSince(file.lastPathComponent) }
    }

    /// The file's bytes without the presets `ids`, its JSON shape kept; nil when nothing in it is left (the whole file
    /// goes). Throws when the file no longer holds every one of them.
    private static func without(_ ids: Set<String>, data: Data, file: URL) throws -> Data? {
        guard let json = try? JSONSerialization.jsonObject(with: data),
              case let .success(before, _) = EditPresetLibrary.parse(data, file: file),
              ids.isSubset(of: Set(before.map(\.id))) else { throw Failure.changedSince(file.lastPathComponent) }
        func keep(_ entries: [Any]) -> [Any] {
            entries.filter { ($0 as? [String: Any]).flatMap { $0["id"] as? String }.map { !ids.contains($0) } ?? true }
        }
        let result: Any
        let left: Int
        if var object = json as? [String: Any], let list = object["presets"] as? [Any] {
            object["presets"] = keep(list)
            left = keep(list).count
            result = object
        } else if let list = json as? [Any] {
            result = keep(list)
            left = keep(list).count
        } else {
            return nil
        }
        guard left > 0 else { return nil }
        let out: Data
        do { out = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) } catch {
            throw Failure.cannotWrite(error.localizedDescription)
        }
        guard case let .success(after, _) = EditPresetLibrary.parse(out, file: file),
              Set(after.map(\.id)) == Set(before.map(\.id)).subtracting(ids) else { throw Failure.cannotWrite(file.lastPathComponent) }
        return out
    }

    /// The file as it is now, copied out and handed to `trash`, so putting it back brings every preset back.
    private static func trashCopy(of file: URL, trash: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LightTablePresetDelete-\(UUID().uuidString)", directoryHint: .isDirectory)
        let copy = folder.appending(path: file.deletingPathExtension().lastPathComponent + backupSuffix + "." + file.pathExtension)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: file, to: copy)
            try trash(copy)
        } catch {
            throw Failure.cannotWrite("\(file.lastPathComponent): \(error.localizedDescription)")
        }
    }

    /// Read again, without `ids`, and written under one coordinated replace; refused when it is not what was checked.
    private static func replace(_ file: URL, ids: Set<String>, expected: Data) throws {
        var outcome: Result<Void, Failure> = .success(())
        var coordination: NSError?
        NSFileCoordinator().coordinate(writingItemAt: file, options: .forReplacing, error: &coordination) { url in
            do {
                guard let out = try without(ids, data: read(url), file: url), out == expected else {
                    throw Failure.changedSince(url.lastPathComponent)
                }
                try out.write(to: url, options: .atomic)
            } catch let failure as Failure {
                outcome = .failure(failure)
            } catch {
                outcome = .failure(.cannotWrite(error.localizedDescription))
            }
        }
        if let coordination { throw Failure.cannotWrite(coordination.localizedDescription) }
        try outcome.get()
    }
}
