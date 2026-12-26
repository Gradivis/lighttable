//
//  FinalsSync.swift
//  LightTable
//
//  Alpha 46: whether each final is current. LightTable records every final it exports in
//  the photoshoot's finals.json (beside picks.json): the original and its sidecar as they were (size and time), which
//  app held the edits, and the final as written. A final it made is current while none of those has changed, and stale
//  once the original or its edits have. A final it did not make (the Lightroom plugin's, or one put there by hand) is
//  judged by time only: stale when its original or sidecar is newer than it, else unknown, and Update finals never
//  touches it. Sidecars are only ever read.
//

import CryptoKit
import Foundation
import LightTableKit
import Observation

/// The app that holds an original's edits, by its sidecar.
/// A file as LightTable can tell it has changed without reading it: its size and its modification time.
struct FileStamp: Equatable {
    var size: Int64
    var modified: Double

    static func of(_ url: URL?) -> FileStamp? {
        guard let url, let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.int64Value, let date = attributes[.modificationDate] as? Date else { return nil }
        return FileStamp(size: size, modified: date.timeIntervalSince1970)
    }

    /// The same size, and the same time to the millisecond (a Double read back from JSON may differ in its last bits).
    func same(_ other: FileStamp?) -> Bool {
        guard let other else { return false }
        return other.size == size && abs(other.modified - modified) < 0.001
    }
}

/// One final in finals.json.
struct FinalRecord: Equatable {
    enum Source: String {
        /// Exported by LightTable (Export to Finals or Update finals).
        case lightTable = "lighttable"
        /// Found in Finals by Update finals, made by something else; recorded so, never touched.
        case unknown
        /// LT-EXPORT-ROWS: made by the Export sheet into a Finals folder (or recorded so by record_unrecorded_finals):
        /// its original and version are known, it is judged like LightTable's, and Update finals never makes it again.
        /// A build from before reads it as `unknown`.
        case export
    }

    /// Keys relative to the working copy, like picks.json and originals.json, so they survive the working copy moving.
    var original: String
    var originalStamp: FileStamp
    var sidecar: String?
    var sidecarStamp: FileStamp?
    var edits: EditApp
    var exported: Date
    var engine: String
    var finalStamp: FileStamp
    var source: Source
    /// Alpha 47: when "Adopt existing finals" recorded a final made before LightTable kept records, else nil.
    var adopted: Date?
    /// Alpha 70: what the final was made with, when known (the slice that embeds the engine fills them); else nil.
    var settingsHash: String?
    var engineVersion: String?
    var process: Int?
    /// VC1b: the version 2+ the final was made from (its id in versions.json); nil for version 1, the sidecar.
    var version: String?
    /// LT-EXPORT-ROWS: how the Export sheet made the final (ExportSettings.Format's name, the long edge, nil for full
    /// size, the bit depth, the quality for JPEG and JPEG XL); nil for every other row.
    var format: String?
    var longEdge: Int?
    var bitDepth: Int?
    var quality: Int?

    /// The keys written only when set, and cleared when a row without them replaces one with them.
    static let exportKeys = ["format", "longEdge", "bitDepth", "quality"]

    private static let dates: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    var json: [String: Any] {
        var json: [String: Any] = ["original": original, "originalSize": originalStamp.size, "originalModified": originalStamp.modified,
         "sidecar": sidecar ?? NSNull(), "sidecarSize": sidecarStamp?.size ?? NSNull(), "sidecarModified": sidecarStamp?.modified ?? NSNull(),
         "edits": edits.rawValue, "exported": Self.dates.string(from: exported), "engine": engine,
         "finalSize": finalStamp.size, "finalModified": finalStamp.modified, "source": source.rawValue]
        // Only when adopted, so a record from before alpha 47 is written in the same shape; kept once set.
        if let adopted { json["adopted"] = Self.dates.string(from: adopted) }
        // Alpha 70: the same, so a row from before alpha 70 is written exactly as it was.
        if let settingsHash { json["settingsHash"] = settingsHash }
        if let engineVersion { json["engineVersion"] = engineVersion }
        if let process { json["process"] = process }
        // VC1b: the same, so a version 1 row is written exactly as before.
        if let version { json["version"] = version }
        // LT-EXPORT-ROWS: the same, so every other row is written exactly as before.
        if let format { json["format"] = format }
        if let longEdge { json["longEdge"] = longEdge }
        if let bitDepth { json["bitDepth"] = bitDepth }
        if let quality { json["quality"] = quality }
        return json
    }

