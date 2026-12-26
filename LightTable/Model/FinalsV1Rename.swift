//
//  FinalsV1Rename.swift
//  LightTable
//
//  FV2: a later, separate step for a photoshoot that started V2: renames each JPEG and PNG directly in V1 Finals to
//  `<Shoot-Name>-<stem>_V1.<ext>`, so a V1 final can't be taken for a V2 one once both are out in the world. No UI: a
//  callable plan (a dry run that changes nothing) and apply, tested on fixtures. Nothing is ever overwritten or deleted:
//  a name that is taken (on disk or in any record), a file with a sidecar, or two files coming to one name are left as
//  they are and listed. LightTable's records follow each file: finals.json (records and matching), picks.json (picks,
//  stars, flags, webshop), analysis.json (captions) and the V1 gallery's gallery.json (order, marks, cover). Before any
//  file is renamed, an undo manifest is written beside photoshoot.json; `undo` reads it and puts every name back.
//  A copy already published online is not changed by this; publish the gallery again afterwards.
//

import Foundation

enum FinalsV1Rename {
    struct Item: Equatable, Codable {
        var from: String
        var to: String
    }

    struct Plan: Equatable {
        var shootFolder: URL
        var v1: URL
        var photoshoot: String
        var items: [Item] = []
        /// Files left as they are, each with why.
        var skipped: [String] = []
        /// Why nothing can be done, or nil.
        var refusal: String?
        /// LNK3: the settings folder whose licences.json follows the renames (`path:` keys, recent paths, `grantedOn.path`).
        var settings: URL?
    }

    static let manifestPrefix = "v1-rename-"
    static let extensions: Set<String> = ["jpg", "jpeg", "png"]

    /// `<Shoot-Name>-<stem>_V1.<ext>`; the shoot's name is never doubled, and a name already so is left.
    /// LT-PHOTOSHOOT-RENAME: a stem already named with an earlier name (`aliases`) is not given the new one too.
    static func newName(_ name: String, shoot: String, aliases: [String] = []) -> String? {
        let ext = (name as NSString).pathExtension, stem = (name as NSString).deletingPathExtension
        guard extensions.contains(ext.lowercased()) else { return nil }
        let renamed = ExportFileName.shootStem(stem, shoot: shoot, aliases: aliases)
        if renamed == stem, stem.hasSuffix("_V1") { return nil }
        return renamed + (stem.hasSuffix("_V1") ? "" : "_V1") + "." + ext
    }

