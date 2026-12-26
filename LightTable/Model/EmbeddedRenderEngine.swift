//
//  EmbeddedRenderEngine.swift
//  LightTable
//
//  S3b-1: the LightCraft engine linked in (engine/, a C ABI over the Rust crate)
//  behind the same RenderEngine contract as CLIRenderEngine, chosen by EngineChoice (off unless switched on).
//  - One owner: this actor holds the handle, and every call into the engine runs on its one serial queue, so a long
//    render never blocks the actor or Swift's shared threads. Mutating work takes one slot at a time (the editor's
//    turn goes ahead of the background ones), so the settings a render is built from are the ones set for it.
//  - LightTable is the source of truth: each time an original is opened, its sidecar's `lc:settings` (read here by
//    SidecarReader) replace whatever the engine holds; an original without them gets the engine's own reading of its
//    own files (`lt.look`: the camera's defaults; FIN1: never Lightroom's `crs:`, the untouched RAW). The edits go on top as control
//    values. A sidecar that is there but can't be read fails the open: nothing starts from defaults a save could write
//    over the real settings.
//  - The engine never writes a sidecar: the wrapper refuses every command that would, and keeps auto-write off.
//  - A request older than the newest one for the same photo is dropped, before it runs and when it lands.
//  - S3b-2: `.draft` while a control moves, and `RenderRequest.region` (lt_render_region) for a view zoomed past fit.
//  - E1: `export` (JPEG, PNG and TIFF) for EmbeddedFinalExporter; FIN1: Export to Finals and Update finals too.
//

import CoreGraphics
import Foundation
import ImageIO
import LightTableEngine
import LightTableKit
import os
import UniformTypeIdentifiers

/// The startup read of the camera profiles, kept so that each open can wait for it (none begun: nothing to wait for).
private final class StartupImport: @unchecked Sendable {
    // @unchecked: the task is behind the lock.
    private let lock = NSLock()
    private var task: Task<Void, Never>?

    func begin(_ task: Task<Void, Never>) { lock.withLock { self.task = task } }

    func finished() async { await lock.withLock { task }?.value }
}

/// The engine's C handle, freed once when the engine goes.
private final class EngineHandle: @unchecked Sendable {
    // @unchecked: the pointer is only ever used on the engine's own serial queue.
    let pointer: OpaquePointer
    init?(_ config: String) {
        // The wrapper is about to set LIGHTCRAFT_CONFIG_DIR for the whole process: keep what it held, for the children.
        LightCraft.engineWillSetConfigDir()
        guard let pointer = lt_session_new(config) else { return nil }
        self.pointer = pointer
    }
    deinit { lt_session_free(pointer) }
}

/// MEM1: the wrapper's stage caches (fit renders and zoomed ones) and the photos the engine has opened.
struct EngineMemoryReading: Equatable, Sendable {
    struct Caches: Equatable, Sendable {
        var count = 0
        /// The intermediate pictures held (`StageCache::bytes`); the decoded sources they keep are not counted.
        var bytes = 0
        /// The GPU renderer's device buffers kept with them.
        var gpuBytes = 0
        /// PERF-E: the decoded sources the caches keep, estimated from their sizes (fit caches only; nil for zoomed).
        var sourceBytesEstimate: Int?

        init(count: Int = 0, bytes: Int = 0, gpuBytes: Int = 0, sourceBytesEstimate: Int? = nil) {
            self.count = count
            self.bytes = bytes
            self.gpuBytes = gpuBytes
            self.sourceBytesEstimate = sourceBytesEstimate
        }

        init(_ json: Any?) {
            let object = json as? [String: Any]
            func int(_ key: String) -> Int { (object?[key] as? NSNumber)?.intValue ?? 0 }
            self.init(count: int("count"), bytes: int("bytes"), gpuBytes: int("gpuBytes"),
                      sourceBytesEstimate: (object?["sourceBytesEstimate"] as? NSNumber)?.intValue)
        }
    }

    var stages: Caches
    var regionStages: Caches
    var photosKnown: Int
}

