//
//  CullingHints.swift
//  LightTable
//
//  V3 (slice 8): culling hints on Originals. Once ingest has verified a photoshoot's
//  originals, and while the Mac is idle (or at once from "Analyse This Photoshoot Now"), Apple Vision reads the cheap set
//  for each one: sharpness inside the salient box, faces with their capture quality, how open the eyes look, and a
//  feature print. The facts go in the photoshoot's analysis.json under the RAW's own key, marked `side: original`; the
//  feature prints go only in a rebuildable cache in LightTable's folder, never in the shoot folder or iCloud. Hints
//  only: nothing is accepted, and nothing ever picks, rejects, rates or flags a photo. Settings ›
//  Modules › Culling Hints off hides them and stops the analysis. iCloud-evicted originals are skipped, never downloaded.
//

import Foundation
import PhotoSense
import Vision

/// The one place each hint's line is drawn, so they are tuned here. None is calibrated on his work yet.
enum CullThresholds {
    /// Laplacian variance inside the salient box below which a frame is called soft. V0: a sharp sample read 0.0027 to
    /// 0.0038, the same frame at blur sigma 2 read 0.0001 (Apple's aesthetics score is no blur signal).
    static let soft = 0.0005
    /// Eye outline height over width below which the eyes are "maybe closed" (our heuristic; Vision has no such output).
    static let eyesClosed = 0.15
    /// Faces narrower than this share of the frame are too small for the eye heuristic to mean anything.
    static let eyeFaceWidth = 0.04
    /// Feature-print distance under which two frames are Similar. V0: the same frame under 0.01, mirrored 0.03, blurred
    /// or cropped 0.47 to 0.76, unrelated 1.25 to 1.37. Not yet calibrated on real bursts.
    static let similar = 0.3
}

/// What Vision reads of one original for the cull; the feature print is for the cache only.
struct CullReading: Sendable {
    var record: VisionRecord
    var print: FeaturePrintObservation?
}

/// The cull's Vision read, behind a seam so tests run it only when they mean to.
protocol CullReader: Sendable {
    /// A newer one reads again what an older one read.
    var version: Int { get }
    func read(_ original: URL) async throws -> CullReading
}

/// The cheap set only (V0: a few milliseconds each on the 1024 px thumbnail); the eye read only when there are faces.
/// V5: Apple's aesthetics score joined the set, so originals an earlier reader read are read once more for it.
struct AppleCullReader: CullReader {
    static let version = VisionRecord.currentVersion + 1
    var version: Int { Self.version }

    func read(_ original: URL) async throws -> CullReading {
        guard let image = PhotoLook.image(original) else { throw AnalysisProblem(reason: "\(original.lastPathComponent) couldn't be decoded.") }
        let attention = try await VisionRequests.saliency(image).attention
        var faces = try await VisionRequests.faces(image)
        if !faces.isEmpty { faces = CullHints.matched(faces, eyes: try await VisionRequests.eyes(image)) }
        let record = VisionRecord(visionVersion: Self.version, faces: faces, sharpness: Sharpness.laplacianVariance(image, region: attention.first),
                                  attention: attention, aesthetics: try await VisionRequests.aesthetics(image))
        return CullReading(record: record, print: try await VisionRequests.featurePrint(image))
    }
}

/// One original's hints, from its `side: original` facts.
struct CullHints: Equatable, Sendable {
    var soft = false
    var eyesMaybeClosed = false

    init(soft: Bool = false, eyesMaybeClosed: Bool = false) {
        self.soft = soft
        self.eyesMaybeClosed = eyesMaybeClosed
    }

    init(_ record: VisionRecord?) {
        soft = record?.sharpness.map { $0 < CullThresholds.soft } ?? false
        eyesMaybeClosed = record?.faces?.contains { face in
            face.box.width >= CullThresholds.eyeFaceWidth && (face.eyes.map { $0 < CullThresholds.eyesClosed } ?? false)
        } ?? false
    }

    /// Each face with the eye reading of the landmark face overlapping it most (two requests, two lists of boxes).
    static func matched(_ faces: [VisionRecord.Face], eyes: [VisionRecord.Face]) -> [VisionRecord.Face] {
        faces.map { face in
            var face = face
            let best = eyes.max { overlap($0.box, face.box) < overlap($1.box, face.box) }
            if let best, overlap(best.box, face.box) > 0 { face.eyes = best.eyes }
            return face
        }
    }