    /// The dry run: reads only.
    static func plan(_ shoot: Photoshoot, settings: URL? = nil) -> Plan {
        let folder = shoot.folder
        let v1 = FinalsVersions.v1Folder(finalsPath: shoot.record.finalsPath) ?? folder.appending(path: FinalsVersions.v1, directoryHint: .isDirectory)
        var plan = Plan(shootFolder: folder, v1: v1, photoshoot: shoot.record.id, settings: settings)
        guard FinalsVersions.isVersioned(shoot.record), v1.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path else {
            plan.refusal = "This photoshoot has no V1 Finals of its own, so nothing would be renamed."
            return plan
        }
        guard StartV2.isRealFolder(v1), let names = try? FileManager.default.contentsOfDirectory(atPath: v1.path) else {
            plan.refusal = "V1 Finals can't be read now, so nothing would be renamed."
            return plan
        }
        for file in [FinalsRecord.url(in: folder), RecordStore.url(PhotoshootPicks.fileName, in: folder), RecordStore.url(ShootAnalysis.fileName, in: folder),
                     v1.appending(path: Gallery.sidecarName)] where JSONFile.stillDownloading(file) {
            plan.refusal = "\(file.lastPathComponent) is still being downloaded from iCloud, so nothing would be renamed."
            return plan
        }
        let taken = Set((names + recordedKeys(folder: folder, v1: v1)).map { $0.lowercased() })
        let lower = Set(names.map { $0.lowercased() })
        var claimed: Set<String> = []
        for name in names.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) where !name.hasPrefix(".") {
            let url = v1.appending(path: name)
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, let new = newName(name, shoot: shoot.record.name, aliases: shoot.record.aliases) else { continue }
            let stem = (name as NSString).deletingPathExtension
            if lower.contains((stem + ".xmp").lowercased()) || lower.contains((name + ".xmp").lowercased()) {
                plan.skipped.append("\(name): it has a sidecar beside it")
            } else if taken.contains(new.lowercased()) || !claimed.insert(new.lowercased()).inserted {
                plan.skipped.append("\(name): \(new) is taken already")
            } else {
                plan.items.append(Item(from: name, to: new))
            }
        }
        return plan
    }

    /// Every name V1's records hold, so a new name is never one a record already uses.
    private static func recordedKeys(folder: URL, v1: URL) -> [String] {
        var out: [String] = []
        let finals = JSONFile.read(FinalsRecord.url(in: folder)) ?? [:]
        out += (finals["finals"] as? [String: Any])?.keys.map { $0 } ?? []
        out += ((finals["matching"] as? [String: Any])?["matched"] as? [String: Any])?.keys.map { $0 } ?? []
        let picks = JSONFile.read(RecordStore.url(PhotoshootPicks.fileName, in: folder)) ?? [:]
        out += (((picks["stages"] as? [String: Any])?[PickStage.finals.rawValue] as? [String: Any])?["files"] as? [String: Any])?.keys.map { $0 } ?? []
        out += ((picks[PhotoshootPicks.marksKey] as? [String: Any])?[PhotoshootSide.finals.rawValue] as? [String: Any])?.keys.map { $0 } ?? []
        let analysis = JSONFile.read(RecordStore.url(ShootAnalysis.fileName, in: folder)) ?? [:]
        for case let photo as [String: Any] in (analysis["photos"] as? [String: Any] ?? [:]).values {
            out += (photo["finals"] as? [String: Any])?.keys.map { $0 } ?? []
        }
        return out
    }

    struct Outcome: Equatable {
        var renamed: [Item] = []
        var notes: [String] = []
        var manifest: URL?
    }

    /// Writes the undo manifest, renames each planned file (never over anything), then moves each record to the new
    /// names. `rename` is a seam for tests.
    static func apply(_ plan: Plan, now: Date = .now, rename: (String, String) -> Int32 = { renamex_np($0, $1, UInt32(RENAME_EXCL)) }) -> Outcome {
        var outcome = Outcome()
        if let refusal = plan.refusal { outcome.notes = [refusal]; return outcome }
        guard !plan.items.isEmpty else { outcome.notes = ["Nothing in V1 Finals needs renaming."]; return outcome }
        let manifest = plan.shootFolder.appending(path: manifestPrefix + stampFormat.string(from: now) + ".json")
        do {
            try writeManifest(manifest, plan: plan, made: now)
        } catch {
            outcome.notes = ["The undo list couldn't be written (\(error.localizedDescription)), so nothing was renamed."]
            return outcome
        }
        outcome.manifest = manifest
        for item in plan.items {
            if rename(plan.v1.appending(path: item.from).path, plan.v1.appending(path: item.to).path) == 0 {
                outcome.renamed.append(item)
            } else {
                outcome.notes.append("\(item.from) was not renamed (\(String(cString: strerror(errno)))); it is as it was")
            }
        }
        outcome.notes += rekey(Dictionary(uniqueKeysWithValues: outcome.renamed.map { ($0.from, $0.to) }), plan: plan)
        return outcome
    }

    /// Puts back every name the manifest lists that is still as it left it; records follow. Nil when done, else notes.
    static func undo(_ manifest: URL, shoot: Photoshoot, settings: URL? = nil,
                     rename: (String, String) -> Int32 = { renamex_np($0, $1, UInt32(RENAME_EXCL)) }) -> [String] {
        guard let json = JSONFile.read(manifest), let rows = json["renames"] as? [[String: Any]],
              json["photoshoot"] as? String == shoot.record.id, let v1 = FinalsVersions.v1Folder(finalsPath: shoot.record.finalsPath) else {
            return ["That undo list isn't this photoshoot's, so nothing was put back."]
        }
        var plan = Plan(shootFolder: shoot.folder, v1: v1, photoshoot: shoot.record.id, settings: settings)
        var notes: [String] = []
        var back: [String: String] = [:]
        for row in rows {
            guard let from = row["from"] as? String, let to = row["to"] as? String else { continue }
            if rename(v1.appending(path: to).path, v1.appending(path: from).path) == 0 {
                back[to] = from
                plan.items.append(Item(from: to, to: from))
            } else {
                notes.append("\(to) was not put back as \(from) (\(String(cString: strerror(errno))))")
            }
        }
        notes += rekey(back, plan: plan)
        try? JSONFile.write(manifest, version: 1) { old in
            var out = old
            out["undone"] = stampFormat.string(from: .now)
            return out
        }
        return notes
    }

    private static let stampFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    private static func writeManifest(_ url: URL, plan: Plan, made: Date) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileWriteFileExists) }
        let json: [String: Any] = ["version": 1, "photoshoot": plan.photoshoot, "folder": FinalsVersions.v1, "made": stampFormat.string(from: made),
                                   "renames": plan.items.map { ["from": $0.from, "to": $0.to] }]
        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url, options: .withoutOverwriting)
    }

    /// Moves each record from the old names to the new ones; a name a record already uses is never written over.
    static func rekey(_ map: [String: String], plan: Plan) -> [String] {
        guard !map.isEmpty else { return [] }
        func moved(_ dict: Any?) -> [String: Any]? {
            guard var dict = dict as? [String: Any] else { return nil }
            for (old, new) in map where dict[old] != nil && dict[new] == nil {
                dict[new] = dict.removeValue(forKey: old)
            }
            return dict
        }
        func renamed(_ list: Any?) -> [Any]? { (list as? [Any])?.map { ($0 as? String).flatMap { map[$0] } ?? $0 } }
        var notes: [String] = []
        func write(_ url: URL, versionKey: String = "version", version: Int, _ change: (inout [String: Any]) -> Void) {
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            do {
                try JSONFile.write(url, versionKey: versionKey, version: version) { old in
                    var out = old
                    change(&out)
                    return out
                }
            } catch {
                notes.append("\(url.lastPathComponent) couldn't be updated (\(error.localizedDescription)); the undo list puts the names back")
            }
        }
        write(FinalsRecord.url(in: plan.shootFolder), version: FinalsRecord.version) { out in
            if let finals = moved(out["finals"]) { out["finals"] = finals }
            if var matching = out["matching"] as? [String: Any] {
                if let matched = moved(matching["matched"]) { matching["matched"] = matched }
                if let without = renamed(matching["finalsWithoutOriginal"]) { matching["finalsWithoutOriginal"] = without }
                out["matching"] = matching
            }
        }
        write(RecordStore.url(PhotoshootPicks.fileName, in: plan.shootFolder), version: PhotoshootPicks.version) { out in
            if var stages = out["stages"] as? [String: Any], var stage = stages[PickStage.finals.rawValue] as? [String: Any],
               let files = moved(stage["files"]) {
                stage["files"] = files
                stages[PickStage.finals.rawValue] = stage
                out["stages"] = stages
            }
            if var photos = out[PhotoshootPicks.marksKey] as? [String: Any], let finals = moved(photos[PhotoshootSide.finals.rawValue]) {
                photos[PhotoshootSide.finals.rawValue] = finals
                out[PhotoshootPicks.marksKey] = photos
            }
        }
        write(RecordStore.url(ShootAnalysis.fileName, in: plan.shootFolder), version: ShootAnalysis.version) { out in
            guard var photos = out["photos"] as? [String: Any] else { return }
            for (key, value) in photos {
                guard var photo = value as? [String: Any], let finals = moved(photo["finals"]) else { continue }
                photo["finals"] = finals
                photos[key] = photo
            }
            for (old, new) in map where photos["final:" + old] != nil && photos["final:" + new] == nil {
                photos["final:" + new] = photos.removeValue(forKey: "final:" + old)
            }
            out["photos"] = photos
        }
        write(plan.v1.appending(path: Gallery.sidecarName), versionKey: "contract_version", version: Gallery.contractVersion) { out in
            if let order = renamed(out["order"]) { out["order"] = order }
            if let photos = moved(out["photos"]) { out["photos"] = photos }
            if let cover = out["cover"] as? String, let new = map[cover] { out["cover"] = new }
        }
        if let settings = plan.settings { write(LicenceFile.url(in: settings), version: LicenceFile.version) { rekeyLicences(&$0, map, plan: plan) } }
        return notes
    }

    /// LNK3: licences.json follows V1 finals renamed: a `path:` key (an unlinked final's), each record's recent paths,
    /// and each licence's `grantedOn.path` for this photoshoot. A key already taken is never written over.
    static func rekeyLicences(_ out: inout [String: Any], _ map: [String: String], plan: Plan) {
        guard var photos = out["photos"] as? [String: Any] else { return }
        let v1 = Library.pathKey(plan.v1) + "/", top = Library.pathKey(plan.shootFolder) + "/"
        let relative = v1.hasPrefix(top) ? String(v1.dropFirst(top.count)) : v1
        func renamed(_ path: String, under prefix: String) -> String? {
            guard path.hasPrefix(prefix), let new = map[String(path.dropFirst(prefix.count))] else { return nil }
            return prefix + new
        }
        for key in Array(photos.keys) {
            guard let to = renamed(key, under: LicencePhoto.provisionalPrefix + v1), photos[to] == nil else { continue }
            photos[to] = photos.removeValue(forKey: key)
        }
        for (key, value) in photos {
            guard var entry = value as? [String: Any] else { continue }
            for key in ["paths", LicenceFile.linkedKey] {
                if let paths = entry[key] as? [Any] { entry[key] = paths.map { item in (item as? String).flatMap { renamed($0, under: v1) } ?? item } }
            }
            if let list = entry["licences"] as? [Any] {
                entry["licences"] = list.map { item -> Any in
                    guard var licence = item as? [String: Any], var granted = licence[GrantedOn.key] as? [String: Any],
                          granted["photoshoot"] as? String == plan.photoshoot, let path = (granted["path"] as? String).flatMap({ renamed($0, under: relative) }) else { return item }
                    granted["path"] = path
                    licence[GrantedOn.key] = granted
                    return licence
                }
            }
            photos[key] = entry
        }
        out["photos"] = photos
    }
}