actor EmbeddedRenderEngine: EditorEngine {
    /// The rendering process new photos get and Update to Current Process moves a photo to (`develop.updateProcess`). UP23: 1004, the fork's V1004 (CP2; V1003 is TONE2, V1001 DET1, V1002 reserved), above upstream v0.23.0's V19. NDCOL: 1005, the fork's V1005 (a DNG made of a raw, Neural Denoise's included, carries its look and base anchor). RIM1: 1006, the fork's V1006 (a raw's clipped highlights keep their own colour). SEP1: 1007, the fork's V1007 (a raw's saturated highlights past the peak keep their separation).
    nonisolated static let currentProcess = 1007
    nonisolated let info = LightTableKit.EngineInfo(version: "lightcraft-engine \(PreviewKey.engineVersion)", process: currentProcess)
    nonisolated let key = "embedded"
    nonisolated let draftsAndRegions = true

    private let handle: EngineHandle
    private let queue = DispatchQueue(label: "com.hyperhumans.lighttable.engine", qos: .userInitiated)

    private struct Applied: Equatable {
        var base: String
        /// E0: the editor's settings document, which replaces `base` when it is named.
        var document: String?
        var partial: String?
        var edits: [String: Double]
        /// The profile picked in the editor (nil: the photo's own), set before the numeric edits.
        var profile: String?
        /// G1c: Film Grain as `lt.grain` takes it (JSON text; nil: none), sent with the settings every time they go in.
        var grain: String?
    }

    /// One `open`: what that caller renders. Several can name the same original with different edits.
    private struct Opened {
        var original: URL
        var settings: Applied
        /// G1c: the sidecar's Film Grain when opened: what renders when the edits name none.
        var openedGrain: String?
        var newest: UInt64 = 0
    }

    /// The engine's photo for each original opened, kept open so its decoded raw stays cached between renders. Two
    /// paths with the same bytes are one engine photo (the engine sees a duplicate), so the rest is kept by engine id.
    /// Recorded only once an open has succeeded.
    private var originals: [URL: Known] = [:]
    /// The file each engine photo is read from: the path it was first opened at, until that file goes or is replaced
    /// (`follow`).
    private var enginePaths: [UInt64: (url: URL, file: PathStamp?)] = [:]
    /// An original's engine photo, and its file as it was when the engine read it.
    private struct Known { var id: UInt64; var file: PathStamp? }
    /// The engine's reading of an original with no `lc:settings` (`lt.look`), kept while its files are unchanged.
    private var looks: [URL: (id: UInt64, stamp: [String], text: String, own: Bool)] = [:]
    /// What a photo's settings were last set to (base, partial settings, edits), so the same again costs nothing.
    private var applied: [UInt64: Applied] = [:]
    private var photos: [PhotoID: Opened] = [:]
    private var nextPhoto = 1
    private var slot = EngineSlotPolicy()
    private var parked: [Int: CheckedContinuation<Void, Never>] = [:]
    private var nextTicket = 0
    private var wakeTask: Task<Void, Never>?
    /// PERF3: the grid's developed previews by original: a preview asked again before its turn drops the older ask.
    private var developAsks = LatestWins<DevelopKey>()
    /// Two previews of one original (a version's, another size or place) are different asks; only a repeat of one is superseded.
    private struct DevelopKey: Hashable { var original: URL; var document: String?; var target: URL }

    /// SPEED-KEEP: how much memory the decoded originals may take beside the engine's own caches (about 12 bytes a sensor
    /// pixel: 270 MB for 22 MP). Three are kept, the photo on screen and the neighbour rendered ahead on either side;
    /// with one, as the engine keeps by itself, rendering a neighbour threw the photo on screen away and its next change
    /// waited for the raw to be decoded again. An eighth of the Mac's memory, up to 3 GB; none with 16 GB or less.
    nonisolated static func originalsBudgetMB(memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Int {
        memory <= 16 << 30 ? 0 : Int(min(memory / 8, 3 << 30) >> 20)
    }

    init(configFolder: URL, memoryBudgetMB: Int = 1024, originalsBudgetMB: Int = originalsBudgetMB()) throws {
        try FileManager.default.createDirectory(at: configFolder, withIntermediateDirectories: true)
        // No camera profile walk here: it is `importCameraProfiles`, off the main thread, after the start. The root is
        // the one folder that command may read (F1): the engine refuses any other.
        let profiles = Self.cameraProfileFolder(in: configFolder)
        let models = Self.denoiseModelFolder(in: configFolder)
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
        BundledCameraProfiles.install(into: configFolder)
        // LENS1: before the session starts, which selects `<config>/lensfun` ("lensDatabase") and reads it lazily.
        BundledLensDatabase.install(into: configFolder)
        let defringe = Self.defringeModelFolder(in: configFolder)
        try FileManager.default.createDirectory(at: defringe, withIntermediateDirectories: true)
        let luts = Self.lutProfileFolder(in: configFolder)
        let config: [String: Any] = ["configDir": configFolder.path, "memoryBudgetMb": memoryBudgetMB, "originalsBudgetMb": originalsBudgetMB, "lensDatabase": true,
                                     "cameraProfileRoot": profiles.path, "lutProfileRoot": luts.path, "denoiseModelsDir": models.path,
                                     "defringeModelsDir": defringe.path,
                                     "denoiseWorkDir": Self.denoiseWorkFolder(in: configFolder).path]
        guard let data = try? JSONSerialization.data(withJSONObject: config), let text = String(data: data, encoding: .utf8),
              let handle = EngineHandle(text) else { throw RenderEngineError.other("The develop engine could not start.") }
        self.handle = handle
        cameraProfiles = profiles
        lutProfiles = luts
        guard originalsBudgetMB > 0 else { return }
        // Asked again inside the task, so two changes close together end at the later one whichever task runs first.
        MemoryPressure.shared.onChange { [weak self] _ in Task { await self?.keepOriginals(all: !MemoryPressure.shared.isShort) } }
    }

    /// SPEED-KEEP: while the Mac is short of memory only the original used last stays decoded, with its stages; the
    /// neighbours are not rendered ahead then either (NeighbourPrefetch).
    private func keepOriginals(all: Bool) async { _ = try? await command("lt.keepOriginals", ["all": all]) }

    /// PRE1b: this engine's own LUT folder (`lutProfileFolder(in:)`).
    private let lutProfiles: URL

    /// PRE1b: gives the `.cube` files in this engine's LUT folder that it has not read yet to the engine's `profile.import`
    /// (the only folder the wrapper accepts). The engine keeps them for this launch only, so this runs at every start and
    /// again after File › Import LUT Profile… copies new ones in. Answers how many came in.
    @discardableResult
    func importLutProfiles() async -> Int {
        let answer = try? await command("lt.importLutProfiles", ["folder": lutProfiles.path]) as? [String: Any]
        return (answer?["imported"] as? [Any])?.count ?? 0
    }

    /// This engine's own camera profile folder (`cameraProfileFolder(in:)`).
    private let cameraProfiles: URL

    /// Reads the camera profiles in `folders` (default: this engine's own folder, the only one the engine accepts; any
    /// other is refused and nothing is read; a test's `folders` only delays) into the session. The folder walk and
    /// parse happen here, on the engine's actor and in the wrapper before its lock, never on the main thread; the
    /// Profile menu lists what has arrived when it asks and never waits for it. Asked again, nothing is added twice.
    func importCameraProfiles(from folders: (@Sendable () async -> [URL])? = nil) async {
        let list = await folders?() ?? [cameraProfiles]
        _ = try? await command("lt.importCameraProfiles", ["folders": list.map(\.path)])
    }

    /// The read of the camera profiles started with the engine, which every `open` (so every render, edit read and
    /// export) waits for: until it lands an unlisted `dcp:` id would develop without its profile (the engine fails open
    /// on one, engine cache.rs) and an export to Finals would come out silently wrong. The Profile menu does not wait.
    private nonisolated let startupImport = StartupImport()

    /// Starts reading the camera profiles (`importCameraProfiles`) in a detached task that every later `open` waits for.
    nonisolated func importCameraProfilesBeforeOpening(from folders: (@Sendable () async -> [URL])? = nil) {
        // PRE1b: the LUTs too, so a photo saved with a `lut:` profile never develops before its LUT is known.
        startupImport.begin(Task.detached(priority: .utility) {
            await self.importCameraProfiles(from: folders)
            await self.importLutProfiles()
        })
    }

    /// LightTable's own folder for the engine's settings, lens data and profiles; never LightCraft's.
    static var configFolder: URL {
        NSClassFromString("XCTestCase") != nil
            ? FileManager.default.runTemporaryDirectory.appending(path: "LightTableTestEngine-\(getpid())", directoryHint: .isDirectory)
            : URL.applicationSupportDirectory.appending(path: "LightTable/Engine", directoryHint: .isDirectory)
    }

    /// Where LightTable's own `.dcp` camera profiles are read from, at launch (the decision, 2026-11-22: he drops or
    /// symlinks the ones he wants here). Only read, never created or written; LightCraft's and Adobe's are not read.
    static func cameraProfileFolder(in configFolder: URL) -> URL {
        configFolder.appending(path: "DNG Camera Profiles", directoryHint: .isDirectory)
    }

    /// PRE1b: where File › Import LUT Profile… copies `.cube` files, read by the engine at every launch. LightTable's own,
    /// beside the camera profiles; LightCraft's library `Profiles/` folder is never read.
    static func lutProfileFolder(in configFolder: URL) -> URL {
        configFolder.appending(path: "LUT Profiles", directoryHint: .isDirectory)
    }

    /// LightTable's own denoise models (the decision: never LightCraft's shared folder), one subfolder per model.
    static func denoiseModelFolder(in configFolder: URL) -> URL {
        configFolder.appending(path: "denoise-models", directoryHint: .isDirectory)
    }

    /// DN1: where an export makes the denoised picture its Denoise amount asks for (the engine keeps one only in a
    /// library folder, and LightTable opens none). The wrapper empties it at start and when another photo is exported.
    static func denoiseWorkFolder(in configFolder: URL) -> URL {
        configFolder.appending(path: "denoise-work", directoryHint: .isDirectory)
    }

    /// DF1: where the user puts an AI Defringe model (an `.onnx`, with or without its `defringe-model.json`). The engine
    /// installs it from there into the folder's own `installed/` at the next ask; LightTable never gets one.
    static func defringeModelFolder(in configFolder: URL) -> URL {
        configFolder.appending(path: "Defringe Models", directoryHint: .isDirectory)
    }

    /// The one engine of the app (the engine's GPU device and memory budget are the whole process's anyway).
    /// Its camera profiles are read in a detached task, so the first window never waits on the folder; a photo's open
    /// does wait for them (F2), never developing a `dcp:` profile that has not arrived yet.
    static let shared: EmbeddedRenderEngine? = {
        guard let engine = try? EmbeddedRenderEngine(configFolder: configFolder) else { return nil }
        engine.importCameraProfilesBeforeOpening()
        return engine
    }()

    /// Creates the GPU device and compiles its kernels in the background, so the first picture does not wait for it.
    nonisolated static func warmUp() { lt_gpu_warm_up() }

    // MARK: RenderEngine

    func open(_ original: URL) async throws -> PhotoID { try await open(original, document: nil) }

    /// VC1b: with `document` (a version 2+'s), the photo is opened with that document in place of its sidecar's
    /// settings, and the sidecar is not read at all.
    /// G1d: `grain`, the version's stored Film Grain text, goes with its `document` (ignored without one).
    /// PERF2: `wanted` is asked once the slot is this caller's; false drops the open before it starts.
    func open(_ original: URL, document: String?, grain versionGrain: String? = nil,
              priority: CLIRenderEngine.Priority = .editor, ifStillWanted wanted: () -> Bool = { true }) async throws -> PhotoID {
        try await Perf.measure("engine.open") {
            try await opening(original, document: document, grain: versionGrain, priority: priority, wanted: wanted)
        }
    }

    private func opening(_ original: URL, document: String?, grain versionGrain: String?,
                         priority: CLIRenderEngine.Priority, wanted: () -> Bool) async throws -> PhotoID {
        await Perf.measure("open.startupImport") { await startupImport.finished() }
        let (sidecar, lc, grain) = try Perf.measure("open.sidecarRead") { () throws -> (URL?, String?, String?) in
            try CLIRenderEngine.reachable(original)
            let sidecar = document == nil ? LightCraft.sidecar(of: original) : nil
            // One read and parse of the sidecar serves its settings and its Film Grain.
            let read = try sidecar.map { (url: $0, reader: try Self.sidecarReader($0, of: original)) }
            let lc = try document ?? read.flatMap { try Self.lightCraftSettings(in: $0.reader, sidecar: $0.url, of: original) }
            // G1c: the sidecar's Film Grain, when this build can read it (a newer or unreadable one is drawn as none).
            let grainText = document == nil ? read?.reader.ltGrain : versionGrain
            return (sidecar, lc, grainText.flatMap { GrainSettings.read($0).grain }.flatMap { EditSession.grainArguments($0).last })
        }
        await Perf.measure("slot.wait", note: priority == .editor ? "open" : "open.background") { await enter(priority) }
        defer { leave() }
        guard wanted() else {
            Perf.event("render.dropped")
            throw RenderEngineError.cancelled
        }
        let known = originals[original] != nil
        let found = try await Perf.measure("open.enginePhoto", note: known ? "known" : "new") { try await enginePhoto(of: original) }
        let id = found.id
        let base: String
        if let lc { base = lc } else { base = try await Perf.measure("open.look") { try await look(of: id, at: original, sidecar: sidecar) } }
        originals[original] = found
        let photo = PhotoID("embedded-\(nextPhoto)")
        nextPhoto += 1
        photos[photo] = Opened(original: original, settings: Applied(base: base, partial: nil, edits: [:], grain: grain), openedGrain: grain)
        return photo
    }

    func settings(of photo: PhotoID) async throws -> String {
        try await exclusive(photo, .editor) { try await self.settingsText(of: $0) }
    }

    /// A partial develop-settings JSON merged over the photo's own for its renders (as CLIRenderEngine); `{}` or empty
    /// clears it. Never writes a sidecar.
    func setSettings(_ json: String, of photo: PhotoID) async throws {
        guard photos[photo] != nil else { throw RenderEngineError.unknownPhoto(photo) }
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "{}" { photos[photo]?.settings.partial = nil; return }
        guard let data = trimmed.data(using: .utf8), (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else {
            throw RenderEngineError.badSettings(trimmed)
        }
        photos[photo]?.settings.partial = trimmed
    }

    func render(_ request: RenderRequest) async throws -> RenderedImage {
        try await render(request, priority: .background)
    }

    // MARK: EditorEngine

    /// The editor's edits as CLIRenderEngine takes them (`--set id=value` pairs, EditSettings.cliArguments).
    func setEdits(_ arguments: [String], of photo: PhotoID) throws {
        guard photos[photo] != nil else { throw RenderEngineError.unknownPhoto(photo) }
        photos[photo]?.settings.edits = Self.values(arguments)
        photos[photo]?.settings.profile = Self.profile(arguments)
        photos[photo]?.settings.document = Self.document(arguments)
        // G1c: Film Grain as named, else the one the photo opened with.
        let opened = photos[photo]?.openedGrain
        photos[photo]?.settings.grain = Self.grain(arguments).map { $0 == "null" ? nil : $0 } ?? opened
    }

    func setEdits(values: [String: Double], profile: String? = nil, document: String? = nil, of photo: PhotoID) throws {
        guard photos[photo] != nil else { throw RenderEngineError.unknownPhoto(photo) }
        photos[photo]?.settings.edits = values
        photos[photo]?.settings.profile = profile
        photos[photo]?.settings.document = document
    }

    /// Forgets this caller's edits; the original stays open in the engine, so its next picture is fast.
    func closePhoto(_ photo: PhotoID) {
        photos[photo] = nil
        let open = Array(photos.values)
        looks = Self.pruned(looks, keeping: Set(open.map(\.original)), cap: Self.idleCap)
        applied = Self.pruned(applied, keeping: Set(open.compactMap { originals[$0.original]?.id }), cap: Self.idleCap)
    }

    /// PERF-D: past this many entries, `looks` and `applied` keep only what an open photo uses. Both are rebuilt on
    /// demand (a look is asked of the engine again, a forgotten `applied` sets the settings once more), so a dropped one
    /// only costs that. `originals` and `enginePaths` name engine photos that stay in the engine until it quits, and
    /// `enginePaths` is recorded only on a fresh import, so they are not dropped.
    static let idleCap = 64

    nonisolated static func pruned<Key: Hashable, Value>(_ map: [Key: Value], keeping open: Set<Key>, cap: Int) -> [Key: Value] {
        map.count > cap ? map.filter { open.contains($0.key) } : map
    }

    func render(_ request: RenderRequest, priority: CLIRenderEngine.Priority) async throws -> RenderedImage {
        try await render(request, priority: priority, mask: nil)
    }

    // MARK: Masks (step 2)

    /// The picture `request` asks for (fit, or its `region`) with the photo's mask `mask` tinted red over it, hidden or not,
    /// and no Film Grain. It takes its turn among the photo's requests as any other, so a newer one drops it. Throws when
    /// the photo has no such mask.
    func renderShowingMask(_ mask: UInt32, _ request: RenderRequest) async throws -> RenderedImage {
        try await render(request, priority: .editor, mask: mask)
    }

    /// The two frames a mask's points are given in, both from (0, 0) at the top left.
    enum MaskFrame: String, Sendable {
        /// The one mask shapes are stored in: fractions of the width and height of the photo after its quarter turns, before
        /// lens corrections, perspective, straighten, crop and flips.
        case mask
        /// Fractions of the width and height of the picture as rendered.
        case picture
    }

    /// Where `points` of the one frame are in the other (`to`) under the photo's current edits (`lt.maskPoints`), in order;
    /// nil for one with no place there. Points may lie outside 0...1. `cropped` false: the picture with the crop off.
    func maskPoints(_ points: [CGPoint], to frame: MaskFrame, cropped: Bool = true, of photo: PhotoID) async throws -> [CGPoint?] {
        try await exclusive(photo, .editor) { id in
            let answer = try await self.command("lt.maskPoints", ["id": id, "to": frame.rawValue, "crop": cropped,
                                                                  "points": points.map { [Double($0.x), Double($0.y)] }]) as? [String: Any]
            guard let moved = answer?["points"] as? [Any], moved.count == points.count else {
                throw RenderEngineError.other("The develop engine gave no mask points.")
            }
            return moved.map { ($0 as? [Double]).map { CGPoint(x: $0[0], y: $0[1]) } }
        }
    }

    /// The size of the frame mask shapes are kept in (`MaskFrame.mask`): the whole photo after its quarter turns.
    func maskFrameSize(of photo: PhotoID) async throws -> CGSize {
        try await exclusive(photo, .editor) { id in
            guard let size = try await self.command("lt.frameSize", ["id": id, "crop": false]) as? [String: Any],
                  let width = size["width"] as? Int, let height = size["height"] as? Int else {
                throw RenderEngineError.other("The develop engine gave no frame size.")
            }
            return CGSize(width: width, height: height)
        }
    }

    private func render(_ request: RenderRequest, priority: CLIRenderEngine.Priority, mask: UInt32?) async throws -> RenderedImage {
        guard let opened = photos[request.photo] else { throw RenderEngineError.unknownPhoto(request.photo) }
        photos[request.photo]?.newest = max(opened.newest, request.requestID)
        let (width, height) = (max(request.width, 1), max(request.height, 1))
        var flags: UInt32 = 0
        if request.flags.contains(.draft) { flags |= LT_RENDER_DRAFT }
        if !request.flags.contains(.applyCrop) { flags |= LT_RENDER_NO_CROP }
        let image = try await exclusive(request.photo, priority, dropIfOlderThanNewest: request.requestID) {
            if priority == .editor { await self.makeAIDefringe() }
            return try await self.pixels(of: $0, width: width, height: height, flags: flags, requestID: request.requestID,
                                         region: request.region, mask: mask)
        }
        // A newer request for this photo was made while this one ran: its picture is the one wanted.
        if let newest = photos[request.photo]?.newest, request.requestID < newest { throw RenderEngineError.cancelled }
        return image
    }

    /// The grid's developed preview: the original with its sidecar's edits, as a JPEG no larger than `maxPixelSize`.
    func develop(_ original: URL, to target: URL, maxPixelSize: Int) async throws {
        try await develop(original, document: nil, to: target, maxPixelSize: maxPixelSize)
    }

    /// VC1b: the grid's preview of a version 2+ (`document`, its own edit); nil: the sidecar's, as `develop`.
    /// PERF3: background priority throughout (its open too), so it waits out the loupe; a newer ask for the same original
    /// drops this one before it renders.
    func develop(_ original: URL, document: String?, grain: String? = nil, to target: URL, maxPixelSize: Int) async throws {
        let key = DevelopKey(original: original, document: document, target: target)
        let ask = developAsks.take(key)
        defer { developAsks.finish(ask, for: key) }
        let photo = try await open(original, document: document, grain: grain, priority: .background)
        defer { closePhoto(photo) }
        let side = max(maxPixelSize, 1)
        let rendered = try await Perf.measure("develop.background") {
            try await exclusive(photo, .background, ifStillWanted: { self.developAsks.isLatest(ask, for: key) }) {
                try await self.pixels(of: $0, width: side, height: side, flags: 0, requestID: 0)
            }
        }
        // Encoded and written off the actor: the loupe's next call never waits behind a 3000 px JPEG.
        try await Task.detached(priority: .utility) {
            guard let image = Self.cgImage(rendered), let data = Self.jpeg(image) else {
                throw RenderEngineError.other("The developed preview could not be made.")
            }
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target, options: .atomic)
        }.value
    }

    /// PERF2: a neighbour's fit picture with its sidecar's edits, made ahead of a step to it, as the loupe's own render
    /// would draw it (crop on, AI Defringe made, as the editor's first picture does). Background turn throughout, so the
    /// loupe and the hold-off come first; `wanted` is asked before the open and again before the render, and drops
    /// either. Once started, a render runs to its end (the engine has no cancel).
    func prefetch(_ original: URL, width: Int, height: Int, ifStillWanted wanted: @escaping @Sendable () -> Bool) async throws -> RenderedImage {
        guard wanted() else { throw RenderEngineError.cancelled }
        let photo = try await open(original, document: nil, priority: .background, ifStillWanted: wanted)
        defer { closePhoto(photo) }
        return try await exclusive(photo, .background, ifStillWanted: wanted) { id in
            try await Perf.measure("prefetch.render") {
                await self.makeAIDefringe()
                return try await self.pixels(of: id, width: max(width, 1), height: max(height, 1), flags: 0, requestID: 0)
            }
        }
    }

    /// Click to zoom on an edited original: the whole picture at its own size with its sidecar's edits.
    func fullSize(_ original: URL) async throws -> CGImage {
        let photo = try await open(original, document: nil, priority: .background)
        defer { closePhoto(photo) }
        return try await fullSize(of: photo, priority: .background)
    }

    func fullSize(of photo: PhotoID) async throws -> CGImage {
        try await fullSize(of: photo, priority: .editor)
    }

    /// LL-f: `original` developed with `document` (nil: its own saved edits) to fit within `longEdge` on its long side,
    /// for a trail video's frames. Background priority; nothing is written.
    func picture(of original: URL, document: String?, longEdge: Int) async throws -> CGImage {
        let photo = try await open(original, document: document, priority: .background)
        defer { closePhoto(photo) }
        let rendered = try await exclusive(photo, .background) {
            try await self.pixels(of: $0, width: max(longEdge, 1), height: max(longEdge, 1), flags: 0, requestID: 0)
        }
        guard let image = Self.cgImage(rendered) else { throw RenderEngineError.other("The picture could not be made.") }
        return image
    }

    /// HEAL-UX-i2: `photo` with the crop off, only `area(frame)` of its whole frame drawn at the frame's exact size
    /// (`lt.frameSize`, the size `fullSize(of:cropTool: true)` comes back at). nil when the size can't be had, `area`
    /// gives none, or the engine drew another picture (a window it can't render alone comes back whole).
    func region(of photo: PhotoID, area: @Sendable (NeuralStroke.Size) -> FillRect?) async throws -> NeuralRegion? {
        try await exclusive(photo, .editor) { id in
            await self.makeAIDefringe()
            let answer = try await self.reply("lt.frameSize", ["id": id, "crop": false])
            guard answer["ok"] as? Bool == true, let size = answer["result"] as? [String: Any],
                  let w = size["width"] as? Int, let h = size["height"] as? Int else { return nil }
            let frame = NeuralStroke.Size(w: w, h: h)
            guard let rect = area(frame) else { return nil }
            let drawn = try await self.pixels(of: id, width: w, height: h, flags: LT_RENDER_NO_CROP, requestID: 0,
                                              region: PixelRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height))
            guard drawn.width == rect.width, drawn.height == rect.height, let image = Self.cgImage(drawn) else { return nil }
            return NeuralRegion(image: image, at: rect, frame: frame)
        }
    }

    func fullSize(of photo: PhotoID, cropTool: Bool) async throws -> CGImage {
        try await fullSize(of: photo, priority: .editor, flags: cropTool ? LT_RENDER_NO_CROP : 0)
    }

    private func fullSize(of photo: PhotoID, priority: CLIRenderEngine.Priority, flags: UInt32 = 0) async throws -> CGImage {
        let rendered = try await exclusive(photo, priority) {
            if priority == .editor { await self.makeAIDefringe() }
            return try await self.pixels(of: $0, width: 0, height: 0, flags: flags, requestID: 0)
        }
        guard let image = Self.cgImage(rendered) else { throw RenderEngineError.other("The picture could not be made.") }
        return image
    }

    // MARK: Export (E1)

    /// The engine's answer to one `app.export`: the file written, or why not (`kind`: refused, guard, tooLarge,
    /// exportFailed) and the hidden temp a failed publish left, if any.
    struct ExportReply: Equatable, Sendable {
        var written: URL?
        var width = 0
        var height = 0
        var kind: String?
        var error: String?
        var leftover: URL?
        /// E1m, a held export: the engine's hidden temp, written and not yet given its name.
        var temp: URL?
        /// RF2b, a held export: the settings document the photo was exported with (its sidecar's, else the engine's
        /// reading), for the Super Denoise picture to be exported with the same one.
        var document: String?
    }

    /// Exports `original` with its saved edits, opened as the loupe opens it (`open`: the sidecar's `lc:settings`, else
    /// the engine's own reading), except that a photo whose profile is unknown is exported from the starting profile, Color (`exportProfile`);
    /// never the editor's unsaved edits. The engine writes `target`, or the next free
    /// `-2`, `-3` name, under its own write guard (engine/src/export.rs), then lets go of the photo's pictures. Held
    /// (`hold`, E1m), it stops at the hidden temp and names it (`temp`), for the credit to be written before the name.
    /// RF2b: `document` replaces the opened settings (the Super Denoise DNG, which has no sidecar, takes the photo's).
    /// SP3: `printLayer` is added to the saved edit's values for this export alone (never saved anywhere).
    /// Q1c: `pixels`, for a JPEG, is a 16-bit TIFF of this same export (held, then drawn on) that the engine encodes as
    /// the JPEG, with the photo's metadata, instead of rendering it: one JPEG generation.
    func export(_ original: URL, to target: URL, settings: ExportSettings, protect: [URL], hold: Bool = false,
                document: String? = nil, grain: String? = nil, printLayer: PrintLayer? = nil, pixels: URL? = nil) async throws -> ExportReply {
        // VC1b: a version's export opens with its document (G1d: and its Film Grain), never reading the sidecar's settings.
        let photo = try await open(original, document: document, grain: grain, priority: .background)
        defer { closePhoto(photo) }
        let opened = try await prepareExport(photo, document: document, printLayer: printLayer)
        return try await exclusive(photo, .background) { id in
            var params: [String: Any] = ["id": id, "target": target.path, "format": settings.format.rawValue,
                                         "colorSpace": settings.colourSpace.rawValue, "bitDepth": settings.bitDepth,
                                         "protect": protect.map(\.path), "removeLocation": true]
            if settings.format == .jpeg || settings.format == .jxl { params["quality"] = settings.quality }
            if settings.format == .tiff { params["compression"] = settings.compression.rawValue }
            if settings.pngDither { params["dither"] = true }
            if let edge = settings.longEdge { params["longEdge"] = edge }
            if hold { params["hold"] = true }
            if let pixels { params["pixels"] = pixels.path }
            if let folder = ExportWriteGuard.tempFolder { params["tempFolder"] = folder.path }
            let answer = try await self.reply("app.export", params)
            if answer["ok"] as? Bool == true, let result = answer["result"] as? [String: Any] {
                let size = ((result["width"] as? Int) ?? 0, (result["height"] as? Int) ?? 0)
                if let path = result["path"] as? String {
                    return ExportReply(written: URL(fileURLWithPath: path), width: size.0, height: size.1)
                }
                if hold, let temp = result["temp"] as? String {
                    return ExportReply(width: size.0, height: size.1, temp: URL(fileURLWithPath: temp), document: opened)
                }
            }
            return ExportReply(kind: (answer["kind"] as? String) ?? "exportFailed",
                               error: (answer["error"] as? String).map { Self.unnamed($0, original) },
                               leftover: (answer["leftover"] as? String).map { URL(fileURLWithPath: $0) })
        }
    }

    /// G1d: Film Grain added to a held export's file (`file`, a TIFF or PNG at the export's final size, the grain scaled to
    /// that frame), its last change to the pixels: after the Neural Denoise mix and the heals, before the credit and a
    /// print's conversion. `grain` is the stored `lt:grain` text; nil when it adds none, and the file is not touched.
    func addGrain(_ grain: String?, of original: URL, to file: URL, settings: ExportSettings) async throws -> ExportRewrite.Outcome? {
        guard let wanted = GrainSettings.read(grain).grain, wanted.amount > 0,
              let object = try? JSONSerialization.jsonObject(with: Data((EditSession.grainArguments(wanted).last ?? "null").utf8))
        else { return nil }
        await enter(.background)
        defer { leave() }
        let id = try await enginePhoto(of: original).id
        // The photo's Film Grain is changed here: the next picture of it puts its own back.
        applied[id] = nil
        _ = try await command("lt.grain", ["id": id, "grain": object])
        let handle = self.handle
        return await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: ExportRewrite.rewrite(file, settings: settings) { Self.grained($0, handle: handle, photo: id) })
            }
        }
    }

    /// `image` with the photo's Film Grain over its whole frame, in its own colour space and bit depth.
    private nonisolated static func grained(_ image: CGImage, handle: EngineHandle, photo: UInt64) -> Result<CGImage, ExportRewrite.Problem> {
        let depth = image.bitsPerComponent
        guard [8, 16].contains(depth), let space = image.colorSpace, space.model == .rgb,
              var buffer = PixelBlend.buffer(image, depth: depth, space: space) else {
            return .failure(.init(words: "the picture is not 8 or 16-bit RGB"))
        }
        let status = buffer.bytes.withUnsafeMutableBytes { raw in
            lt_grain_apply(handle.pointer, photo, raw.baseAddress, UInt32(buffer.width), UInt32(buffer.height), UInt32(buffer.stride),
                           UInt32(depth), 4, 0, 0, UInt32(buffer.width), UInt32(buffer.height))
        }
        guard status == LT_GRAIN_OK, let out = PixelBlend.image(buffer, space: space) else {
            return .failure(.init(words: "the engine could not add it (\(status))"))
        }
        return .success(out)
    }

    /// ND-TONE: a DNG of `original`'s raw with the colour the engine opens it with (its look fitted to the camera's JPEG,
    /// as DNG colour tags), written to `target`, a new file (engine/src/camera_colour.rs). Neural Denoise's result takes
    /// its colour tags, so it develops with the RAW's tone and white balance.
    func writeCameraColourDng(of original: URL, to target: URL) async throws {
        let photo = try await open(original, document: nil, priority: .background)
        defer { closePhoto(photo) }
        try await exclusive(photo, .background) { id in
            _ = try await self.command("lt.cameraColourDng", ["id": id, "target": target.path])
        }
    }

    /// DN1: the engine starts some export errors with the photo's file name (Denoise, AI Defringe); every list of
    /// failures already names the photo, so it is left out here.
    nonisolated static func unnamed(_ error: String, _ original: URL) -> String {
        let name = original.lastPathComponent + ": "
        return error.hasPrefix(name) ? String(error.dropFirst(name.count)) : error
    }

    /// The export's own copy of the photo's edits: `document` in place of the opened one, the starting profile for an
    /// unknown one, and the print layer added. Returns the settings document as opened.
    private func prepareExport(_ photo: PhotoID, document: String?, printLayer: PrintLayer?) async throws -> String? {
        if let document { photos[photo]?.settings.document = document }
        let opened = photos[photo].map { $0.settings.document ?? $0.settings.base }
        if let opened, let profile = Self.exportProfile(opened: opened) {
            photos[photo]?.settings.profile = profile
        }
        if let printLayer, !printLayer.isEmpty {
            let (values, catalogue) = (try await controlValues(of: photo), try await catalogue())
            photos[photo]?.settings.edits = printLayer.values(over: values, in: catalogue)
        }
        return opened
    }

    /// SP4: the picture the heal tool fills on (full size, crop off), made from the saved edit plus `printLayer` exactly
    /// as Export for Print renders it, so a print's heals can be filled again on it (PrintHeals).
    func printHealPicture(_ original: URL, printLayer: PrintLayer, document: String? = nil) async throws -> CGImage {
        let photo = try await open(original, document: document, priority: .background)
        defer { closePhoto(photo) }
        _ = try await prepareExport(photo, document: document, printLayer: printLayer)
        // G1d: a fill's input never carries Film Grain (it would be filled into the patch).
        return try await fullSize(of: photo, priority: .background, flags: LT_RENDER_NO_CROP | LT_RENDER_NO_GRAIN)
    }

    /// (Color since 2026-12-03, Neutral from 2026-12-02): an export of a photo whose opened document names no profile (S-A's
    /// unknown profile) starts from the starting profile explicitly; nil (its own profile) for any profile it names, `lc.color` included. Only the export's
    /// own copy of the edits is changed, never a sidecar, an editor or the picker's rules.
    nonisolated static func exportProfile(opened document: String) -> String? {
        EditState.profileID(inSettings: document) == EditSettings.unknownProfile ? startingProfile : nil
    }

    // MARK: What the editor asks besides pictures (EditSession.Environment.embedded)

    /// The controls the panel offers, as this engine lists them (the same shape as `lightcraft-cli controls --json`).
    func catalogue() async throws -> ControlCatalogue {
        await enter(.editor)
        defer { leave() }
        guard let list = try await command("develop.controls", [:]), let data = try? JSONSerialization.data(withJSONObject: list),
              let catalogue = try? ControlCatalogue.decode(data) else { throw RenderEngineError.other("The develop engine gave no control list.") }
        return catalogue
    }

    /// The original's own value of every control that is not at its default (EditSettings.base).
    func baseValues(of original: URL, catalogue: ControlCatalogue) async throws -> [String: Double] {
        let photo = try await open(original)
        defer { closePhoto(photo) }
        return try await controlValues(of: photo).filter { id, value in catalogue[id].map { value != $0.defaultValue } ?? false }
    }

    /// The original's settings with `overrides` applied (over `document` when one is named), as `lc:settings` JSON: what
    /// a save writes (through SidecarWriter).
    func settings(of original: URL, overrides: [String: Double], profile: String? = nil, document: String? = nil) async throws -> String {
        let photo = try await open(original, document: document)
        defer { closePhoto(photo) }
        try setEdits(values: overrides, profile: profile, document: document, of: photo)
        return try await settings(of: photo)
    }

    /// E0: the settings document and every control's value for these edits, after one command when one is named. The
    /// command changes only the engine's copy, which is set back before the photo's next picture; it never saves.
    func developed(of original: URL, overrides: [String: Double], profile: String?, document: String?,
                   command: (id: String, params: String)?) async throws -> (document: String, controls: [String: Double]) {
        var params: [String: Any] = [:]
        if let command {
            guard let object = try? JSONSerialization.jsonObject(with: Data(command.params.utf8)) as? [String: Any] else {
                throw RenderEngineError.badSettings(command.params)
            }
            params = object
        }
        let photo = try await open(original, document: document)
        defer { closePhoto(photo) }
        try setEdits(values: overrides, profile: profile, document: document, of: photo)
        return try await exclusive(photo, .editor) { id in
            if let command {
                self.applied[id] = nil
                _ = try await self.command(command.id, params)
            }
            let text = try await self.settingsText(of: id)
            let list = try await self.command("develop.controls", [:]) as? [[String: Any]] ?? []
            return (text, Self.controlValues(list))
        }
    }

    /// The profile the photo has as opened (its sidecar's `profile.id`; `startingProfile` when its files name no look).
    func baseProfile(of original: URL) async throws -> String {
        let photo = try await open(original)
        defer { closePhoto(photo) }
        return try Self.ownProfile(inAnswer: try await settings(of: photo))
    }

    /// S-A: the engine always writes `profile.id`, so an answer without one is a failed read (never `lc.color`).
    nonisolated static func ownProfile(inAnswer text: String) throws -> String {
        let id = EditState.profileID(inSettings: text)
        guard id != EditSettings.unknownProfile else { throw RenderEngineError.other(EditWords.profileUnknown) }
        return id
    }

    /// The engine's own profile list (`profiles.list`), in its order.
    func profiles() async throws -> [ProfileChoice] {
        await enter(.editor)
        defer { leave() }
        return ProfileChoice.decode(try await command("profiles.list", [:]) as? [[String: Any]] ?? [])
    }

    /// The denoise models in LightTable's folder, Classic first (`denoise.models.list`). Needs no photo.
    func denoiseModels() async throws -> [DenoiseModelChoice] {
        await enter(.editor)
        defer { leave() }
        return DenoiseModelList.parse(try await command("denoise.models.list", [:]) as? [String: Any] ?? [:])
    }

    /// DF1: whether an AI Defringe model is installed (one just put in the folder is installed by this ask), and where
    /// one goes. Needs no photo.
    func aiDefringeStatus() async -> AIDefringeStatus {
        await enter(.editor)
        defer { leave() }
        return AIDefringeStatus.parse((try? await command("lt.aiDefringe", [:])) as? [String: Any] ?? [:])
    }

    /// DF1: the active photo's AI Defringe correction, made now if it is on and has none (the editor's first picture
    /// waits for it once; it stays in the engine's memory after). Grid previews never make one: they show it only once
    /// the editor has. A failure leaves the picture without it (the wrapper does not try that photo again); an export
    /// makes its own and fails with the reason.
    private func makeAIDefringe() async {
        _ = try? await command("lt.aiDefringe", ["make": true])
    }

    /// Chooses an installed model, or Classic (`DenoiseModelChoice.classicID`), for every photo.
    func selectDenoiseModel(_ id: String) async throws {
        await enter(.editor)
        defer { leave() }
        let request = DenoiseModelList.selectCommand(id)
        _ = try await command(request.id, request.params)
    }

    /// The settings document and every control's value once the preset `id` in `file` is applied at `amount` percent over
    /// `overrides`. The document carries what no control does (treatment, profile, point curves, white balance).
    func presetValues(of original: URL, overrides: [String: Double], profile: String? = nil, document: String? = nil, file: URL, id: String, amount: Int) async throws -> EditSession.Developed {
        let photo = try await open(original, document: document)
        defer { closePhoto(photo) }
        try setEdits(values: overrides, profile: profile, document: document, of: photo)
        return try await presetValues(of: photo, file: file, id: id, amount: amount)
    }

    /// Every control's current value for this photo (its settings and edits applied), from `develop.controls`.
    func controlValues(of photo: PhotoID) async throws -> [String: Double] {
        try await exclusive(photo, .editor) { _ in
            let list = try await self.command("develop.controls", [:]) as? [[String: Any]] ?? []
            return Self.controlValues(list)
        }
    }

    /// The photo's settings with a preset (file, id) applied at `amount` percent over its edits, as the engine's document
    /// and control values. The preset changes only the engine's copy, which is set back before the photo's next picture.
    func presetValues(of photo: PhotoID, file: URL, id: String, amount: Int) async throws -> EditSession.Developed {
        try await exclusive(photo, .editor) {
            _ = try await self.command("preset.import", ["paths": [file.path]])
            self.applied[$0] = nil
            _ = try await self.command("preset.apply", ["id": id, "amount": min(max(amount, 0), 200)])
            let text = try await self.settingsText(of: $0)
            let list = try await self.command("develop.controls", [:]) as? [[String: Any]] ?? []
            return EditSession.Developed(document: text, controls: Self.controlValues(list))
        }
    }

    // MARK: The one slot

    /// Runs `work` (given the engine's id of the photo) with the slot held and the photo's settings in the engine, its
    /// photo active. With `dropIfOlderThanNewest`, a request that is no longer the newest for its photo by the time its
    /// turn comes is dropped without running.
    private func exclusive<T: Sendable>(_ photo: PhotoID, _ priority: CLIRenderEngine.Priority, dropIfOlderThanNewest request: UInt64? = nil,
                                        ifStillWanted wanted: () -> Bool = { true },
                                        _ work: (UInt64) async throws -> T) async throws -> T {
        await Perf.measure("slot.wait", note: priority == .editor ? "editor" : "background") { await enter(priority) }
        defer { leave() }
        guard let opened = photos[photo], originals[opened.original] != nil else { throw RenderEngineError.unknownPhoto(photo) }
        if request.map({ $0 < opened.newest }) == true || !wanted() {
            Perf.event("render.dropped")
            throw RenderEngineError.cancelled
        }
        let id = try await Perf.measure("render.select") {
            try CLIRenderEngine.reachable(opened.original)
            let found = try await enginePhoto(of: opened.original)
            originals[opened.original] = found
            try await follow(found.id, to: opened.original)
            _ = try await command("library.select", ["ids": [found.id], "active": found.id])
            return found.id
        }
        let unchanged = applied[id] == opened.settings
        try await Perf.measure("render.apply", note: unchanged ? "same" : "changed") { try await apply(opened.settings, to: id) }
        return try await work(id)
    }

    /// Sets the engine's copy of the active photo to exactly `settings`, unless it already is.
    private func apply(_ settings: Applied, to id: UInt64) async throws {
        guard applied[id] != settings else { return }
        // Half applied is not known: forgotten until all of it has gone in.
        applied[id] = nil
        let start = settings.document ?? settings.base
        guard let base = try? JSONSerialization.jsonObject(with: Data(start.utf8)) else {
            throw RenderEngineError.badSettings(start)
        }
        _ = try await command("lt.replaceSettings", ["id": id, "settings": base])
        // G1c: Film Grain lives beside the settings in the wrapper, set with them every time.
        let grain = settings.grain.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } ?? NSNull()
        _ = try await command("lt.grain", ["id": id, "grain": grain])
        if let partial = settings.partial, let object = try? JSONSerialization.jsonObject(with: Data(partial.utf8)) {
            _ = try await command("develop.merge", ["settings": object])
        }
        if let profile = settings.profile {
            _ = try await command("develop.profile", ["id": profile])
        }
        if !settings.edits.isEmpty {
            _ = try await command("develop.set", ["values": settings.edits])
        }
        applied[id] = settings
    }

    /// Whose turn is next is EngineSlotPolicy's (PERF3): editor first, background only once the editor has gone quiet.
    private func enter(_ priority: CLIRenderEngine.Priority) async {
        nextTicket += 1
        let ticket = nextTicket
        if slot.ask(priority == .editor ? .editor : .background, ticket: ticket, now: .now) { return }
        let parkedAt = ContinuousClock.now
        await withCheckedContinuation {
            parked[ticket] = $0
            scheduleWake()
        }
        // P0-FIX: background work waits behind the editor by design, so only a much longer wait is worth a line.
        let waited = ContinuousClock.now - parkedAt
        if waited > (priority == .editor ? EditFlowLog.slowWait : EditFlowLog.slowWait * 5) {
            let (seconds, lane) = (EditFlowLog.seconds(waited), priority == .editor ? "editor" : "background")
            EditFlowLog.log.notice("engine job waited \(seconds, privacy: .public) s to start (\(lane, privacy: .public))")
        }
    }

    private func leave() {
        if let next = slot.release(now: .now) { parked.removeValue(forKey: next)?.resume() }
        scheduleWake()
    }

    /// A background request held off while the slot is free starts when the hold-off ends (or later, if the editor
    /// was busy again meanwhile).
    private func scheduleWake() {
        guard let at = slot.wakeAt(now: .now) else { return }
        wakeTask?.cancel()
        wakeTask = Task { [weak self] in
            guard (try? await Task.sleep(until: at, clock: .continuous)) != nil else { return }
            await self?.wake()
        }
    }

    private func wake() {
        if let next = slot.wake(now: .now) { parked.removeValue(forKey: next)?.resume() }
        scheduleWake()
    }

    // MARK: Calling the engine (always on its queue)

    private func command(_ id: String, _ params: [String: Any]) async throws -> Any? {
        let object = try await reply(id, params)
        guard object["ok"] as? Bool == true else {
            throw RenderEngineError.other((object["error"] as? String) ?? "The develop engine refused \(id).")
        }
        return object["result"]
    }

    /// The engine's whole answer, `{ok, result}` or `{ok: false, kind, error, ...}`.
    private func reply(_ id: String, _ params: [String: Any]) async throws -> [String: Any] {
        guard let data = try? JSONSerialization.data(withJSONObject: params), let text = String(data: data, encoding: .utf8) else {
            throw RenderEngineError.other("A request to the develop engine could not be written.")
        }
        let handle = self.handle
        let reply: String = await withCheckedContinuation { continuation in
            queue.async {
                let raw = lt_execute(handle.pointer, id, text)
                let reply = raw.map { String(cString: $0) } ?? ""
                lt_string_free(raw)
                continuation.resume(returning: reply)
            }
        }
        guard let object = try? JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any] else {
            throw RenderEngineError.other("The develop engine gave no answer.")
        }
        return object
    }

    /// The engine's photo for an original, importing it (add only, where it is) the first time. A byte-identical copy
    /// of one already open is that photo. SPEED-KEEP: another file at the same path is another photo, so none of the
    /// first one's kept pictures, nor its camera, stand in for it.
    private func enginePhoto(of original: URL) async throws -> Known {
        let file = PathStamp.of(original)
        if let known = originals[original], !Self.replaced(known.file, by: file) { return known }
        if let old = enginePaths.first(where: { $0.value.url == original }), Self.replaced(old.value.file, by: file) {
            // The engine passes over a path it has a photo at. That photo is pointed at an empty packet, which frees the
            // path and lets its pictures go; `follow` points it at a copy of its own file when one is asked for.
            _ = try await command("photo.relink", ["id": old.key, "path": Self.emptySidecar().path])
            enginePaths[old.key] = nil
            applied[old.key] = nil
        }
        originals[original] = nil
        let report = try await command("library.import", ["paths": [original.path], "mode": "add"]) as? [String: Any]
        let fresh = ((report?["imported"] as? [Any])?.first).flatMap(Self.number)
        let duplicate = ((report?["duplicates"] as? [[String: Any]])?.first?["existing"]).flatMap(Self.number)
        guard let found = fresh ?? duplicate else {
            throw RenderEngineError.other("The develop engine could not open \(original.lastPathComponent).")
        }
        if fresh != nil { enginePaths[found] = (original, file) }
        return Known(id: found, file: file)
    }

    /// Whether another file is there now, by its size and date. One that can't be read just now is not another file.
    private nonisolated static func replaced(_ was: PathStamp?, by now: PathStamp?) -> Bool {
        guard let was, let now else { return false }
        return was.size != now.size || was.mtime != now.mtime
    }

    /// The sidecar's `lc:settings`, or nil when it has none. A sidecar that is there but can't be read is an error, never
    /// a fresh start from the camera's defaults, which the next save would write over its real settings.
    private static func sidecarReader(_ sidecar: URL, of original: URL) throws -> SidecarReader {
        let unusable = { (why: String) in
            RenderEngineError.other("\(original.lastPathComponent) can't be shown with its edits: its sidecar \(sidecar.lastPathComponent) \(why). Nothing was changed.")
        }
        guard let data = try? Data(contentsOf: sidecar) else { throw unusable("can't be opened") }
        guard let reader = SidecarReader.read(data) else { throw unusable("isn't valid XMP") }
        return reader
    }

    private static func lightCraftSettings(in reader: SidecarReader, sidecar: URL, of original: URL) throws -> String? {
        let unusable = { (why: String) in
            RenderEngineError.other("\(original.lastPathComponent) can't be shown with its edits: its sidecar \(sidecar.lastPathComponent) \(why). Nothing was changed.")
        }
        guard let lc = reader.lcSettings else { return nil }
        guard (try? JSONSerialization.jsonObject(with: Data(lc.utf8))) is [String: Any] else { throw unusable("holds LightCraft settings that aren't valid") }
        return lc
    }

    /// The engine's own reading of an original with no `lc:settings`, from this path's own files. FIN1 (the user,
    /// 2026-12-03): the untouched RAW, as HIST2's Original (`untouchedSettings`): an empty packet stands in for the
    /// sidecar, so Lightroom's `crs:` (crop, lens profile, everything) is never read; they stay in the sidecar, unused.
    /// So a byte-identical copy, one engine photo, still gets its own look. Asked again whenever the original or its
    /// sidecar changes.
    private func look(of id: UInt64, at original: URL, sidecar: URL?) async throws -> String {
        let stamp = [original, sidecar].compactMap { $0 }.map { url in
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            let date = (attributes?[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
            return "\(url.path)|\(date)|\((attributes?[.size] as? NSNumber)?.int64Value ?? -1)"
        }
        if let known = looks[original], known.id == id, known.stamp == stamp { return known.own ? known.text : Self.withDenoiseRule(known.text, original) }
        // No Lightroom crop is read, so LightroomCropReading has nothing to correct here any more. A file whose own XMP
        // holds LightTable's `lc:settings` (and no sidecar) is still read from it: those are LightTable's edits.
        let own = sidecar == nil && CLIUntouched.ownSettings(original)
        let packet = own ? nil : try Self.emptySidecar()
        let text = try await engineLook(of: id, at: original, sidecar: packet, startingProfile: Self.startingProfile)
        looks[original] = (id, stamp, text, own)
        // LL-e: a file whose own XMP holds LightTable's edits is not untouched, so no denoise rule starts it.
        return own ? text : Self.withDenoiseRule(text, original)
    }

    /// LL-e: the denoise rules an untouched photo starts from; a test puts its own.
    nonisolated(unsafe) static var denoiseRules: @Sendable () -> [DenoiseRule] = { DenoiseStart.read() }

    /// LL-e: an untouched photo's start with its camera and ISO's Classic Denoise rule, like the starting profile: shown
    /// and exported from the start, and kept when the photo is first saved. Asked again at each open, so a changed rule
    /// counts until then. HIST2's Original (`untouchedSettings`) stays without it.
    private nonisolated static func withDenoiseRule(_ text: String, _ original: URL) -> String {
        let rules = denoiseRules()
        guard !rules.isEmpty else { return text }
        let details = PhotoDetails.read(original)
        return DenoiseStart.applied(to: text, model: details.model, iso: details.iso, rules: rules)
    }

    /// S4 (PROF1: Color since 2026-12-03, Neutral from 2026-12-02, Vivid before): the profile a photo starts from when neither its sidecar nor its own XMP
    /// says anything about its look (no `lc:settings` and no camera-raw property under any prefix, in either). An
    /// export through the linked-in engine opens the same way, so it starts from this too; the CLI exporter does not. Its base profile is then this, so what the
    /// picker shows, a revert and a save all agree with the picture. Any profile the files name is left as read.
    static let startingProfile = "lc.color"

    private func engineLook(of id: UInt64, at original: URL, sidecar: URL?, startingProfile: String? = nil) async throws -> String {
        var params: [String: Any] = ["id": id, "path": original.path]
        if let sidecar { params["sidecar"] = sidecar.path }
        if let startingProfile { params["defaultProfile"] = startingProfile }
        return try Self.settingsText(try await command("lt.look", params))
    }

    /// HIST2: the Original, the untouched RAW: the engine's reading of the photo with no sidecar settings at all (an empty
    /// packet stands in for its sidecar, so neither `lc:settings` nor Lightroom's `crs:` is read), from LightTable's own
    /// start (`startingProfile` unless the file's own XMP names a look). Reads only; nothing is written beside the photo.
    func untouchedSettings(of original: URL) async throws -> String {
        await startupImport.finished()
        try CLIRenderEngine.reachable(original)
        await enter(.editor)
        defer { leave() }
        let empty = try Self.emptySidecar()
        return try await engineLook(of: try await enginePhoto(of: original).id, at: original, sidecar: empty, startingProfile: Self.startingProfile)
    }

    /// An empty XMP packet in this run's temporary folder, written once per process.
    private nonisolated static func emptySidecar() throws -> URL {
        let url = FileManager.default.runTemporaryDirectory.appending(path: "lighttable-untouched-\(getpid()).xmp")
        if !FileManager.default.fileExists(atPath: url.path) {
            let packet = #"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about=""/></rdf:RDF></x:xmpmeta>"#
            try Data(packet.utf8).write(to: url, options: .atomic)
        }
        return url
    }

    /// #2687 canary only: the engine's own reading of an original (`lt.look`), before LightroomCropReading corrects it.
    func engineLook(of original: URL) async throws -> String {
        await enter(.editor)
        defer { leave() }
        return try await engineLook(of: try await enginePhoto(of: original).id, at: original, sidecar: LightCraft.sidecar(of: original))
    }

    /// Byte-identical copies are one engine photo, read from the file it was first opened at. When that file has gone
    /// (moved, renamed, its disk ejected, another put in its place), the photo is pointed at this copy, which the caller
    /// has checked is there.
    private func follow(_ id: UInt64, to original: URL) async throws {
        if let at = enginePaths[id] {
            guard at.url != original else { return }
            if let file = PathStamp.of(at.url), !Self.replaced(at.file, by: file) { return }
        }
        _ = try await command("photo.relink", ["id": id, "path": original.path])
        enginePaths[id] = (original, PathStamp.of(original))
        applied[id] = nil
    }

    /// A photo's settings as `lc:settings` JSON text, compact with sorted keys (as EditCLIBridge gives them).
    private func settingsText(of id: UInt64) async throws -> String {
        try Self.settingsText(try await command("develop.get", ["id": id]))
    }

    private nonisolated static func settingsText(_ object: Any?) throws -> String {
        guard let object, let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else { throw RenderEngineError.other("The develop engine gave no settings.") }
        return text
    }

    /// A photo rendered to fit the box (0 x 0: its own size), or only `region` of the frame drawn at that box; `mask` shown
    /// over it when one is named.
    private func pixels(of id: UInt64, width: Int, height: Int, flags: UInt32, requestID: UInt64,
                        region: PixelRect? = nil, mask: UInt32? = nil) async throws -> RenderedImage {
        let handle = self.handle
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let (w, h) = (UInt32(clamping: width), UInt32(clamping: height))
                let made = Perf.measure("render.engine", note: (flags & LT_RENDER_DRAFT != 0 ? "draft " : "full ") + Self.stageNote(handle.pointer)) {
                    switch (region, mask) {
                    case let (region?, mask?):
                        lt_render_region_mask(handle.pointer, id, mask, w, h, UInt32(clamping: region.x), UInt32(clamping: region.y),
                                              UInt32(clamping: region.width), UInt32(clamping: region.height), flags, requestID)
                    case let (region?, nil):
                        lt_render_region(handle.pointer, id, w, h, UInt32(clamping: region.x), UInt32(clamping: region.y),
                                         UInt32(clamping: region.width), UInt32(clamping: region.height), flags, requestID)
                    case let (nil, mask?):
                        lt_render_mask(handle.pointer, id, mask, w, h, flags, requestID)
                    case (nil, nil):
                        lt_render(handle.pointer, id, w, h, flags, requestID)
                    }
                }
                guard let image = made else {
                    continuation.resume(throwing: RenderEngineError.other("The develop engine gave no picture."))
                    return
                }
                defer { lt_image_free(image) }
                let picture = image.pointee
                if let error = picture.error {
                    continuation.resume(throwing: RenderEngineError.other(String(cString: error)))
                    return
                }
                let rgba = Perf.measure("render.copy") { picture.pixels.map { Data(bytes: $0, count: picture.pixels_len) } ?? Data() }
                continuation.resume(returning: RenderedImage(width: Int(picture.width), height: Int(picture.height), stride: Int(picture.stride),
                                                             rgba: rgba, requestID: picture.request_id))
            }
        }
    }

    // MARK: Memory (MEM1)

    /// MEM1: the wrapper's stage caches (`lt.stageStats`, after any render already on the engine's queue) and how many
    /// originals this engine has opened. Nil when the engine gives no answer.
    func memoryReading() async -> EngineMemoryReading? {
        guard let result = try? await command("lt.stageStats", [:]) as? [String: Any] else { return nil }
        return EngineMemoryReading(stages: .init(result["stages"]), regionStages: .init(result["regionStages"]),
                                   photosKnown: Set(originals.values.map(\.id)).count)
    }

    /// MEM1: the fit stage caches after a render, for the render signpost's note. Only the perf recorder (the perf tests)
    /// reads a note, so the app never asks; called on the engine's queue.
    private nonisolated static func stageNote(_ pointer: OpaquePointer) -> String {
        let raw = lt_execute(pointer, "lt.stageStats", "{}")
        defer { lt_string_free(raw) }
        guard let raw, let object = try? JSONSerialization.jsonObject(with: Data(String(cString: raw).utf8)) as? [String: Any],
              let result = object["result"] as? [String: Any] else { return "stages ?" }
        let fit = EngineMemoryReading.Caches(result["stages"])
        return "stages \(fit.count) \(fit.bytes >> 20) MB gpu \(fit.gpuBytes >> 20) MB src~ \((fit.sourceBytesEstimate ?? 0) >> 20) MB"
    }

    // MARK: Conversions

    nonisolated static func values(_ arguments: [String]) -> [String: Double] {
        var values: [String: Double] = [:]
        var index = arguments.startIndex
        while index < arguments.endIndex {
            defer { index += 1 }
            guard arguments[index] == "--set", index + 1 < arguments.endIndex else { continue }
            index += 1
            let pair = arguments[index].split(separator: "=", maxSplits: 1).map(String.init)
            if pair.count == 2, let value = Double(pair[1]) { values[pair[0]] = value }
        }
        return values
    }

    nonisolated static func profile(_ arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: "--profile"), index + 1 < arguments.endIndex else { return nil }
        return arguments[index + 1]
    }

    /// G1c: the Film Grain text an editor named (`null` for none); nil when it named none.
    nonisolated static func grain(_ arguments: [String]) -> String? {
        guard let index = arguments.lastIndex(of: EditSession.grainFlag), index + 1 < arguments.endIndex else { return nil }
        return arguments[index + 1]
    }

    nonisolated static func document(_ arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: EditSession.documentFlag), index + 1 < arguments.endIndex else { return nil }
        return arguments[index + 1]
    }

    /// `profile.id` of a `develop.get` JSON text; the engine's identity when it holds none.
    nonisolated static func profileID(inSettings text: String) -> String { EditState.profileID(inSettings: text) }

    nonisolated static func controlValues(_ list: [[String: Any]]) -> [String: Double] {
        var values: [String: Double] = [:]
        for entry in list {
            if let id = entry["id"] as? String, let value = (entry["value"] as? NSNumber)?.doubleValue { values[id] = value }
        }
        return values
    }

    private nonisolated static func number(_ value: Any) -> UInt64? { (value as? NSNumber)?.uint64Value }

    nonisolated static func cgImage(_ image: RenderedImage) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: image.rgba as CFData) else { return nil }
        return CGImage(width: image.width, height: image.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: image.stride, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }

    private nonisolated static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