    init(original: String, originalStamp: FileStamp, sidecar: String?, sidecarStamp: FileStamp?, edits: EditApp, exported: Date,
         engine: String, finalStamp: FileStamp, source: Source) {
        (self.original, self.originalStamp, self.sidecar, self.sidecarStamp) = (original, originalStamp, sidecar, sidecarStamp)
        (self.edits, self.exported, self.engine, self.finalStamp, self.source) = (edits, exported, engine, finalStamp, source)
    }

    init?(json j: [String: Any]) {
        func stamp(_ key: String) -> FileStamp? {
            guard let size = (j[key + "Size"] as? NSNumber)?.int64Value, let modified = (j[key + "Modified"] as? NSNumber)?.doubleValue else { return nil }
            return FileStamp(size: size, modified: modified)
        }
        guard let original = j["original"] as? String, let originalStamp = stamp("original"), let finalStamp = stamp("final") else { return nil }
        self.init(original: original, originalStamp: originalStamp, sidecar: j["sidecar"] as? String, sidecarStamp: stamp("sidecar"),
                  edits: (j["edits"] as? String).flatMap(EditApp.init) ?? .none,
                  exported: (j["exported"] as? String).flatMap(Self.dates.date) ?? .distantPast, engine: j["engine"] as? String ?? "",
                  finalStamp: finalStamp, source: (j["source"] as? String).flatMap(Source.init) ?? .unknown)
        adopted = (j["adopted"] as? String).flatMap(Self.dates.date)
        settingsHash = j["settingsHash"] as? String
        engineVersion = j["engineVersion"] as? String
        process = (j["process"] as? NSNumber)?.intValue
        version = j["version"] as? String
        format = j["format"] as? String
        longEdge = (j["longEdge"] as? NSNumber)?.intValue
        bitDepth = (j["bitDepth"] as? NSNumber)?.intValue
        quality = (j["quality"] as? NSNumber)?.intValue
    }
}

/// finals.json, beside photoshoot.json and picks.json: `{"version": 1, "photoshoot": <id>, "finals": {<final name>: …}}`.
enum FinalsRecord {
    static let fileName = "finals.json"
    static let version = 1

    struct Contents {
        var records: [String: FinalRecord] = [:]
        /// Written by a newer LightTable: nothing in it is trusted, and it is never rewritten.
        var newer = false
        /// Alpha 61: which finals have an original and which originals have a final, as last found.
        var matching: FinalsMatching?
    }

    struct Newer: LocalizedError {
        var errorDescription: String? { "finals.json was written by a newer LightTable, so it was left as it is" }
    }

    /// FV2: the record file of the finals in `finals` (finals-v2.json for V2 Finals); finals.json when nil.
    static func url(in folder: URL, finals: URL? = nil) -> URL {
        RecordStore.url(FinalsVersions.recordsFileName(for: finals), in: folder)
    }

    static func read(in folder: URL, finals: URL? = nil) -> Contents {
        var json: [String: Any]?
        var error: NSError?
        let url = url(in: folder, finals: finals)
        FileReads.note(url)
        // Alpha 54 review A: still downloading is as untrusted as newer: shown as nothing, never written over.
        if JSONFile.stillDownloading(url) { return Contents(newer: true) }
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { json = JSONFile.read($0) }
        guard let json else { return Contents() }
        // Alpha 47: a version that is not a number is as untrusted as a newer one.
        if JSONFile.refusal(json, name: fileName, current: version) != nil { return Contents(newer: true) }
        let finals = json["finals"] as? [String: Any] ?? [:]
        return Contents(records: finals.compactMapValues { ($0 as? [String: Any]).flatMap(FinalRecord.init(json:)) },
                        matching: (json["matching"] as? [String: Any]).map(FinalsMatching.init(json:)))
    }

    /// FV2: every record of the photoshoot's finals, finals.json's and then V2 Finals' (finals-v2.json), for finals that
    /// left their folder (Historical Edits). A V2 record wins a name both have.
    static func allRecords(in folder: URL) -> [String: FinalRecord] {
        let v2 = folder.appending(path: FinalsVersions.v2, directoryHint: .isDirectory)
        return read(in: folder).records.merging(read(in: folder, finals: v2).records) { $1 }
    }

