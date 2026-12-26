//
//  EditPreset.swift
//  LightTableKit
//
//  Presets slice: a preset is one preset of a `.lcpreset` file (LightCraft's own format: `{"format":
//  "lightcraft.preset","version":1,"presets":[{id, name, group, settings}]}`, or a bare preset, or an array of them).
//  LightTable never removes a preset file outright; PRE1a (2026-12-02) adds one way in: Save as Preset writes a NEW
//  file in the same format (EditPresetWriter), replacing one only when the person says so. FB2: a rename changes only a
//  preset's name or group inside its file (EditPresetRename). LRPRESET-REMOVE: a delete moves to the Trash (EditPresetRemove).
//  What a preset does to a photo is the engine's work (`preset.apply` at an Amount), so `settings` is not read here.
//

import Foundation

public struct EditPreset: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var group: String
    /// The `.lcpreset` file it came from (one file may hold several presets).
    public var file: URL
    /// G1c: LightTable's Film Grain (`ltGrain` beside `settings`, never inside it; no seed). LightCraft and older
    /// LightTable builds ignore the key. Nil: the preset leaves Film Grain as it is.
    public var grain: GrainSettings?

    public init(id: String, name: String, group: String, file: URL, grain: GrainSettings? = nil) {
        self.id = id
        self.name = name
        self.group = group
        self.file = file
        self.grain = grain
    }
}

public struct EditPresetListing: Equatable, Sendable {
    public struct Problem: Equatable, Sendable {
        public var file: String
        public var reason: String
        public init(file: String, reason: String) {
            self.file = file
            self.reason = reason
        }
    }

    public var presets: [EditPreset] = []
    /// Files (or presets in them) that could not be used, with why: listed, never a failure of the rest.
    public var problems: [Problem] = []
    public init(presets: [EditPreset] = [], problems: [Problem] = []) {
        self.presets = presets
        self.problems = problems
    }
}

public enum EditPresetLibrary {
    public static let fileExtension = "lcpreset"
    public static let defaultGroup = "Presets"

    /// Reads every `.lcpreset` directly inside `folder` (hidden files skipped). A missing folder is an empty list.
    /// Presets come sorted by group then name; a repeated id keeps the first and reports the rest.
    public static func read(folder: URL) -> EditPresetListing {
        var listing = EditPresetListing()
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return listing }
        var seen: [String: String] = [:]
        for name in names.sorted() where !name.hasPrefix(".") && (name as NSString).pathExtension.lowercased() == fileExtension {
            let file = folder.appending(path: name)
            var info = stat()
            guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
                listing.problems.append(.init(file: name, reason: "not a plain file"))
                continue
            }
            guard let data = try? Data(contentsOf: file) else {
                listing.problems.append(.init(file: name, reason: "can't be read"))
                continue
            }
            switch parse(data, file: file) {
            case let .failure(reason): listing.problems.append(.init(file: name, reason: reason))
            case let .success(parsed):
                listing.problems += parsed.problems.map { .init(file: name, reason: $0) }
                for preset in parsed.presets {
                    if let first = seen[preset.id] {
                        listing.problems.append(.init(file: name, reason: "\"\(preset.name)\" repeats the id of one in \(first)"))
                    } else {
                        seen[preset.id] = name
                        listing.presets.append(preset)
                    }
                }
            }
        }
        listing.presets.sort { ($0.group, $0.name) < ($1.group, $1.name) }
        return listing
    }

    public enum ParseResult: Equatable, Sendable {
        case success(presets: [EditPreset], problems: [String])
        case failure(String)

        var parsed: (presets: [EditPreset], problems: [String])? {
            if case let .success(presets, problems) = self { return (presets, problems) }
            return nil
        }
    }

    /// One file's presets: a preset needs an id and a name (the CLI applies by id).
    public static func parse(_ data: Data, file: URL) -> ParseResult {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return .failure("not JSON") }
        let entries: [Any]
        if let object = json as? [String: Any], let list = object["presets"] as? [Any] {
            if let format = object["format"] as? String, format != "lightcraft.preset" { return .failure("not a LightCraft preset file") }
            entries = list
        } else if let list = json as? [Any] {
            entries = list
        } else if json is [String: Any] {
            entries = [json]
        } else {
            return .failure("not a preset file")
        }
        var presets: [EditPreset] = []
        var problems: [String] = []
        for (index, entry) in entries.enumerated() {
            guard let preset = entry as? [String: Any] else { problems.append("item \(index + 1) is not a preset"); continue }
            guard let id = preset["id"] as? String, !id.isEmpty else { problems.append("item \(index + 1) has no id"); continue }
            guard let name = preset["name"] as? String, !name.isEmpty else { problems.append("\"\(id)\" has no name"); continue }
            let group = (preset["group"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? defaultGroup
            presets.append(EditPreset(id: id, name: name, group: group, file: file, grain: GrainSettings.preset(preset["ltGrain"])))
        }
        if presets.isEmpty && problems.isEmpty { return .failure("holds no presets") }
        return .success(presets: presets, problems: problems)
    }
}

