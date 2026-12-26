//
//  EditHistoryFile.swift
//  LightTableKit
//
//  HIST2a: one photo version's edit history as it is kept on this Mac, an LZMA-compressed
//  JSON file (`<image key>~<version id>.lthistory`). steps[0] is the Original (the untouched RAW) and is never trimmed;
//  after it the newest `stepsKept` steps. Every DATA-COMPATIBILITY rule: a version in the file, unknown keys kept at
//  every level (steps and neural strokes matched by `id`), an atomic replace, a newer, unknown-version or unreadable
//  file never rewritten, and a copy (`.v1.bak`) before the first versioned write of a file that had no version.
//  LZMA's large window is the dedupe: near-identical snapshots cost almost nothing, so there is no dedupe code.
//

import CryptoKit
import Foundation

public struct EditHistoryFile: Equatable, Sendable {
    public static let version = 1
    public static let fileExtension = "lthistory"
    /// Steps kept besides the Original (redo steps count).
    public static let stepsKept = 100
    /// The version id of the photo's own sidecar (VC1 passes its own ids later).
    public static let mainVersion = "main"

    public enum Kind: String, Sendable {
        /// steps[0]: the untouched RAW.
        case original
        /// The photo as first opened under HIST2, for a photo edited before (nothing earlier is hidden).
        case before
        case edit
        /// Reset to Original (RST1).
        case reset
        /// A change made outside LightTable ("Changed in Lightroom", "Changed outside LightTable").
        case outside
    }

    public struct Step: Equatable, Sendable {
        public var id: String
        /// A `Kind`'s raw value; a kind a newer build added is kept as it is.
        public var kind: String
        /// Stored when the step is made, so a trimmed history and older builds still name it.
        public var label: String
        /// ISO 8601.
        public var at: String
        public var state: EditState

        public init(id: String = UUID().uuidString.lowercased(), kind: Kind, label: String, at: String, state: EditState) {
            self.init(id: id, kind: kind.rawValue, label: label, at: at, state: state)
        }

        public init(id: String, kind: String, label: String, at: String, state: EditState) {
            (self.id, self.kind, self.label, self.at, self.state) = (id, kind, label, at, state)
        }
    }

    public struct Image: Equatable, Sendable {
        /// The original's sha256 (LicencePhoto.key), else `path:<path>`, else the Loose key.
        public var key: String
        public var paths: [String]

        public init(key: String, paths: [String]) { (self.key, self.paths) = (key, paths) }
    }

    /// What the sidecar was when the history was last written, for the check at open (s.3).
    public struct SidecarHashes: Equatable, Sendable {
        /// The whole file; nil when there was no sidecar.
        public var sha256: String?
        /// LightTable's own part: `lc:settings`, `lt:neuralStrokes`, `lt:superDenoise` (and `lt:grain` when there is one).
        public var lightTable: String

        public init(sha256: String?, lightTable: String) { (self.sha256, self.lightTable) = (sha256, lightTable) }
    }

    public var image: Image
    public var versionID: String
    public var sidecar: SidecarHashes
    public var current: Int
    public var steps: [Step]
    /// The file as read (its JSON), so a rewrite keeps every key this build does not know.
    public var carried: Data?
    /// False for a file read with no `version` key: its first versioned write copies it to `.v1.bak` first.
    public var hadVersion = true

    public init(image: Image, versionID: String = EditHistoryFile.mainVersion, sidecar: SidecarHashes, current: Int, steps: [Step],
                carried: Data? = nil) {
        (self.image, self.versionID, self.sidecar, self.current, self.steps, self.carried) = (image, versionID, sidecar, current, steps, carried)
    }

    // MARK: Sidecar hashes