    /// Records finals by coordinated, atomic replace: other finals, keys this version does not know (in the file and in
    /// each entry) are kept. Refuses a file from a newer LightTable or one that can't be read.
    static func write(_ records: [String: FinalRecord], in folder: URL, finals: URL? = nil, photoshoot: String) throws {
        try JSONFile.write(url(in: folder, finals: finals), version: version) { old in
            var out = old
            var finals = old["finals"] as? [String: Any] ?? [:]
            for (name, record) in records {
                var merged = (finals[name] as? [String: Any] ?? [:]).merging(record.json) { $1 }
                // S2 review: a record that says nothing of what made the final (adopted, or made without a readable sidecar)
                // must not keep an older row's hash, or Update finals could replace a final it should leave alone.
                if record.settingsHash == nil || record.engineVersion == nil {
                    for key in ["settingsHash", "engineVersion", "process"] where record.json[key] == nil { merged[key] = nil }
                }
                // MCP-SWAP-FINALS: a main row never keeps an older row's version id.
                if record.version == nil { merged["version"] = nil }
                // LT-EXPORT-ROWS: nor an older export's format, size, depth or quality.
                for key in FinalRecord.exportKeys where record.json[key] == nil { merged[key] = nil }
                finals[name] = merged
            }
            out["version"] = version
            out["photoshoot"] = photoshoot
            out["finals"] = finals
            return out
        }
    }

    /// S2: what decides how a final looks, from its sidecar: "lc:" and 12 hex of the `lc:settings` text, "crs:" and the
    /// `crs:` adjustments' digest, or "none" (no sidecar, or one with no develop settings). Nil when the sidecar can't
    /// be read, so the stamp rule keeps judging that final. G1c: Film Grain (`lt:grain`) adds ` grain:` and 12 hex of its
    /// text, only when there is one, so every hash recorded before it is unchanged.
    static func settingsHash(sidecar: URL?) -> String? {
        guard let sidecar else { return "none" }
        guard let reader = SidecarReader.read(sidecar) else { return nil }
        let grain = reader.ltGrain.map { " grain:" + hex12($0) } ?? ""
        if let text = reader.lcSettings, !text.isEmpty { return "lc:" + hex12(text) + grain }
        // AlreadyApplied adjustments are exported unedited (LightCraft.sidecarProblem), so they count as none.
        return (reader.crsAdjustments && !reader.crsAlreadyApplied ? "crs:" + reader.crsDigest : "none") + grain
    }

    private static func hex12(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// The original and its sidecar as they are now; the final's own stamp is filled in once it is written.
    static func entry(for original: URL, workingCopy: URL, source: FinalRecord.Source) -> FinalRecord {
        let sidecar = LightCraft.sidecar(of: original)
        return FinalRecord(original: Originals.key(original, in: workingCopy), originalStamp: .of(original) ?? FileStamp(size: 0, modified: 0),
                           sidecar: sidecar.map { Originals.key($0, in: workingCopy) }, sidecarStamp: .of(sidecar),
                           edits: LightCraft.editApp(sidecar), exported: .now, engine: source == .lightTable ? "lightcraft-cli" : "unknown",
                           finalStamp: FileStamp(size: 0, modified: 0), source: source)
    }
}

enum FinalState: Equatable {
    case current, stale, unknown
}

struct FinalStatus: Equatable {
    /// The original the final is made from, when it can be found.
    var original: URL?
    var state: FinalState
    var madeByLightTable: Bool
    /// VC1c: the version 2+ the final was made from (finals.json's `version`), else nil.
    var version: String? = nil
    /// ALT-FINALS-UPDATE: that version as it is now, when it is still live: what Update finals remakes the final from.
    var madeFrom: PhotoVersion? = nil
    /// MCP-SWAP-FINALS: the version (VersionFile.mainID for main) whose look this final shows now after a make main swap,
    /// when its record still names the other one; Update finals records it so instead of remaking the final.
    var swappedTo: String? = nil
    /// LT-EXPORT-ROWS: made by the Export sheet (an `export` row the final still matches): Update finals never makes it.
    var madeByExport = false
}

enum FinalsSync {
    /// ALT-FINALS-UPDATE: an original's live version 2+, by its id; nil for none (deleted, or versions can't be kept).
    typealias VersionFinder = (URL, String) -> PhotoVersion?