extension EditSettings {
    /// The edits after a preset: `values` is every control's value once the CLI applied the preset to these edits.
    /// Only the controls the preset moved change (a control already at that value stays as it was), so anything the
    /// preset does not name is left alone.
    public func applyingPreset(_ values: [String: Double], in catalogue: ControlCatalogue) -> EditSettings {
        var result = self
        for id in values.keys.sorted() {
            guard let control = catalogue[id], let value = values[id] else { continue }
            if abs(value - self.value(control)) > 1e-9 { result.set(control, to: value) }
        }
        return result
    }
}

/// PRE1a: writes one preset as a new `.lcpreset` file, in LightCraft's own format as its `preset.export` writes it
/// (`{"format":"lightcraft.preset","version":1,"presets":[{id, name, group, settings, favorite, builtin}]}`), so the
/// engine's `preset.import` and `EditPresetLibrary.parse` on both apps read it. Never replaces a file unless told to.
public enum EditPresetWriter {
    public enum Failure: Error, Equatable, Sendable {
        /// A file of that name is there; nothing was written.
        case exists(URL)
        case badName
        case cannotWrite(String)
    }

    /// The file a preset of this name goes to: the name with `/` and `:` made safe and no leading dot.
    public static func file(named name: String, in folder: URL) -> URL? {
        var safe = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        while safe.hasPrefix(".") { safe.removeFirst() }
        guard !safe.isEmpty else { return nil }
        return folder.appending(path: "\(safe).\(EditPresetLibrary.fileExtension)")
    }

    /// A fresh id: the name in lower-case ASCII (as the engine's `slug`) and a short random tail, so it never repeats
    /// another file's id (the listing keeps the first of a repeated id).
    public static func newID(for name: String) -> String {
        var slug = ""
        for c in name.unicodeScalars {
            if c.isASCII, CharacterSet.alphanumerics.contains(c) { slug.unicodeScalars.append(c) } else if !slug.isEmpty, !slug.hasSuffix("-") { slug += "-" }
        }
        while slug.hasSuffix("-") { slug.removeLast() }
        let tail = UUID().uuidString.prefix(8).lowercased()
        return "\(slug.isEmpty ? "preset" : slug.lowercased())-\(tail)"
    }

    public static func data(id: String, name: String, group: String, settings: [String: Any], ltGrain: [String: Any]? = nil) throws -> Data {
        var preset: [String: Any] = ["id": id, "name": name, "group": group, "settings": settings, "favorite": false, "builtin": false]
        if let ltGrain { preset["ltGrain"] = ltGrain }
        let file: [String: Any] = ["format": "lightcraft.preset", "version": 1, "presets": [preset]]
        return try JSONSerialization.data(withJSONObject: file, options: [.prettyPrinted, .sortedKeys])
    }

    /// Writes the preset into `folder` (made if missing) through a coordinated write, so iCloud sees one change. Throws
    /// `.exists` when a file of that name is there and `replacing` is false. `fileName`: the file's name when it is not
    /// the preset's (MCP-LRPRESET: the group in it, so one name in two groups is two files).
    @discardableResult
    public static func write(name: String, group: String, settings: [String: Any], ltGrain: [String: Any]? = nil, to folder: URL,
                             replacing: Bool = false, fileName: String? = nil) throws -> URL {
        guard let target = file(named: fileName ?? name, in: folder) else { throw Failure.badName }
        let data: Data
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            data = try self.data(id: newID(for: name), name: name, group: group, settings: settings, ltGrain: ltGrain)
        } catch {
            throw Failure.cannotWrite(error.localizedDescription)
        }
        var outcome: Result<Void, Failure> = .success(())
        var coordination: NSError?
        NSFileCoordinator().coordinate(writingItemAt: target, options: replacing ? .forReplacing : [], error: &coordination) { url in
            do {
                if replacing { try data.write(to: url, options: .atomic) } else { try writeNew(data, to: url) }
            } catch let failure as Failure {
                outcome = .failure(failure)
            } catch {
                outcome = .failure(.cannotWrite(error.localizedDescription))
            }
        }
        if let coordination { throw Failure.cannotWrite(coordination.localizedDescription) }
        try outcome.get()
        return target
    }

    /// SP-SAVE: a hidden temporary file beside `target` (hidden, so neither listing nor the iCloud copy picks it up),
    /// then one rename that fails if `target` is there: a reader sees no file or the whole file, never a part, and no
    /// file is ever written over. `.withoutOverwriting` alone writes in place, so a part could be seen.
    private static func writeNew(_ data: Data, to target: URL) throws {
        let temp = target.deletingLastPathComponent()
            .appending(path: ".\(target.lastPathComponent).\(UUID().uuidString.prefix(8)).tmp")
        try data.write(to: temp, options: .withoutOverwriting)
        guard renamex_np(temp.path, target.path, UInt32(RENAME_EXCL)) != 0 else { return }
        let code = errno
        try? FileManager.default.removeItem(at: temp)
        throw code == EEXIST ? Failure.exists(target) : Failure.cannotWrite(String(cString: strerror(code)))
    }
}