    public static func hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// The hashes of a sidecar's bytes (nil: there is none). LightTable's part is the three properties as read, so a
    /// change only Lightroom, Bridge or Finder made to the file leaves it as it was.
    public static func hashes(ofSidecar data: Data?) -> SidecarHashes {
        let reader = data.flatMap(SidecarReader.read)
        var own: [Any] = [reader?.lcSettings ?? NSNull(), reader?.ltNeural ?? NSNull(), reader?.ltSuperDenoise ?? NSNull()]
        // G1c: only when there is one, so every hash written before Film Grain is unchanged.
        if let grain = reader?.ltGrain { own.append(grain) }
        let text = (try? JSONSerialization.data(withJSONObject: own, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return SidecarHashes(sha256: data.map(hex), lightTable: hex(text))
    }

    // MARK: Reading

    public enum Reading: Equatable, Sendable {
        /// No file, or an empty one: a history starts.
        case missing
        case history(EditHistoryFile)
        /// A newer or unknown version: read nothing, never written over.
        case newer
        /// Not this format: never written over.
        case unreadable
    }

    public enum Refusal: Error, Equatable {
        case newer
        case unreadable
    }

    public static let newerWords = "Saved history from a newer LightTable is kept as it is."
    public static let unreadableWords = "Saved history for this photo can't be read, so it is kept as it is."

    public static func read(at url: URL) -> Reading {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        guard let data = try? Data(contentsOf: url) else { return .unreadable }
        return read(data)
    }

    /// LZMA-compressed JSON, or the plain JSON (the fixture's form). Missing, empty or whitespace-only: `missing`.
    public static func read(_ data: Data) -> Reading {
        if data.allSatisfy({ $0 == 32 || $0 == 9 || $0 == 10 || $0 == 13 }) { return .missing }
        let json = (try? (data as NSData).decompressed(using: .lzma) as Data) ?? data
        guard let object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else { return .unreadable }
        var hadVersion = true
        if let raw = object["version"] {
            guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue == number.doubleValue.rounded(), let whole = Int(exactly: number.doubleValue) else { return .newer }
            if whole > version { return .newer }
            guard whole == version else { return .unreadable }
        } else {
            hadVersion = false
        }
        guard let imageObject = object["image"] as? [String: Any], let key = imageObject["key"] as? String,
              let sidecarObject = object["sidecar"] as? [String: Any], let lightTable = sidecarObject["lightTable"] as? String,
              let current = (object["current"] as? NSNumber)?.intValue, let list = object["steps"] as? [[String: Any]], !list.isEmpty,
              list.indices.contains(current) else { return .unreadable }
        var steps: [Step] = []
        for item in list {
            guard let step = step(item) else { return .unreadable }
            steps.append(step)
        }
        var file = EditHistoryFile(image: Image(key: key, paths: imageObject["paths"] as? [String] ?? []),
                                   versionID: object["versionID"] as? String ?? mainVersion,
                                   sidecar: SidecarHashes(sha256: sidecarObject["sha256"] as? String, lightTable: lightTable),
                                   current: current, steps: steps, carried: json)
        file.hadVersion = hadVersion
        return .history(file)
    }

    private static func step(_ object: [String: Any]) -> Step? {
        guard let id = object["id"] as? String, let kind = object["kind"] as? String, let controls = object["controls"] as? [String: Any],
              let state = state(object, controls: controls) else { return nil }
        return Step(id: id, kind: kind, label: object["label"] as? String ?? "", at: object["at"] as? String ?? "", state: state)
    }

    private static func state(_ object: [String: Any], controls: [String: Any]) -> EditState? {
        guard let base = numbers(controls["base"]), let overrides = numbers(controls["overrides"]),
              let baseProfile = controls["baseProfile"] as? String else { return nil }
        var neural: [NeuralStroke] = []
        if let strokes = object["neural"] {
            guard let list = strokes as? [Any], let data = try? JSONSerialization.data(withJSONObject: list),
                  let decoded = try? JSONDecoder().decode([NeuralStroke].self, from: data) else { return nil }
            neural = decoded
        }
        let denoise = (object["superDenoise"] as? [String: Any]).map(SuperDenoiseSettings.settings) ?? SuperDenoiseSettings()
        // G1c: a step's Film Grain this build can't read is none; the step's own text is carried on a rewrite.
        let grain = (object["grain"] as? [String: Any]).flatMap(GrainSettings.settings)
        let settings = EditSettings(base: base, overrides: overrides, baseProfile: baseProfile, profileEdit: controls["profileEdit"] as? String)
        return EditState(document: object["document"] as? String, controls: settings, neural: neural, superDenoise: denoise, grain: grain)
    }

    private static func numbers(_ value: Any?) -> [String: Double]? {
        guard let object = value as? [String: Any] else { return value == nil ? [:] : nil }
        var out: [String: Double] = [:]
        for (key, value) in object {
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            out[key] = number.doubleValue
        }
        return out
    }

    // MARK: Writing

    /// The JSON this file writes: its own fields laid over the file as read, so every key this build does not know stays
    /// (at the top, in `image`, `sidecar`, each step by `id`, its `controls`, `superDenoise` and `grain`, and each neural stroke by
    /// `id`).
    public func json() -> Data {
        let old = carried.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
        let oldSteps = Dictionary((old["steps"] as? [[String: Any]] ?? []).compactMap { step in (step["id"] as? String).map { ($0, step) } },
                                  uniquingKeysWith: { first, _ in first })
        var top: [String: Any] = [
            "version": Self.version,
            "image": Self.carry(["key": image.key, "paths": image.paths], over: old["image"]),
            "versionID": versionID,
            "sidecar": Self.carry(["sha256": sidecar.sha256 ?? NSNull(), "lightTable": sidecar.lightTable], over: old["sidecar"]),
            "current": current,
            "steps": steps.map { Self.object($0, over: oldSteps[$0.id]) },
        ]
        top = Self.carry(top, over: old)
        return (try? JSONSerialization.data(withJSONObject: top, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    /// The bytes on disk: `json()` compressed with LZMA.
    public func compressed() throws -> Data { try (json() as NSData).compressed(using: .lzma) as Data }

    /// Writes `file` at `url` by atomic replace (its folder made when missing), or refuses: what is there now is read
    /// first, and a newer, unknown-version or unreadable file is never written over. A file with no version is copied
    /// once to `<name>.v1.bak` before this first versioned write.
    public static func write(_ file: EditHistoryFile, to url: URL) throws {
        let fm = FileManager.default
        switch read(at: url) {
        case .newer: throw Refusal.newer
        case .unreadable: throw Refusal.unreadable
        case let .history(existing) where !existing.hadVersion:
            let backup = url.appendingPathExtension("v1.bak")
            if let bytes = try? Data(contentsOf: url) {
                do { try bytes.write(to: backup, options: .withoutOverwriting) } catch CocoaError.fileWriteFileExists {}
            }
        case .history, .missing: break
        }
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try file.compressed().write(to: url, options: .atomic)
    }

    private static func object(_ step: Step, over old: [String: Any]?) -> [String: Any] {
        var controls: [String: Any] = ["base": step.state.controls.base, "overrides": step.state.controls.overrides,
                                       "baseProfile": step.state.controls.baseProfile]
        if let pick = step.state.controls.profileEdit { controls["profileEdit"] = pick }
        let oldStrokes = Dictionary((old?["neural"] as? [[String: Any]] ?? []).compactMap { stroke in (stroke["id"] as? String).map { ($0, stroke) } },
                                    uniquingKeysWith: { first, _ in first })
        var out: [String: Any] = [
            "id": step.id, "kind": step.kind, "label": step.label, "at": step.at,
            "controls": carry(controls, over: old?["controls"], known: ["base", "overrides", "baseProfile", "profileEdit"]),
            "neural": step.state.neural.map { stroke(json: $0, over: oldStrokes[$0.id]) },
            "superDenoise": carry(["on": step.state.superDenoise.on, "amount": step.state.superDenoise.amount], over: old?["superDenoise"]),
        ]
        if let document = step.state.document { out["document"] = document }
        if let grain = step.state.grain {
            out["grain"] = carry(grain.stored, over: old?["grain"])
        } else if let kept = old?["grain"] as? [String: Any], GrainSettings.settings(kept) == nil {
            // A newer build's Film Grain on this step: kept as it is, never dropped.
            out["grain"] = kept
        }
        return carry(out, over: old, known: ["id", "kind", "label", "at", "document", "controls", "neural", "superDenoise", "grain"])
    }

    private static let strokeKeys: Set<String> = ["id", "points", "size", "feather", "engine", "model", "basis", "rect", "settingsHash", "under", "created"]

    private static func stroke(json stroke: NeuralStroke, over old: [String: Any]?) -> [String: Any] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(stroke), var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
        object["model"] = carry(object["model"] as? [String: Any] ?? [:], over: old?["model"])
        object["basis"] = carry(object["basis"] as? [String: Any] ?? [:], over: old?["basis"])
        return carry(object, over: old, known: strokeKeys)
    }

    /// `new` over the keys of `old` it does not name. With `known`, a known key `new` leaves out is taken off (a value
    /// that is now nil), never carried from `old`.
    private static func carry(_ new: [String: Any], over old: Any?, known: Set<String>? = nil) -> [String: Any] {
        guard let old = old as? [String: Any] else { return new }
        var out = old.filter { known?.contains($0.key) != true }
        for (key, value) in new { out[key] = value }
        return out
    }
}