    /// The photoshoot's versions.json, read once and only when a final made from a version asks.
    static func versionFinder(shootFolder: URL, workingCopy: URL) -> VersionFinder {
        var loaded: (lookup: VersionLookup, contents: VersionStore.Contents?)?
        return { original, id in
            if loaded == nil {
                let lookup = VersionLookup.photoshoot(shootFolder, workingCopy: workingCopy, index: OriginalsIndex.read(in: shootFolder))
                loaded = (lookup, lookup.store?.read())
            }
            guard let loaded, let contents = loaded.contents else { return nil }
            return contents.image(loaded.lookup.identify(original)).versions[id]
        }
    }

    /// Every final directly in the Finals folder, by name.
    static func statuses(finalsFolder: URL, workingCopy: URL, records: [String: FinalRecord], versions: VersionFinder? = nil) -> [String: FinalStatus] {
        let top = finalsFolder.standardizedFileURL.path
        let finals = Originals.list(finalsFolder.path).files.filter { $0.deletingLastPathComponent().standardizedFileURL.path == top }
        return statuses(finals: finals, originals: Originals.list(workingCopy.path).files, workingCopy: workingCopy, records: records, versions: versions)
    }

    static func statuses(finals: [URL], originals: [URL], workingCopy: URL, records: [String: FinalRecord],
                         versions: VersionFinder? = nil) -> [String: FinalStatus] {
        let match = Self.matcher(originals: originals, workingCopy: workingCopy, finalsFolder: finals.first?.deletingLastPathComponent())
        var out: [String: FinalStatus] = [:]
        for final in finals {
            let name = final.lastPathComponent
            let stamp = FileStamp.of(final)
            if let record = records[name], record.source == .export, record.finalStamp.same(stamp) {
                out[name] = exportStatus(record, made: stamp, workingCopy: workingCopy, versions: versions)
                continue
            }
            if let record = records[name], record.source == .lightTable, record.finalStamp.same(stamp) {
                let original = workingCopy.appending(path: record.original)
                // VC1b: a version's final is never judged by the sidecar (version 1's edit). ALT-FINALS-UPDATE: it is
                // judged by its own version's settings hash, as version 1's is by the sidecar's; unknown (left alone)
                // when that version is gone or can't be read.
                if let version = record.version, version != VersionFile.mainID {
                    let found = FileManager.default.fileExists(atPath: original.path)
                    let live = found ? versions?(original, version) : nil
                    var state = FinalState.unknown
                    if let live, let recorded = record.settingsHash, let engine = record.engineVersion {
                        let unchanged = record.originalStamp.same(.of(original)) && engine == PreviewKey.engineVersion && live.edit.settingsHash == recorded
                        state = unchanged ? .current : .stale
                    }
                    out[name] = FinalStatus(original: found ? original : nil, state: state, madeByLightTable: true, version: version, madeFrom: live)
                    continue
                }
                guard FileManager.default.fileExists(atPath: original.path) else {
                    out[name] = FinalStatus(original: nil, state: .unknown, madeByLightTable: true)
                    continue
                }
                let sidecar = LightCraft.sidecar(of: original)
                let originalSame = record.originalStamp.same(.of(original))
                let unchanged: Bool
                // S2: a final that recorded what made it is stale exactly when the original, its develop settings or the
                // engine changed, so a re-save of an unchanged sidecar is not. Old rows, and a sidecar that can't be
                // read now, keep the stamp rule.
                if let recorded = record.settingsHash, let engine = record.engineVersion, let now = FinalsRecord.settingsHash(sidecar: sidecar) {
                    unchanged = originalSame && engine == PreviewKey.engineVersion && now == recorded
                } else {
                    unchanged = originalSame
                        && record.sidecar == sidecar.map { Originals.key($0, in: workingCopy) }
                        && (sidecar == nil || record.sidecarStamp?.same(.of(sidecar)) == true)
                }
                out[name] = FinalStatus(original: original, state: unchanged ? .current : .stale, madeByLightTable: true)
            } else {
                let original = match(final.lastPathComponent)
                var state = FinalState.unknown
                if let original, let made = stamp?.modified {
                    let newest = [FileStamp.of(original), FileStamp.of(LightCraft.sidecar(of: original))].compactMap { $0?.modified }.max() ?? 0
                    if newest > made { state = .stale }
                }
                out[name] = FinalStatus(original: original, state: state, madeByLightTable: false)
            }
        }
        swaps(in: &out, records: records, versions: versions)
        return out
    }