extension EditSession.Environment {
    /// S3b-1: the editor's answers from the linked-in engine instead of lightcraft-cli (EditCLIBridge is unchanged).
    /// Values go in as the CLI path writes them (each control's own decimals), so both save the same settings.
    static func embedded(_ engine: EmbeddedRenderEngine, catalogue: ControlCatalogue, idle: Duration = .milliseconds(1500)) -> Self {
        let held: @Sendable ([String: Double]) -> [String: Double] = { overrides in
            overrides.reduce(into: [:]) { out, edit in
                guard let control = catalogue[edit.key] else { return }
                out[edit.key] = Double(control.text(edit.value)) ?? edit.value
            }
        }
        return Self(settings: { try await engine.settings(of: $0, overrides: held($1.overrides), profile: $1.profile, document: $1.document) },
                    base: { try await engine.baseValues(of: $0, catalogue: catalogue) },
                    preset: { original, edits, file, id, amount in
                        let developed = try await engine.presetValues(of: original, overrides: held(edits.overrides), profile: edits.profile,
                                                                      document: edits.document, file: file, id: id, amount: amount)
                        return EditSession.EditPresetAnswer(document: developed.document, controls: developed.controls)
                    }, idle: idle,
                    baseProfile: { try await engine.baseProfile(of: $0) },
                    profiles: { try await engine.profiles() },
                    // E0: the document as opened is the engine's own reading of the photo (its sidecar's settings).
                    document: { try await engine.settings(of: $0, overrides: [:]) },
                    develop: { original, edits, command in
                        let developed = try await engine.developed(of: original, overrides: held(edits.overrides), profile: edits.profile,
                                                                   document: edits.document, command: command.map { ($0.id, $0.params) })
                        return EditSession.Developed(document: developed.document, controls: developed.controls)
                    }, neuralPicture: { original, arguments in
                        await FullSizePictures.editedImage(original, arguments: arguments, engine: engine, cropTool: true)
                    }, neuralRegion: { original, arguments, area in
                        await FullSizePictures.editedRegion(original, arguments: arguments, engine: engine, area: area)
                    }, maskPlace: { original, arguments, points in
                        let photo = try await engine.open(original)
                        do {
                            try await engine.setEdits(arguments, of: photo)
                            let moved = try await engine.maskPoints(points, to: .mask, of: photo)
                            let size = try await engine.maskFrameSize(of: photo)
                            await engine.closePhoto(photo)
                            return (moved, size)
                        } catch {
                            await engine.closePhoto(photo)
                            throw error
                        }
                    }, untouched: { original in
                        let document = try await engine.untouchedSettings(of: original)
                        let developed = try await engine.developed(of: original, overrides: [:], profile: nil, document: document, command: nil)
                        return EditSession.Developed(document: developed.document, controls: developed.controls)
                    })
    }
}

