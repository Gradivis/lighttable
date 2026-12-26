//
//  VersionStore.swift
//  LightTable
//
//  VC1a : two or more versions of one photo, each with
//  its own grade and crop. Version 1 ("main") is the RAW's XMP sidecar exactly as before; it has no edit here, only its
//  display name. Versions 2+ live only in the photoshoot's versions.json in LightTable's record store (ST1, mirrored one
//  way to iCloud Drive like every other record), keyed by the image (LicencePhoto.key: the original's sha256), never in
//  an XMP and never in a sidecar file of their own. Every write is a coordinated read-merge-write through JSONFile, so
//  keys this build does not know are kept at every level and a newer or unreadable file is never written. A version's
//  edit is saved by compare-and-swap on its `revision`. Deleting a version moves it to `deleted`; nothing is erased.
//

import CryptoKit
import Foundation
import LightTableKit

enum VersionFile {
    static let fileName = "versions.json"
    static let version = 1
    /// Version 1, the sidecar: the same id HIST2 files its history under.
    static let mainID = EditHistoryFile.mainVersion
    static let defaultMainName = "Main"
    /// How many recent paths an image keeps, as licences.json does.
    static let pathsKept = 5
}

/// What a version's edit is: the same texts the sidecar holds for version 1 (`lc:settings`, `lt:neuralStrokes`,
/// `lt:superDenoise`), so the engine, presets, copy and paste and Focus Points need no second edit format. Crop and
/// straighten are inside the document, so each version has its own.
struct VersionEdit: Equatable, Sendable {
    var document: String
    var neuralStrokes: String?
    var superDenoise: String?
    /// G1c: Film Grain (`lt:grain`'s text); nil is none.
    var grain: String?

    init(document: String, neuralStrokes: String? = nil, superDenoise: String? = nil, grain: String? = nil) {
        (self.document, self.neuralStrokes, self.superDenoise, self.grain) = (document, neuralStrokes, superDenoise, grain)
    }