    /// LT-EXPORT-ROWS: a final the Export sheet made, from its row's original (never the matcher). With what made it
    /// recorded it is judged as LightTable's are (its version's hash, else the sidecar's); a row the backfill wrote has no
    /// hash and is judged by time, as a final LightTable did not make: stale when its original or sidecar is newer.
    private static func exportStatus(_ record: FinalRecord, made: FileStamp?, workingCopy: URL, versions: VersionFinder?) -> FinalStatus {
        let original = workingCopy.appending(path: record.original)
        guard FileManager.default.fileExists(atPath: original.path) else {
            return FinalStatus(original: nil, state: .unknown, madeByLightTable: false, version: record.version, madeByExport: true)
        }
        var state = FinalState.unknown
        if let recorded = record.settingsHash, let engine = record.engineVersion {
            let now: String? = if let version = record.version, version != VersionFile.mainID {
                versions?(original, version)?.edit.settingsHash
            } else {
                FinalsRecord.settingsHash(sidecar: LightCraft.sidecar(of: original))
            }
            if let now {
                state = record.originalStamp.same(.of(original)) && engine == PreviewKey.engineVersion && now == recorded ? .current : .stale
            }
        } else if let made = made?.modified {
            let newest = [FileStamp.of(original), FileStamp.of(LightCraft.sidecar(of: original))].compactMap { $0?.modified }.max() ?? 0
            if newest > made { state = .stale }
        }
        return FinalStatus(original: original, state: state, madeByLightTable: false, version: record.version, madeByExport: true)
    }

    /// MCP-SWAP-FINALS: main's `lc:` hash and a version's `v:` hash are both 12 hex of the
    /// same document text (and ` grain:` and its 12 hex), so the part after the prefix is the look itself; nil for any
    /// other kind of hash (`crs:`, "none"), which no version can share.
    static func look(_ hash: String?) -> String? {
        guard let hash else { return nil }
        for prefix in ["lc:", "v:"] where hash.hasPrefix(prefix) { return String(hash.dropFirst(prefix.count)) }
        return nil
    }

    /// MCP-SWAP-FINALS: a make main swap moves each look to the other's id, so two finals of one original that are stale
    /// only because each one's recorded look is now exactly the other's version's (and the original and engine are as
    /// recorded) are current, each made from the other version. Only a true swap of two finals counts: a look that
    /// moved with no final going the other way is remade as before, so main's final is never silently moved away.
    private static func swaps(in out: inout [String: FinalStatus], records: [String: FinalRecord], versions: VersionFinder?) {
        struct Made { var name: String, original: URL, version: String, look: String }
        var made: [Made] = []
        for (name, status) in out where status.state == .stale && status.madeByLightTable {
            guard let record = records[name], let original = status.original, record.engineVersion == PreviewKey.engineVersion,
                  record.originalStamp.same(.of(original)), let recorded = look(record.settingsHash) else { continue }
            made.append(Made(name: name, original: original, version: record.version ?? VersionFile.mainID, look: recorded))
        }
        guard made.count > 1 else { return }
        var live: [String: String?] = [:]
        func liveLook(_ original: URL, _ version: String) -> String? {
            let key = original.standardizedFileURL.path + "\n" + version
            if let known = live[key] { return known }
            let now = version == VersionFile.mainID ? look(FinalsRecord.settingsHash(sidecar: LightCraft.sidecar(of: original)))
                : look(versions?(original, version)?.edit.settingsHash)
            live[key] = now
            return now
        }
        for a in made {
            let path = a.original.standardizedFileURL.path
            guard let b = made.first(where: { $0.original.standardizedFileURL.path == path && $0.version != a.version
                && liveLook(a.original, $0.version) == a.look && liveLook(a.original, a.version) == $0.look }) else { continue }
            let main = b.version == VersionFile.mainID
            out[a.name] = FinalStatus(original: a.original, state: .current, madeByLightTable: true, version: main ? nil : b.version,
                                      madeFrom: main ? nil : versions?(a.original, b.version), swappedTo: b.version)
        }
    }