/// PERF3: who gets the engine's one slot next. The editor (the loupe: open, pictures, drags) always first. Background
/// work (the grid's developed previews) starts only when no editor request waits and the editor has been quiet for
/// `holdOff`, so a photo switch does not queue behind a grid render begun in the gap between a save and the next
/// photo's open. The grid refreshes at the editor's first 150 ms pause. No overdue cap on purpose: without preemption
/// (PERF3 step 3) a forced background turn lands at the next free moment, which is a photo switch (measured: a 3 s or
/// 10 s cap cost a 0.9 to 1.3 s session open). Pure (the time is passed in), so tests need no clock.
struct EngineSlotPolicy {
    enum Turn: Equatable { case editor, background }

    var holdOff: Duration = .milliseconds(150)
    private(set) var holder: Turn?
    private(set) var lastEditor: ContinuousClock.Instant?
    private var waiting: [(turn: Turn, ticket: Int)] = []

    /// True: the slot is the caller's now. False: `ticket` waits until `release` or `wake` returns it.
    mutating func ask(_ turn: Turn, ticket: Int, now: ContinuousClock.Instant) -> Bool {
        if turn == .editor { lastEditor = now }
        if holder == nil, turn == .editor || (waiting.isEmpty && !heldOff(now)) {
            holder = turn
            return true
        }
        waiting.append((turn, ticket))
        return false
    }