    private static func overlap(_ a: VisionRecord.Box, _ b: VisionRecord.Box) -> Double {
        let common = a.cgRect.intersection(b.cgRect)
        return common.isNull ? 0 : common.width * common.height
    }
}

/// Similar frames: groups of two or more whose feature prints chain under the threshold.
enum SimilarGroups {
    /// Each key in a group, to its group's number; groups are numbered in the order of their first key, and a key with
    /// no close neighbour is in none. `distance` is nil when either has no feature print.
    static func groups(_ keys: [String], threshold: Double = CullThresholds.similar, distance: (String, String) -> Double?) -> [String: Int] {
        var parent = Array(keys.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        for i in keys.indices {
            for j in keys.indices where j > i {
                guard let d = distance(keys[i], keys[j]), d < threshold else { continue }
                let (a, b) = (root(i), root(j))
                if a != b { parent[max(a, b)] = min(a, b) }
            }
        }
        let roots = keys.indices.map(root)
        let sizes = Dictionary(grouping: roots, by: { $0 }).mapValues(\.count)
        var numbers: [Int: Int] = [:]
        var out: [String: Int] = [:]
        for (i, key) in keys.enumerated() where sizes[roots[i], default: 0] > 1 {
            if numbers[roots[i]] == nil { numbers[roots[i]] = numbers.count + 1 }
            out[key] = numbers[roots[i]]
        }
        return out
    }
}

/// The feature prints of one photoshoot's originals, by analysis key, in LightTable's own folder: rebuildable, never in
/// the shoot folder or iCloud.
enum FeaturePrintCache {
    static let folderName = "FeaturePrints"

    static func url(shootID: String, in folder: URL) -> URL {
        let safe = String(shootID.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" })
        return folder.appending(path: folderName).appending(path: "\(safe).plist")
    }

    static func load(_ url: URL) -> [String: FeaturePrintObservation] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? PropertyListDecoder().decode([String: FeaturePrintObservation].self, from: data)) ?? [:]
    }

    static func save(_ prints: [String: FeaturePrintObservation], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(prints).write(to: url, options: .atomic)
    }
}

extension ShootAnalysis {
    /// V3: an original's own facts, kept only when marked `side: original`.
    func original(_ raw: RawIdentity) -> VisionRecord? {
        let photo = photos[Self.key(raw: raw, final: raw.name)]
        return photo?.side == Photo.originalSide ? photo?.vision : nil
    }

    /// V3: an original's facts under its RAW's key, beside any finals made from it; keys a newer reading wrote are kept.
    mutating func setOriginal(_ record: VisionRecord, raw: RawIdentity) {
        let key = Self.key(raw: raw, final: raw.name)
        var record = record
        record.unknown.merge(photos[key]?.vision?.unknown ?? [:]) { new, _ in new }
        photos[key, default: Photo(raw: raw)].side = Photo.originalSide
        photos[key]?.vision = record
    }
}

/// One photoshoot's originals, as the cull's run needs them.
struct CullShoot: Equatable, Sendable {
    var id: String
    /// The photoshoot's root: originals.json and analysis.json.
    var folder: URL
    /// The RAW Workbench folder the originals are in.
    var originals: URL

    init(id: String, folder: URL, originals: URL) {
        self.id = id
        self.folder = folder
        self.originals = originals
    }

    init?(_ shoot: Photoshoot) {
        let originals = PickStage.editing.folder(of: shoot.record)
        guard !shoot.isDemo, !originals.isEmpty else { return nil }
        self.init(id: shoot.record.id.isEmpty ? shoot.folder.lastPathComponent : shoot.record.id, folder: shoot.folder,
                  originals: URL(fileURLWithPath: originals, isDirectory: true))
    }

    var analysisFile: URL { RecordStore.url(ShootAnalysis.fileName, in: folder) }
}

/// What the Originals grid shows: each original's hints and Similar group, by its key in the Workbench folder.
struct CullMarks: Equatable, Sendable {
    var hints: [String: CullHints] = [:]
    var similar: [String: Int] = [:]