    /// MCP-SWAP-FINALS: a final's record as made from `version` (VersionFile.mainID for main): its id, and its hash in
    /// that version's own form, so it is judged current by it from now on.
    static func relabelled(_ record: FinalRecord, to version: String) -> FinalRecord {
        var out = record
        let main = version == VersionFile.mainID
        out.version = main ? nil : version
        out.settingsHash = look(record.settingsHash).map { (main ? "lc:" : "v:") + $0 }
        return out
    }

    /// Alpha 47: the original a final not recorded by LightTable is made from, by the final's name. First the original
    /// at the same path in the working copy, less its extension (a final `IMG_1.jpg` and an original `IMG_1.CR2` at the
    /// top); else by stem, but only when every original of that stem is in one folder (one photo, or a raw and its camera
    /// JPEG, where the raw wins, the pair rule); two capture-date folders each with an `IMG_1` give no match (unknown).
    /// Alpha 61: unless the final in `finalsFolder` has a capture time to the second that the originals of that stem in
    /// exactly one of those folders share (a camera's file numbers running over between days).
    static func matcher(originals: [URL], workingCopy: URL, finalsFolder: URL? = nil) -> (String) -> URL? {
        let rawFirst = originals.sorted { (LightCraft.isRaw($0) ? 0 : 1, $0.path) < (LightCraft.isRaw($1) ? 0 : 1, $1.path) }
        var byPath: [String: URL] = [:], byStem: [String: [URL]] = [:]
        for original in rawFirst {
            let key = (Originals.key(original, in: workingCopy) as NSString).deletingPathExtension.lowercased()
            if byPath[key] == nil { byPath[key] = original }
            byStem[original.deletingPathExtension().lastPathComponent.lowercased(), default: []].append(original)
        }
        let longestFirst = byStem.keys.sorted { $0.count > $1.count }
        return { name in
            let stem = (name as NSString).deletingPathExtension.lowercased()
            if let exact = byPath[stem] { return exact }
            func folders(_ urls: [URL]) -> Int { Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL.path }).count }
            guard let candidates = byStem[stem] ?? tokenStem(in: stem, longestFirst: longestFirst).flatMap({ byStem[$0] }) else { return nil }
            if folders(candidates) == 1 { return candidates.first }
            guard let finalsFolder, let taken = captureSecond(finalsFolder.appending(path: name)) else { return nil }
            let same = candidates.filter { captureSecond($0) == taken }
            return folders(same) == 1 ? same.first : nil
        }
    }

    /// Alpha 62: Lightroom names an export with a prefix and the raw's name ("Nova Nights 5DM39758.jpeg"), sometimes with
    /// a trailing "-Edit" or "-2". The longest original stem found in the final's stem as a whole token (a space,
    /// underscore, hyphen or either end on both sides, so IMG_1 is never found inside IMG_10); two different stems of
    /// that length (a final naming two photos) give none.
    static func tokenStem(in finalStem: String, longestFirst stems: [String]) -> String? {
        let delimiters: Set<Character> = [" ", "_", "-"]
        func isToken(_ stem: String) -> Bool {
            var from = finalStem.startIndex
            while let range = finalStem.range(of: stem, range: from..<finalStem.endIndex) {
                let before = range.lowerBound == finalStem.startIndex || delimiters.contains(finalStem[finalStem.index(before: range.lowerBound)])
                let after = range.upperBound == finalStem.endIndex || delimiters.contains(finalStem[range.upperBound])
                if before && after { return true }
                from = finalStem.index(after: range.lowerBound)
            }
            return false
        }
        guard let found = stems.first(where: isToken) else { return nil }
        let rivals = stems.filter { $0.count == found.count && $0 != found && isToken($0) }
        return rivals.isEmpty ? found : nil
    }

    /// The camera's capture time to the second, which an export keeps with its metadata.
    private static func captureSecond(_ url: URL) -> String? {
        CaptureFacts.read(url).captured.map { String($0.prefix(19)) }
    }

    /// How many of the finals named (all with nil) are out of date: what Update finals has to act on or say. The Export
    /// sheet's finals are left out (LT-EXPORT-ROWS): Update finals never makes them.
    static func staleCount(_ statuses: [String: FinalStatus], only: Set<String>?) -> Int {
        staleKeys(statuses, only: only).count
    }

    /// BATCH6: the same finals by name, sorted, for the Vault page's out-of-date list.
    static func staleKeys(_ statuses: [String: FinalStatus], only: Set<String>?) -> [String] {
        statuses.filter { $0.value.state == .stale && !$0.value.madeByExport && (only?.contains($0.key) ?? true) }.keys
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    struct Plan: Equatable {
        /// Originals to export again with LightCraft, by path.
        var export: [URL] = []
        var notes: [String] = []
        /// FV2: the stale final each `export` entry replaces, by name, in the same order.
        var names: [String] = []
        /// ALT-FINALS-UPDATE: the version each final made from a version 2+ is remade from, by the final's name.
        var versions: [String: PhotoVersion] = [:]
        /// MCP-SWAP-FINALS: finals a make main swap left showing the other version, by name, and that version's id: only
        /// their records change. Every one, whatever `only` names, so a swapped pair is never half recorded.
        var relabel: [String: String] = [:]
    }

    /// What Update finals does with the stale finals named: those LightTable made from LightCraft edits (or none) are
    /// exported again; those whose edits are Lightroom's are left for the plugin, with one note; those LightTable did
    /// not make are left as they are, each with a note. LT-EXPORT-ROWS: those the Export sheet made are never made again,
    /// with one note for them all.
    static func plan(_ statuses: [String: FinalStatus], only: Set<String>?) -> Plan {
        var plan = Plan()
        var lightroom = 0
        var exportSheet = 0
        for (name, status) in statuses {
            if let version = status.swappedTo { plan.relabel[name] = version }
        }
        for (name, status) in statuses.sorted(by: { $0.key < $1.key }) where status.state == .stale && (only?.contains(name) ?? true) {
            if status.madeByExport { exportSheet += 1; continue }
            guard let original = status.original else { continue }
            if let version = status.madeFrom {
                plan.export.append(original)
                plan.names.append(name)
                plan.versions[name] = version
            } else if LightCraft.editApp(LightCraft.sidecar(of: original)) == .lightroom {
                lightroom += 1
            } else if status.madeByLightTable {
                plan.export.append(original)
                plan.names.append(name)
            } else {
                plan.notes.append("\(name) wasn't made by LightTable, so it was left as it is")
            }
        }
        if lightroom > 0 { plan.notes.insert(lightroomNote(lightroom), at: 0) }
        if exportSheet > 0 { plan.notes.append(exportSheetNote(exportSheet)) }
        let sorted = zip(plan.export, plan.names).sorted { ($0.0.path, $0.1) < ($1.0.path, $1.1) }
        (plan.export, plan.names) = (sorted.map(\.0), sorted.map(\.1))
        return plan
    }

    static func exportSheetNote(_ count: Int) -> String {
        count == 1 ? "1 final made with the Export sheet is out of date: export it again"
            : "\(count) finals made with the Export sheet are out of date: export them again"
    }

    static func lightroomNote(_ count: Int) -> String {
        (count == 1 ? "1 final made in Lightroom is" : "\(count) finals made in Lightroom are")
            + " out of date: in Lightroom choose Library › Plug-in Extras › Export LightTable collection to Finals"
    }
}