    /// The holder is done; the ticket whose turn it is now, if any.
    mutating func release(now: ContinuousClock.Instant) -> Int? {
        if holder == .editor { lastEditor = now }
        holder = nil
        return next(now)
    }

    /// The hold-off ended with the slot free: the background ticket to start, if any.
    mutating func wake(now: ContinuousClock.Instant) -> Int? {
        holder == nil ? next(now) : nil
    }

    /// When a waiting background request may start while the slot is free; nil when nothing is held off.
    func wakeAt(now: ContinuousClock.Instant) -> ContinuousClock.Instant? {
        guard holder == nil, !waiting.isEmpty, heldOff(now), let lastEditor else { return nil }
        return lastEditor + holdOff
    }

    private func heldOff(_ now: ContinuousClock.Instant) -> Bool {
        lastEditor.map { now < $0 + holdOff } ?? false
    }

    private mutating func next(_ now: ContinuousClock.Instant) -> Int? {
        let index = waiting.firstIndex { $0.turn == .editor } ?? (heldOff(now) ? nil : waiting.indices.first)
        guard let index else { return nil }
        holder = waiting[index].turn
        return waiting.remove(at: index).ticket
    }
}

/// PERF3: the newest ask per key; an older ask still waiting is no longer wanted.
struct LatestWins<Key: Hashable> {
    private var asks: [Key: UInt64] = [:]
    private var count: UInt64 = 0

    mutating func take(_ key: Key) -> UInt64 {
        count += 1
        asks[key] = count
        return count
    }

    func isLatest(_ ask: UInt64, for key: Key) -> Bool { asks[key] == ask }

    mutating func finish(_ ask: UInt64, for key: Key) {
        if asks[key] == ask { asks[key] = nil }
    }
}