    /// Read off the main thread: originals.json, analysis.json and the feature-print cache, nothing else.
    static func read(_ shoot: CullShoot, cache: URL) -> CullMarks {
        let rows = OriginalsIndex.read(in: shoot.folder).values.filter { $0.removed == nil }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        let stored = ShootAnalysis.load(shoot.analysisFile) ?? ShootAnalysis()
        let prints = FeaturePrintCache.load(FeaturePrintCache.url(shootID: shoot.id, in: cache))
        var marks = CullMarks()
        var printed: [String: FeaturePrintObservation] = [:]
        for row in rows {
            let raw = RawIdentity(name: row.name, captured: row.captured)
            let hints = CullHints(stored.original(raw))
            if hints != CullHints() { marks.hints[row.path] = hints }
            printed[row.path] = prints[ShootAnalysis.key(raw: raw, final: raw.name)]
        }
        marks.similar = SimilarGroups.groups(rows.map(\.path).filter { printed[$0] != nil }) { a, b in
            guard let x = printed[a], let y = printed[b] else { return nil }
            return try? x.distance(to: y)
        }
        return marks
    }

    func badges(_ key: String) -> CullBadges {
        CullBadges(soft: hints[key]?.soft ?? false, eyes: hints[key]?.eyesMaybeClosed ?? false, similarGroup: similar[key])
    }
}

/// A tile's culling badges (Originals only).
struct CullBadges: Equatable {
    var soft = false
    var eyes = false
    var similarGroup: Int?
}

/// The cull view's hint chips, all in fixed slots; none at all when Culling Hints is off.
enum CullChip: String, CaseIterable, Hashable {
    case soft, eyes, similar

    static func offered(enabled: Bool) -> [CullChip] { enabled ? allCases : [] }

    // PLACEHOLDER WORDING: The user to change.
    var label: String {
        switch self {
        case .soft: "Soft"
        case .eyes: "Eyes?"
        case .similar: "Similar"
        }
    }

    var symbol: String {
        switch self {
        case .soft: "scope"
        case .eyes: "eye.slash"
        case .similar: "square.on.square"
        }
    }

    var help: String {
        switch self {
        case .soft: "Show only originals that may be soft or out of focus (a hint from Apple Vision; nothing is rejected)"
        case .eyes: "Show only originals where someone's eyes may be closed (a hint; it can be wrong)"
        case .similar: "Show only originals with near-duplicates, each group stacked together (a hint; nothing is picked)"
        }
    }
}

/// The chips' filter: each chip on narrows the grid further. With Similar on, each group is stacked together in the
/// grid's order. With Culling Hints off (or on Finals) it shows everything as it is.
struct CullFilter: Equatable {
    var chips: Set<CullChip> = []

    func apply(_ files: [URL], marks: CullMarks, key: (URL) -> String, enabled: Bool) -> [URL] {
        guard enabled, !chips.isEmpty else { return files }
        let kept = files.filter { url in
            let badges = marks.badges(key(url))
            return (!chips.contains(.soft) || badges.soft) && (!chips.contains(.eyes) || badges.eyes)
                && (!chips.contains(.similar) || badges.similarGroup != nil)
        }
        guard chips.contains(.similar) else { return kept }
        let groups = kept.map { marks.similar[key($0)] ?? 0 }
        var firstSeen: [Int: Int] = [:]
        for (i, group) in groups.enumerated() where firstSeen[group] == nil { firstSeen[group] = i }
        return kept.indices.sorted { (firstSeen[groups[$0]] ?? 0, $0) < (firstSeen[groups[$1]] ?? 0, $1) }.map { kept[$0] }
    }
}

// MARK: - The background run

@MainActor
@Observable
final class CullingHintsRun {
    static let shared = CullingHintsRun(cache: AppSettings.defaultFolder, reader: AppleCullReader(), gate: MacIdleGate(),
                                        enabled: { UISettings.shared.isOn(.cullingHints) })