/// Alpha 47: the harmonising pass's one-time step. Finals made by alphas 42 to 45 (or by
/// hand, or by the Lightroom plugin) have no LightTable record, so Update finals leaves them alone. Adopting records
/// them as LightTable's, so Update finals may export them again when their original or edits change. A final whose
/// LightTable record it no longer matches (replaced since, or made just before a crash) may be adopted too. Only finals that
/// match one original (FinalsSync.matcher) and either have edits (a sidecar with LightCraft or Lightroom settings) or are
/// newer than their original are adopted; the finals, originals and sidecars themselves are only read.
enum FinalsAdoption {
    static func plan(finalsFolder: URL, workingCopy: URL, shootFolder: URL, now: Date = .now) -> [String: FinalRecord] {
        let contents = FinalsRecord.read(in: shootFolder, finals: finalsFolder)
        guard !contents.newer else { return [:] }
        let statuses = FinalsSync.statuses(finalsFolder: finalsFolder, workingCopy: workingCopy, records: contents.records)
        var out: [String: FinalRecord] = [:]
        // Not made by LightTable as it is now: no record, an "unknown" one, or a LightTable record the final no longer
        // matches (replaced by the plugin, or made just before a crash and not yet recorded).
        for (name, status) in statuses where !status.madeByLightTable && !status.madeByExport {
            // LT-EXPORT-ROWS: an Export sheet row stays one, and only JPEG finals are LightTable's to make again.
            guard contents.records[name]?.source != .export, ["jpg", "jpeg"].contains((name as NSString).pathExtension.lowercased()) else { continue }
            guard let original = status.original, let finalStamp = FileStamp.of(finalsFolder.appending(path: name)),
                  let originalStamp = FileStamp.of(original) else { continue }
            var entry = FinalsRecord.entry(for: original, workingCopy: workingCopy, source: .lightTable)
            guard entry.edits != .none || finalStamp.modified > originalStamp.modified else { continue }
            (entry.finalStamp, entry.exported, entry.engine, entry.adopted) = (finalStamp, Date(timeIntervalSince1970: finalStamp.modified), "adopted", now)
            // Review fix: recorded as up to date with the real stamps, even when older than its original or edits, so
            // adopting never makes Update finals replace a final (it may hold retouching LightTable can't redo).
            out[name] = entry
        }
        return out
    }

