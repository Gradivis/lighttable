//
//  EditPresetRename.swift
//  LightTableKit
//
//  FB2 (2026-12-07): renaming a Preset or a family of Presets. Only the `name` (or `group`) inside the `.lcpreset` changes:
//  the id, the file's name, its other presets and every other key stay as they are, so "last preset" records (kept by id),
//  the iPhone's recipes (by id) and the mirror (by file name) all still find it. Only the files that hold the renamed
//  preset or family are written, each through one coordinated replace, after every one of them has been read and checked.
//

import Foundation

public enum EditPresetRename {
    public enum Failure: Error, Equatable, Sendable {
        case badName
        /// Another Preset (or family) already has this name, in any case.
        case nameTaken(String)
        /// The preset or family is no longer in its file as listed (changed or removed since): nothing was written.
        case changedSince(String)
        /// The file is still in iCloud, not on this Mac yet: its download was asked for, nothing was written.
        case notDownloaded(String)
        case cannotWrite(String)
    }

    /// Renames one preset in its file. A name equal to the current one does nothing.
    public static func renamePreset(_ preset: EditPreset, to newName: String, listing: EditPresetListing) throws {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Failure.badName }
        guard name != preset.name else { return }
        if listing.presets.contains(where: { $0.id != preset.id && same($0.name, name) }) { throw Failure.nameTaken(name) }
        try rewrite([preset.file]) { entry in
            guard entry["id"] as? String == preset.id, entry["name"] as? String == preset.name else { return false }
            entry["name"] = name
            return true
        }
    }

    /// Renames a family: every preset whose group is `old` (a preset with no group is in the default one) gets `new`, in
    /// each file that holds one. Returns the files written. A family may only take a name no other family has.
    @discardableResult
    public static func renameFamily(_ old: String, to newName: String, listing: EditPresetListing) throws -> [URL] {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Failure.badName }
        guard name != old else { return [] }
        if listing.presets.contains(where: { $0.group != old && same($0.group, name) }) { throw Failure.nameTaken(name) }
        var files: [URL] = []
        for preset in listing.presets where preset.group == old && !files.contains(preset.file) { files.append(preset.file) }
        guard !files.isEmpty else { throw Failure.changedSince(old) }
        try rewrite(files) { entry in
            let group = (entry["group"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? EditPresetLibrary.defaultGroup
            guard group == old else { return false }
            entry["group"] = name
            return true
        }
        return files
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(b) == .orderedSame
    }

    /// Checks every file first (downloaded, readable, holds at least one entry `change` takes), then writes each. A failure
    /// in the check writes nothing.
    private static func rewrite(_ files: [URL], change: (inout [String: Any]) -> Bool) throws {
        for file in files {
            try requireDownloaded(file)
            _ = try changed(try read(file), file: file, change: change)
        }
        for file in files { try replace(file, change: change) }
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

    /// The file's new bytes, its JSON shape kept (a file object, a list or a bare preset). Throws when nothing in it
    /// changes, or when the result would not list the same ids.
    private static func changed(_ data: Data, file: URL, change: (inout [String: Any]) -> Bool) throws -> Data {
        guard let json = try? JSONSerialization.jsonObject(with: data),
              case let .success(before, _) = EditPresetLibrary.parse(data, file: file) else { throw Failure.changedSince(file.lastPathComponent) }
        var count = 0
        func edit(_ entries: [Any]) -> [Any] {
            entries.map { item in
                guard var entry = item as? [String: Any] else { return item }
                if change(&entry) { count += 1 }
                return entry
            }
        }
        let result: Any
        if var object = json as? [String: Any], let list = object["presets"] as? [Any] {
            object["presets"] = edit(list)
            result = object
        } else if let list = json as? [Any] {
            result = edit(list)
        } else {
            result = edit([json])[0]
        }
        guard count > 0 else { throw Failure.changedSince(file.lastPathComponent) }
        let out: Data
        do { out = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) } catch {
            throw Failure.cannotWrite(error.localizedDescription)
        }
        guard case let .success(after, _) = EditPresetLibrary.parse(out, file: file), after.map(\.id) == before.map(\.id) else {
            throw Failure.cannotWrite(file.lastPathComponent)
        }
        return out
    }

    /// Read, change and write under one coordinated replace, so iCloud sees one change and a change made meanwhile is
    /// read, not written over. Never a delete and re-create.
    private static func replace(_ file: URL, change: (inout [String: Any]) -> Bool) throws {
        var outcome: Result<Void, Failure> = .success(())
        var coordination: NSError?
        NSFileCoordinator().coordinate(writingItemAt: file, options: .forReplacing, error: &coordination) { url in
            do {
                try changed(try read(url), file: url, change: change).write(to: url, options: .atomic)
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