    /// HIST2's consistency check for a version (it has no sidecar): one hash of its texts, in both fields. Film Grain
    /// only when there is one, so every hash written before it is unchanged.
    var historyHashes: EditHistoryFile.SidecarHashes {
        var own: [Any] = [document, neuralStrokes ?? NSNull(), superDenoise ?? NSNull()]
        if let grain { own.append(grain) }
        let text = (try? JSONSerialization.data(withJSONObject: own, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        let hex = EditHistoryFile.hex(text)
        return EditHistoryFile.SidecarHashes(sha256: hex, lightTable: hex)
    }

    /// 12 hex of the document, for preview names and finals.json (`v:` + this).
    var documentDigest: String { SHA256.hash(data: Data(document.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined() }

    /// G1c: 12 hex of the Film Grain text; nil when there is none.
    var grainDigest: String? { grain.map { SHA256.hash(data: Data($0.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined() } }

    /// finals.json's `settingsHash` for this version: `v:` and the document's digest, then ` grain:` and Film Grain's when
    /// there is one (a version with none keeps the hash it always had).
    var settingsHash: String { "v:" + documentDigest + (grainDigest.map { " grain:" + $0 } ?? "") }
}

/// One version 2+ as stored.
struct PhotoVersion: Equatable, Sendable {
    var id: String
    var name: String
    var created: String
    /// The version it was duplicated from (nil: made from the original), and that version's name then.
    var basedOn: String?
    var basedOnName: String?
    var revision: Int
    var modified: String?
    var edit: VersionEdit
    var lastPreset: LastPreset?
    var deletedAt: String?

    init(id: String, name: String, created: String, basedOn: String?, basedOnName: String?, revision: Int = 0, modified: String? = nil,
         edit: VersionEdit, lastPreset: LastPreset? = nil, deletedAt: String? = nil) {
        (self.id, self.name, self.created, self.basedOn, self.basedOnName) = (id, name, created, basedOn, basedOnName)
        (self.revision, self.modified, self.edit, self.lastPreset, self.deletedAt) = (revision, modified, edit, lastPreset, deletedAt)
    }

    /// Nil for an entry with no document text (another tool's, or broken): never opened or exported.
    init?(id: String, json j: [String: Any]) {
        guard let document = j["document"] as? String else { return nil }
        let preset = (j["lastPreset"] as? [String: Any]).flatMap { p in
            (p["id"] as? String).map { LastPreset(id: $0, name: p["name"] as? String ?? $0) }
        }
        self.init(id: id, name: j["name"] as? String ?? "", created: j["created"] as? String ?? "", basedOn: j["basedOn"] as? String,
                  basedOnName: j["basedOnName"] as? String, revision: (j["revision"] as? NSNumber)?.intValue ?? 0,
                  modified: j["modified"] as? String,
                  edit: VersionEdit(document: document, neuralStrokes: j["neuralStrokes"] as? String, superDenoise: j["superDenoise"] as? String,
                                    grain: j["grain"] as? String),
                  lastPreset: preset, deletedAt: j["deletedAt"] as? String)
    }

    /// The known keys laid over `old` (the entry as on disk), so every key this build does not know is kept.
    func json(over old: [String: Any] = [:]) -> [String: Any] {
        var out = old
        out["name"] = name
        out["created"] = created
        out["basedOn"] = basedOn ?? NSNull()
        out["basedOnName"] = basedOnName ?? NSNull()
        out["revision"] = revision
        out["modified"] = modified ?? NSNull()
        out["document"] = edit.document
        out["neuralStrokes"] = edit.neuralStrokes ?? NSNull()
        out["superDenoise"] = edit.superDenoise ?? NSNull()
        // G1c: no Film Grain is no key (older builds keep whatever key is there, as every unknown one).
        if let grain = edit.grain { out["grain"] = grain } else if GrainSettings.read(old["grain"] as? String).writable { out["grain"] = nil }
        out["lastPreset"] = lastPreset.map { ["id": $0.id, "name": $0.name] } ?? NSNull()
        if let deletedAt { out["deletedAt"] = deletedAt } else { out["deletedAt"] = nil }
        return out
    }
}

/// One image's versions: version 1 (the sidecar, named `mainName`) and its versions 2+.
struct ImageVersions: Equatable, Sendable {
    var key: String
    var paths: [String] = []
    /// The version the grid card and the loupe open on.
    var current = VersionFile.mainID
    var mainName = VersionFile.defaultMainName
    var order: [String] = [VersionFile.mainID]
    var versions: [String: PhotoVersion] = [:]
    var deleted: [String: PhotoVersion] = [:]

    /// Version 1 first, then the live versions in their order (any not listed after, oldest first).
    var ids: [String] {
        let listed = order.filter { $0 != VersionFile.mainID && versions[$0] != nil }
        let rest = versions.values.filter { !listed.contains($0.id) }.sorted { ($0.created, $0.id) < ($1.created, $1.id) }.map(\.id)
        return [VersionFile.mainID] + listed + rest
    }

    /// The current version when it is version 1 or a live one, else version 1.
    var currentID: String { current == VersionFile.mainID || versions[current] != nil ? current : VersionFile.mainID }

    func name(of id: String) -> String? {
        id == VersionFile.mainID ? mainName : (versions[id] ?? deleted[id])?.name
    }

    /// More than version 1: the grid's stack badge.
    var hasVersions: Bool { !versions.isEmpty }

    /// The first live version 2+ in the stored order: what Alt mode shows when no alternate was picked by hand.
    var firstAlternate: String? { ids.dropFirst().first }

    /// VERSIONS-VIEW-MODE: the version on screen. Off is the stored current; Main is version 1; Alt keeps a stored
    /// alternate (a hand pick sticks), else the first alternate, else version 1. Never written anywhere.
    func effectiveID(_ mode: VersionMode?) -> String {
        switch mode {
        case nil: currentID
        case .main: VersionFile.mainID
        case .alt: currentID != VersionFile.mainID ? currentID : firstAlternate ?? VersionFile.mainID
        }
    }

    init(key: String) { self.key = key }

    init(key: String, json j: [String: Any]) {
        self.key = key
        paths = (j["paths"] as? [Any] ?? []).compactMap { $0 as? String }
        current = j["current"] as? String ?? VersionFile.mainID
        mainName = (j["mainName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? VersionFile.defaultMainName
        order = (j["order"] as? [Any])?.compactMap { $0 as? String } ?? [VersionFile.mainID]
        func list(_ key: String) -> [String: PhotoVersion] {
            (j[key] as? [String: Any] ?? [:]).reduce(into: [:]) { out, entry in
                if let object = entry.value as? [String: Any], let version = PhotoVersion(id: entry.key, json: object) { out[entry.key] = version }
            }
        }
        versions = list("versions")
        deleted = list("deleted")
    }
}

/// PLACEHOLDER wording (the user to change).
enum VersionWords {
    static let noPhotoshoot = "Versions need a photoshoot: add this folder as a photoshoot first."
    static let notMovedIn = "Versions can't be made here yet: this photoshoot's records haven't moved into LightTable's own store."
    static let changed = "This version was changed elsewhere."
    static let missing = "This version isn't there any more."
    static let mainIsTheSidecar = "Version 1 is the photo's own edit and can't be deleted."
    static let emptyName = "A version needs a name."
    static let needsEngine = "Versions can only be edited with the linked-in engine."
    /// MCP-VERSIONS-REARRANGE: Make main refused rather than half done.
    static let partsTooNew = "One of these versions holds strokes, Neural Denoise or Film Grain from a newer LightTable, so its edits can't be moved."
    static func duplicated(from name: String) -> String { "Duplicated from \(name)" }
    static func defaultName(_ number: Int) -> String { "Version \(number)" }
}

/// VERSIONS-VIEW-MODE: the version bar's Main / Alt switch. A view mode held in memory for one photoshoot (nil is off);
/// it never writes versions.json, so Artemis, Export and finals keep reading the stored current version.
enum VersionMode: Sendable {
    case main, alt

    var label: String {
        switch self {
        case .main: "Main"
        case .alt: "Alt"
        }
    }

    /// The mode after a hand pick of `id` (a chip, the keys, the menu, the grid badge): a pick the mode would hide turns
    /// it off, so the pick is shown.
    static func after(picking id: String, in mode: VersionMode?) -> VersionMode? {
        if mode == .main, id != VersionFile.mainID { return nil }
        if mode == .alt, id == VersionFile.mainID { return nil }
        return mode
    }

    /// PLACEHOLDER wording (the user to change).
    static let help = "Show every photo's main, or every photo's alternate, on screen only: Export and finals keep each photo's chosen version"
    static let noAlternates = "No alternates"
}

/// The view mode, read when a version is resolved rather than captured, so a flip reaches a loupe that is already open.
/// The editor resolves off the main thread, hence the lock.
final class VersionModeHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: VersionMode?

    init(_ mode: VersionMode? = nil) { stored = mode }

    var mode: VersionMode? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// versions.json in a photoshoot's record folder: `{"version": 1, "images": {<image key>: {paths, current, mainName, order,
/// versions: {<id>: {...}}, deleted: {<id>: {..., deletedAt}}}}}`.
struct VersionStore: Equatable, Sendable {
    let url: URL

    enum Refusal: LocalizedError, Equatable {
        case noPhotoshoot, notMovedIn, changed, missing, mainIsTheSidecar, emptyName
        /// versions.json can't be read, or is from a newer LightTable: the sentence why.
        case unreadable(String)

        var errorDescription: String? {
            switch self {
            case .noPhotoshoot: VersionWords.noPhotoshoot
            case .notMovedIn: VersionWords.notMovedIn
            case .changed: VersionWords.changed
            case .missing: VersionWords.missing
            case .mainIsTheSidecar: VersionWords.mainIsTheSidecar
            case .emptyName: VersionWords.emptyName
            case let .unreadable(words): words
            }
        }
    }

    /// The photoshoot's store. Refused for a folder with no photoshoot record (Photo Dump, a temporary working folder) and,
    /// once LightTable's record store is on, for one whose records have not moved in: versions.json is born in the store,
    /// never in the iCloud shoot folder.
    static func forPhotoshoot(_ folder: URL) throws -> VersionStore {
        guard PhotoshootRecord.read(RecordStore.url(PhotoshootRecord.fileName, in: folder)) != nil else { throw Refusal.noPhotoshoot }
        if RecordStore.current != nil, !RecordStore.isMigrated(folder) { throw Refusal.notMovedIn }
        return VersionStore(url: RecordStore.url(VersionFile.fileName, in: folder))
    }

    // MARK: Reading

    struct Contents: Equatable, Sendable {
        var images: [String: ImageVersions] = [:]
        /// Why the file can't be changed (whatever could be read is in `images`), or nil.
        var problem: String?
        var writable = true

        /// The photo's versions: its hash's record, else a provisional one for its path; version 1 alone when none.
        func image(_ photo: LicencePhoto) -> ImageVersions {
            images[photo.key] ?? images[photo.provisionalKey] ?? ImageVersions(key: photo.key)
        }
    }

    func read() -> Contents {
        guard let json = JSONFile.read(url) else {
            if JSONFile.stillDownloading(url) { return Contents(problem: JSONFile.StillDownloading(name: VersionFile.fileName).localizedDescription, writable: false) }
            if JSONFile.isBlank(url) { return Contents() }
            return Contents(problem: JSONFile.Unreadable(name: VersionFile.fileName).localizedDescription, writable: false)
        }
        var contents = Contents()
        if let refusal = JSONFile.refusal(json, name: VersionFile.fileName, current: VersionFile.version) {
            contents.problem = refusal.localizedDescription
            contents.writable = false
        }
        for (key, value) in json["images"] as? [String: Any] ?? [:] {
            if let object = value as? [String: Any] { contents.images[key] = ImageVersions(key: key, json: object) }
        }
        return contents
    }

    func image(_ photo: LicencePhoto) -> ImageVersions { read().image(photo) }

    /// A live version 2+, or `missing`; a file that can't be read throws its own refusal.
    func version(_ photo: LicencePhoto, _ id: String) throws -> PhotoVersion {
        let contents = read()
        if contents.images.isEmpty, let problem = contents.problem { throw Refusal.unreadable(problem) }
        guard let found = contents.image(photo).versions[id] else { throw Refusal.missing }
        return found
    }

    // MARK: Changes

    /// New Version: a duplicate of `source`. Of version 1, `mainEdit` is its edit (the sidecar's, read by the caller);
    /// of a version 2+, its own edit and last Preset are copied from the file inside the write. Named "Version N" (the
    /// next free number) unless `name` is given. The new version becomes the current one, unless `makeCurrent` is false
    /// (MCP-DUP: Artemis's duplicates leave the photo on screen as it is).
    @discardableResult
    func duplicate(_ photo: LicencePhoto, of source: String, mainEdit: VersionEdit? = nil, mainLastPreset: LastPreset? = nil, name: String? = nil,
                   makeCurrent: Bool = true, now: Date = .now) throws -> PhotoVersion {
        var made: PhotoVersion?
        try change(photo) { image in
            let read = ImageVersions(key: photo.key, json: image)
            let edit: VersionEdit
            let preset: LastPreset?
            if source == VersionFile.mainID {
                guard let mainEdit else { throw Refusal.missing }
                (edit, preset) = (mainEdit, mainLastPreset)
            } else {
                guard let from = read.versions[source] else { throw Refusal.missing }
                (edit, preset) = (from.edit, from.lastPreset)
            }
            made = try add(PhotoVersion(id: Self.newID(), name: try Self.name(name, in: read), created: Self.stamp(now), basedOn: source,
                                        basedOnName: read.name(of: source), edit: edit, lastPreset: preset), to: &image, makeCurrent: makeCurrent)
        }
        return made!
    }

    /// New Version from original: no edits, the untouched RAW's document (read by the caller from the engine).
    @discardableResult
    func newFromOriginal(_ photo: LicencePhoto, document: String, name: String? = nil, now: Date = .now) throws -> PhotoVersion {
        var made: PhotoVersion?
        try change(photo) { image in
            let read = ImageVersions(key: photo.key, json: image)
            made = try add(PhotoVersion(id: Self.newID(), name: try Self.name(name, in: read), created: Self.stamp(now), basedOn: nil,
                                        basedOnName: nil, edit: VersionEdit(document: document)), to: &image)
        }
        return made!
    }

    /// Version 1's rename changes only `mainName` (never the XMP).
    func rename(_ photo: LicencePhoto, _ id: String, to name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Refusal.emptyName }
        try change(photo) { image in
            if id == VersionFile.mainID {
                image["mainName"] = trimmed
                return
            }
            try Self.entry(id, in: &image) { $0["name"] = trimmed }
        }
    }

    /// Soft delete: the version moves to `deleted` with the time, whole (unknown keys too), never erased; its finals,
    /// licences, history and heal patches are untouched. Deleting the current version makes version 1 current.
    func delete(_ photo: LicencePhoto, _ id: String, now: Date = .now) throws {
        guard id != VersionFile.mainID else { throw Refusal.mainIsTheSidecar }
        try change(photo) { image in
            var versions = image["versions"] as? [String: Any] ?? [:]
            guard var entry = versions[id] as? [String: Any] else { throw Refusal.missing }
            versions[id] = nil
            entry["deletedAt"] = Self.stamp(now)
            var deleted = image["deleted"] as? [String: Any] ?? [:]
            deleted[id] = entry
            image["versions"] = versions
            image["deleted"] = deleted
            image["order"] = (image["order"] as? [Any] ?? []).filter { $0 as? String != id }
            if image["current"] as? String == id { image["current"] = VersionFile.mainID }
        }
    }

    /// Brings a deleted version back, last in the order.
    func restore(_ photo: LicencePhoto, _ id: String) throws {
        try change(photo) { image in
            var deleted = image["deleted"] as? [String: Any] ?? [:]
            guard var entry = deleted[id] as? [String: Any] else { throw Refusal.missing }
            deleted[id] = nil
            entry["deletedAt"] = nil
            var versions = image["versions"] as? [String: Any] ?? [:]
            versions[id] = entry
            image["versions"] = versions
            image["deleted"] = deleted
            image["order"] = Self.order(image) + [id]
        }
    }

    /// MCP-VERSIONS-REARRANGE: the versions 2+ in this order. Version 1 stays first: it is the sidecar (Make main swaps
    /// edits into it instead). Refused as `changed` unless `ids` names every live version once. The current version is
    /// left as it is.
    func reorder(_ photo: LicencePhoto, _ ids: [String]) throws {
        try change(photo) { image in
            let live = Set((image["versions"] as? [String: Any] ?? [:]).keys)
            guard ids.count == live.count, Set(ids) == live else { throw Refusal.changed }
            image["order"] = [VersionFile.mainID] + ids
        }
    }

    func setCurrent(_ photo: LicencePhoto, _ id: String) throws {
        try change(photo) { image in
            guard id == VersionFile.mainID || (image["versions"] as? [String: Any])?[id] is [String: Any] else { throw Refusal.missing }
            image["current"] = id
        }
    }

    /// ED1 for a version 2+ (version 1's stays in picks.json). Not an edit: the revision is unchanged.
    func setLastPreset(_ photo: LicencePhoto, _ id: String, _ preset: LastPreset?) throws {
        try change(photo) { image in
            try Self.entry(id, in: &image) { $0["lastPreset"] = preset.map { ["id": $0.id, "name": $0.name] } ?? NSNull() }
        }
    }

    /// A version's edit saved by compare-and-swap: only while its revision is still `expected` (else `changed`: another
    /// window or Mac saved it since). nil strokes or Neural Denoise leave those as they are. G1c: `grain` nil leaves Film
    /// Grain as it is, `.some(nil)` takes it off, `.some(text)` sets it. Returns the new revision.
    @discardableResult
    func save(_ photo: LicencePhoto, _ id: String, document: String, neuralStrokes: String? = nil, superDenoise: String? = nil,
              grain: String?? = nil, expected: Int, now: Date = .now) throws -> Int {
        var next = expected
        try change(photo) { image in
            try Self.entry(id, in: &image) { entry in
                guard (entry["revision"] as? NSNumber)?.intValue ?? 0 == expected else { throw Refusal.changed }
                next = expected + 1
                entry["document"] = document
                if let neuralStrokes { entry["neuralStrokes"] = neuralStrokes }
                if let superDenoise { entry["superDenoise"] = superDenoise }
                if let grain { entry["grain"] = grain }
                entry["revision"] = next
                entry["modified"] = Self.stamp(now)
            }
        }
        return next
    }

    // MARK: The write

    /// Read-merge-write of one image's entry (moved from its provisional key once the photo's hash is known), with its
    /// path added to `paths`.
    private func change(_ photo: LicencePhoto, _ body: (inout [String: Any]) throws -> Void) throws {
        try JSONFile.write(url, version: VersionFile.version) { old in
            var out = old
            if old["images"] != nil, !(old["images"] is [String: Any]) { throw JSONFile.Unreadable(name: VersionFile.fileName) }
            var images = old["images"] as? [String: Any] ?? [:]
            var image = images[photo.key] as? [String: Any] ?? [:]
            if image.isEmpty, photo.hash != nil, let provisional = images[photo.provisionalKey] as? [String: Any] {
                image = provisional
                images[photo.provisionalKey] = nil
            }
            var paths = (image["paths"] as? [Any] ?? []).compactMap { $0 as? String }.filter { $0 != photo.path }
            paths.insert(photo.path, at: 0)
            image["paths"] = Array(paths.prefix(VersionFile.pathsKept))
            try body(&image)
            images[photo.key] = image
            out["images"] = images
            return out
        }
    }

    private func add(_ version: PhotoVersion, to image: inout [String: Any], makeCurrent: Bool = true) throws -> PhotoVersion {
        var versions = image["versions"] as? [String: Any] ?? [:]
        versions[version.id] = version.json()
        image["versions"] = versions
        image["order"] = Self.order(image) + [version.id]
        if makeCurrent { image["current"] = version.id }
        if image["mainName"] == nil { image["mainName"] = VersionFile.defaultMainName }
        return version
    }

    private static func entry(_ id: String, in image: inout [String: Any], _ body: (inout [String: Any]) throws -> Void) throws {
        var versions = image["versions"] as? [String: Any] ?? [:]
        guard var entry = versions[id] as? [String: Any] else { throw Refusal.missing }
        try body(&entry)
        versions[id] = entry
        image["versions"] = versions
    }

    /// The stored order, version 1 first even when a file lacks it.
    private static func order(_ image: [String: Any]) -> [String] {
        let listed = (image["order"] as? [Any] ?? []).compactMap { $0 as? String }
        return listed.contains(VersionFile.mainID) ? listed : [VersionFile.mainID] + listed
    }

    private static func name(_ asked: String?, in image: ImageVersions) throws -> String {
        if let asked {
            let trimmed = asked.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw Refusal.emptyName }
            return trimmed
        }
        let taken = Set(([image.mainName] + image.versions.values.map(\.name) + image.deleted.values.map(\.name)).map { $0.lowercased() })
        var number = 2
        while taken.contains(VersionWords.defaultName(number).lowercased()) { number += 1 }
        return VersionWords.defaultName(number)
    }

    private static func newID() -> String { UUID().uuidString.lowercased() }
    static func stamp(_ date: Date) -> String { date.ISO8601Format() }
}

/// VC1b: a version's export name: `5DM03933-agencia` (hyphen, the name lower-cased and filename-safe). Version 1 keeps
/// the stem alone. The RAW's name stays inside, so FinalsMatch finds the original without a record.
enum VersionNaming {
    static func exportStem(_ original: URL, versionName: String?) -> String {
        let stem = original.deletingPathExtension().lastPathComponent
        guard let versionName else { return stem }
        var safe = ""
        for character in versionName.lowercased() {
            let keep = character.isLetter || character.isNumber || character == "_"
            if keep { safe.append(character) } else if !safe.isEmpty, safe.last != "-" { safe.append("-") }
        }
        while safe.last == "-" { safe.removeLast() }
        return stem + "-" + (safe.isEmpty ? "version" : safe)
    }
}

/// VC1: the output size of a version, from its own crop, for EXP1's export-target requirements (a customer's
/// minimum long side). Pure: no warnings or UI in VC1.
enum VersionSizeRule {
    /// `max(crop width, crop height)` in pixels of the source, then the export's long edge (the engine never upscales).
    /// Nil when the document can't be read.
    static func longSide(document: String, source: CGSize, export: ExportSettings? = nil) -> Int? {
        sides(document: document, source: source, export: export)?.long
    }

    /// EXP1: both sides of the output, the short one scaled with the long.
    static func sides(document: String, source: CGSize, export: ExportSettings? = nil) -> (long: Int, short: Int)? {
        guard let geometry = EditGeometry(settings: document, source: source) else { return nil }
        let crop = geometry.cropInStraightened
        return scaled(long: max(crop.width, crop.height), short: min(crop.width, crop.height), export: export)
    }

    /// EXP1: a picture's sides after the export's long edge (never upscaled).
    static func scaled(long: CGFloat, short: CGFloat, export: ExportSettings?) -> (long: Int, short: Int) {
        guard let edge = export?.longEdge, edge > 0, CGFloat(edge) < long.rounded() else {
            return (Int(long.rounded()), Int(short.rounded()))
        }
        return (edge, Int((short * CGFloat(edge) / long).rounded()))
    }
}

/// VC1b: the version an editing session, a preview or an export is for. Version 1 ("main") is the sidecar.
struct VersionTarget: Equatable, Sendable {
    var store: VersionStore
    var photo: LicencePhoto
    var id: String

    /// The version as stored now, read off the caller's actor.
    func read() async throws -> PhotoVersion {
        let (store, photo, id) = (store, photo, id)
        return try await Task.detached(priority: .userInitiated) { try store.version(photo, id) }.value
    }
}