    /// Records the planned finals in finals.json; nothing else is written.
    static func adopt(_ records: [String: FinalRecord], in shootFolder: URL, finals: URL? = nil, photoshoot: String) throws {
        guard !records.isEmpty else { return }
        try FinalsRecord.write(records, in: shootFolder, finals: finals, photoshoot: photoshoot)
    }

    /// What the confirmation says before anything is written.
    /// What the confirmation says before anything is written (review fix: true for finals older than their originals).
    static func question(_ records: [String: FinalRecord], newer: Bool = false) -> String {
        if newer { return "finals.json was written by a newer LightTable, so nothing can be adopted here." }
        let count = records.count
        guard count > 0 else {
            return "No finals here need adopting: each is LightTable's already, or doesn't match one original with edits or an earlier time."
        }
        let one = count == 1
        var text = "\(count) final\(one ? "" : "s") in the Finals folder \(one ? "was" : "were") made before LightTable kept a record of finals. "
            + "Adopting records \(one ? "it" : "them") as LightTable's and up to date: Update finals will only export \(one ? "it" : "one") again "
            + "after \(one ? "its" : "that final's") original or edits change. The finals themselves are not changed."
        let older = records.values.filter { $0.finalStamp.modified < max($0.originalStamp.modified, $0.sidecarStamp?.modified ?? 0) }.count
        if older == 1 {
            text += " 1 of these is older than its original; it is recorded as up to date and will only be replaced after you change its original or edits, or run Export to Finals."
        } else if older > 1 {
            text += " \(older) of these are older than their originals; they are recorded as up to date and will only be replaced after you change their originals or edits, or run Export to Finals."
        }
        return text
    }
}

/// Review fix (alpha 47): one alert when a store LightTable can't write is first refused, so changes are never lost
/// silently. Once per file per run; nothing at launch unless something is saved.
@Observable
final class SaveNotice {
    static let shared = SaveNotice()
    /// The alert's text while it should show.
    var message: String?
    /// How many alerts this run has asked for.
    private(set) var shown = 0
    @ObservationIgnored private var said: Set<String> = []
    /// Combined pass A: every store refused this run, in the order refused, for the banner that stays until quit.
    private(set) var refusedFiles: [String] = []

    struct Refused: LocalizedError {
        let file: String
        var errorDescription: String? { SaveNotice.text(file) }
    }

    static func text(_ file: String) -> String {
        "\(file) can't be saved (it is unreadable or from a newer LightTable), so changes will be lost when you quit."
    }

    func refused(_ file: String) {
        guard said.insert(file).inserted else { return }
        refusedFiles.append(file)
        shown += 1
        title = Self.refusedTitle
        message = Self.text(file)
    }

    static let refusedTitle = "Changes can't be saved"
    /// The alert's title: the refused-save one, or (alpha 59) another plain notice's.
    var title = SaveNotice.refusedTitle

    /// Alpha 59: one plain notice in the same alert, such as where the settings are being read from.
    func say(_ text: String, title: String) {
        self.title = title
        message = text
    }

    func reset() { (message, shown, said, title, refusedFiles) = (nil, 0, [], Self.refusedTitle, []) }
}