    /// Bumped when a photoshoot's hints change, so its grid reads them again.
    private(set) var revision = 0
    /// The photoshoots being read now, by id.
    private(set) var analysing: Set<String> = []
    /// LightTable's folder; the feature prints go in its FeaturePrints folder.
    @ObservationIgnored let cache: URL
    @ObservationIgnored let reader: any CullReader
    @ObservationIgnored let gate: any IdleGate
    @ObservationIgnored let enabled: @MainActor () -> Bool
    /// Between originals in the background, so a run never takes the Mac over even when idle.
    @ObservationIgnored let pause: Duration
    /// Originals read between two writes of analysis.json (one coordinated write, not one per photo).
    @ObservationIgnored let batch: Int
    @ObservationIgnored private var last: Task<Void, Never>?

    init(cache: URL, reader: any CullReader, gate: any IdleGate, enabled: @escaping @MainActor () -> Bool,
         pause: Duration = .milliseconds(250), batch: Int = 25) {
        self.cache = cache
        self.reader = reader
        self.gate = gate
        self.enabled = enabled
        self.pause = pause
        self.batch = batch
    }

    /// Queues a photoshoot behind any already queued; `now` ("Analyse This Photoshoot Now") does not wait for idle.
    /// Nothing is queued with Culling Hints off.
    func enqueue(_ shoot: CullShoot, now: Bool = false) {
        guard enabled() else { return }
        let previous = last
        last = Task(priority: .background) { [weak self] in
            await previous?.value
            await self?.pass(shoot, now: now)
        }
    }

    /// Returns once everything queued has run.
    func finished() async { await last?.value }

    /// One photoshoot: each verified original (in originals.json, not removed, here and downloaded) whose facts are
    /// missing or older, or whose feature print is not cached, is read and saved. Picks, stars and flags are never read
    /// or written.
    func pass(_ shoot: CullShoot, now: Bool) async {
        guard enabled() else { return }
        analysing.insert(shoot.id)
        defer { analysing.remove(shoot.id) }
        let version = reader.version
        let printsURL = FeaturePrintCache.url(shootID: shoot.id, in: cache)
        let (todo, cached) = await Task.detached(priority: .background) { () -> ([(url: URL, raw: RawIdentity)], [String: FeaturePrintObservation]) in
            guard let rows = OriginalsIndex.readChecked(in: shoot.folder), let stored = ShootAnalysis.load(shoot.analysisFile) else { return ([], [:]) }
            let prints = FeaturePrintCache.load(printsURL)
            let todo = rows.values.filter { $0.removed == nil }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                .compactMap { row -> (url: URL, raw: RawIdentity)? in
                    let raw = RawIdentity(name: row.name, captured: row.captured)
                    let current = (stored.original(raw)?.visionVersion ?? 0) >= version && prints[ShootAnalysis.key(raw: raw, final: raw.name)] != nil
                    let url = shoot.originals.appending(path: row.path)
                    guard !current, FileManager.default.fileExists(atPath: url.path), !JSONFile.isEvicted(url) else { return nil }
                    return (url, raw)
                }
            return (todo, prints)
        }.value
        var prints = cached
        var read: [(record: VisionRecord, raw: RawIdentity)] = []
        for item in todo {
            guard enabled(), !Task.isCancelled else { break }
            if !now { await gate.waitUntilIdle() }
            guard enabled(), !Task.isCancelled else { break }
            let reader = reader, url = item.url
            guard let reading = try? await Task.detached(priority: .background, operation: { try await reader.read(url) }).value else { continue }
            read.append((reading.record, item.raw))
            if let print = reading.print { prints[ShootAnalysis.key(raw: item.raw, final: item.raw.name)] = print }
            if read.count >= batch {
                await save(read, prints: prints, shoot: shoot, to: printsURL)
                read = []
            }
            if !now, pause > .zero { try? await Task.sleep(for: pause) }
        }
        await save(read, prints: prints, shoot: shoot, to: printsURL)
    }

    private func save(_ read: [(record: VisionRecord, raw: RawIdentity)], prints: [String: FeaturePrintObservation], shoot: CullShoot, to printsURL: URL) async {
        guard !read.isEmpty else { return }
        let file = shoot.analysisFile
        await Task.detached(priority: .background) {
            // Not saved (a newer LightTable's file, still downloading): the next pass reads them again.
            _ = try? ShootAnalysis.update(file) { analysis in
                for item in read { analysis.setOriginal(item.record, raw: item.raw) }
            }
            try? FeaturePrintCache.save(prints, to: printsURL)
        }.value
        revision += 1
    }
}
