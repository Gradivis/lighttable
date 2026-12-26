//
//  PrintLayerTests.swift
//  LightTableTests
//
//  SP2, from the caller: the print layer is kept per photo in picks.json beside everything else
//  there; one from a newer LightTable is never written over; changing it never touches the edit, its undo stack or the
//  sidecar; the render with it differs from the edit alone, by exactly the layer; Copy Settings, Paste and the Preset
//  record never carry it. Unique temporary folders only; nothing is deleted.
//

import AppKit
import LightTableKit
import XCTest

@MainActor
final class PrintLayerTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/compat", directoryHint: .isDirectory)
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
        Control(id: "light.contrast", label: "Contrast", section: "light", min: -100, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "centered"),
    ])

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTablePrintLayer/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        SaveNotice.shared.reset()
    }

    override func tearDown() { SaveNotice.shared.reset() }

    private var picks: URL { folder.appending(path: PhotoshootPicks.fileName) }

    private func entry(_ name: String) throws -> [String: Any]? {
        let json = try XCTUnwrap(JSONFile.read(picks))
        return ((json["photos"] as? [String: Any])?["originals"] as? [String: Any])?[name] as? [String: Any]
    }

    private func session(_ name: String) async throws -> EditSession {
        let raw = folder.appending(path: name)
        try Data("fake raw".utf8).write(to: raw)
        let environment = EditSession.Environment(settings: { _, _ in "{}" }, base: { _ in [:] }, idle: .seconds(600))
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: environment) { true }
        return try XCTUnwrap(opened)
    }

    private let brighter = PrintLayer(offsets: ["light.exposure": 0.3, "light.contrast": 20])

    // MARK: Kept per photo

    func testThePrintLayerIsKeptPerPhotoInPicksJsonBesideEverythingElse() throws {
        try Data(#"{"version":1,"photoshoot":"s","other":true,"photos":{"originals":{"A.CR3":{"rating":3,"mine":"kept","preset":{"id":"warm","name":"Warm"}}}}}"#.utf8)
            .write(to: picks)
        var read = try XCTUnwrap(PhotoshootPicks.mark(["A.CR3"], .print(brighter), side: .originals, in: folder, photoshoot: "s"))
        XCTAssertEqual(read.prints[.originals]?["A.CR3"], brighter)
        XCTAssertNil(read.prints[.originals]?["B.CR3"], "per photo: another photo has none")
        XCTAssertEqual(read.rating("A.CR3", side: .originals), 3)
        XCTAssertEqual(read.presets[.originals]?["A.CR3"], LastPreset(id: "warm", name: "Warm"))
        XCTAssertEqual(try XCTUnwrap(JSONFile.read(picks))["other"] as? Bool, true)
        let print = try XCTUnwrap(try entry("A.CR3")?["print"] as? [String: Any])
        XCTAssertEqual(print["v"] as? Int, 1)
        XCTAssertEqual(print["offsets"] as? [String: Double], ["light.exposure": 0.3, "light.contrast": 20])
        XCTAssertEqual(try entry("A.CR3")?["mine"] as? String, "kept")
        XCTAssertEqual(PhotoshootPicks.read(in: folder).prints[.originals]?["A.CR3"], brighter, "survives a reread (a relaunch)")

        // A key inside the layer that this version does not know survives the next write of it.
        var json = try XCTUnwrap(JSONFile.read(picks))
        var photos = try XCTUnwrap(json["photos"] as? [String: Any])
        var originals = try XCTUnwrap(photos["originals"] as? [String: Any])
        var a = try XCTUnwrap(originals["A.CR3"] as? [String: Any])
        a["print"] = ["v": 1, "offsets": ["light.exposure": 0.3], "paper": "lustre"]
        originals["A.CR3"] = a
        photos["originals"] = originals
        json["photos"] = photos
        try JSONSerialization.data(withJSONObject: json).write(to: picks)
        _ = try PhotoshootPicks.mark(["A.CR3"], .print(PrintLayer(offsets: ["light.exposure": 0.5])), side: .originals, in: folder, photoshoot: "s")
        XCTAssertEqual((try entry("A.CR3")?["print"] as? [String: Any])?["paper"] as? String, "lustre")

        read = try XCTUnwrap(PhotoshootPicks.mark(["A.CR3"], .print(nil), side: .originals, in: folder, photoshoot: "s"))
        XCTAssertNil(read.prints[.originals]?["A.CR3"], "Reset Print Layer: the layer goes")
        XCTAssertNil(try entry("A.CR3")?["print"])
        XCTAssertEqual(read.rating("A.CR3", side: .originals), 3, "and nothing else with it")
        _ = try PhotoshootPicks.mark(["A.CR3"], .print(PrintLayer(offsets: ["light.exposure": 0])), side: .originals, in: folder, photoshoot: "s")
        XCTAssertNil(try entry("A.CR3")?["print"], "a layer of zeros is no layer")
    }

    func testAPrintLayerFromANewerLightTableIsNeverWrittenOver() throws {
        let original = #"{"version":1,"photoshoot":"s","photos":{"originals":{"A.CR3":{"print":{"v":2,"offsets":{"light.exposure":1}}},"B.CR3":{"print":"bright"}}}}"#
        try Data(original.utf8).write(to: picks)
        let read = PhotoshootPicks.read(in: folder)
        XCTAssertNil(read.prints[.originals]?["A.CR3"], "a newer layer reads as none")
        XCTAssertNil(read.prints[.originals]?["B.CR3"], "so does one of another shape")
        for name in ["A.CR3", "B.CR3"] {
            XCTAssertThrowsError(try PhotoshootPicks.mark([name], .print(brighter), side: .originals, in: folder, photoshoot: "s"))
            XCTAssertThrowsError(try PhotoshootPicks.mark([name], .print(nil), side: .originals, in: folder, photoshoot: "s"))
        }
        XCTAssertEqual(try String(contentsOf: picks, encoding: .utf8), original, "left exactly as it was")
        _ = try PhotoshootPicks.mark(["A.CR3"], .rating(4), side: .originals, in: folder, photoshoot: "s")
        XCTAssertEqual((try entry("A.CR3")?["print"] as? [String: Any])?["v"] as? Int, 2, "a star rating leaves the newer layer alone")
    }

    func testTheSP2FixtureReads() throws {
        let read = PhotoshootPicks.read(in: fixtures.appending(path: "alpha-sp2", directoryHint: .isDirectory))
        XCTAssertEqual(read.prints[.originals]?["IMG_0001.CR3"], PrintLayer(offsets: ["light.exposure": 0.25, "color.saturation": -10]))
        XCTAssertEqual(read.rating("IMG_0001.CR3", side: .originals), 4)
        XCTAssertNil(read.prints[.originals]?["IMG_0002.CR3"])
    }

    // MARK: Never the edit

    func testPrintChangesNeverTouchTheEditItsUndoStackOrTheSidecar() async throws {
        let session = try await session("IMG_0001.CR2")
        let sidecar = folder.appending(path: "IMG_0001.xmp")
        let xmp = Data(#"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"/></x:xmpmeta>"#.utf8)
        try xmp.write(to: sidecar)
        session.edit { _ = $0.set(self.catalogue["light.exposure"]!, to: 0.7) }
        session.endGesture()
        let (history, revision, unsaved, job) = (session.history, session.revision, session.hasUnsavedEdits, EditRenderQueue.Job.of(session, drafts: false))

        // What the loupe's print panel does: each let-go slider and the reset is a picks.json mark, never a session call.
        for layer in [brighter, PrintLayer(offsets: ["light.exposure": -1]), nil] {
            _ = try PhotoshootPicks.mark(["IMG_0001.CR2"], .print(layer), side: .originals, in: folder, photoshoot: "s")
            _ = (layer ?? PrintLayer()).arguments(over: session.renderArguments, edits: session.edits, in: catalogue)
        }

        XCTAssertEqual(session.history, history, "no undo step")
        XCTAssertEqual(session.revision, revision)
        XCTAssertEqual(session.hasUnsavedEdits, unsaved, "nothing for the autosave")
        XCTAssertEqual(EditRenderQueue.Job.of(session, drafts: false), job, "the edit's own render is unchanged")
        XCTAssertEqual(try Data(contentsOf: sidecar), xmp, "the sidecar is byte for byte as it was")
        XCTAssertTrue(session.undo(), "undo takes back the edit, not a print change")
        XCTAssertEqual(session.edits.value(catalogue["light.exposure"]!), 0)
        XCTAssertFalse(session.undo(), "and there is nothing else on the stack")
    }

    // MARK: The render

    private actor ValueEngine: EditorEngine {
        nonisolated let info = LightTableKit.EngineInfo(version: "test", process: 0)
        nonisolated let key = "test"
        nonisolated let draftsAndRegions = true
        private var edits: [String] = []
        private(set) var asked: [[String]] = []
        func open(_ original: URL) async throws -> PhotoID { PhotoID("p") }
        func settings(of photo: PhotoID) async throws -> String { "{}" }
        func setSettings(_ json: String, of photo: PhotoID) async throws {}
        func setEdits(_ arguments: [String], of photo: PhotoID) async throws { edits = arguments; asked.append(arguments) }
        func closePhoto(_ photo: PhotoID) async {}
        func render(_ request: RenderRequest) async throws -> RenderedImage { try await render(request, priority: .editor) }
        /// One grey pixel whose level follows the exposure the engine was given, as the embedded engine reads it.
        func render(_ request: RenderRequest, priority: CLIRenderEngine.Priority) async throws -> RenderedImage {
            let exposure = EmbeddedRenderEngine.values(edits)["light.exposure"] ?? 0
            let level = UInt8(max(0, min(255, 128 + exposure * 40)))
            return RenderedImage(width: 1, height: 1, stride: 4, rgba: Data([level, level, level, 255]), requestID: request.requestID)
        }
        func develop(_ original: URL, to target: URL, maxPixelSize: Int) async throws {}
        func fullSize(_ original: URL) async throws -> CGImage { throw RenderEngineError.cancelled }
        func fullSize(of photo: PhotoID) async throws -> CGImage { throw RenderEngineError.cancelled }
    }

    func testTheRenderWithTheLayerDiffersFromTheEditAloneByTheLayer() async throws {
        let session = try await session("IMG_0002.CR2")
        XCTAssertTrue(session.pickProfile("lc.mono"))
        session.edit { _ = $0.set(self.catalogue["light.exposure"]!, to: 0.7) }
        session.endGesture()
        let engine = ValueEngine()
        let queue = EditRenderQueue.editor(for: session.original, engine: engine)
        let plain = EditRenderQueue.Job.of(session, drafts: false)
        var printed = plain
        printed.arguments = brighter.arguments(over: plain.arguments, edits: session.edits, in: catalogue)

        guard case let .picture(alone) = await queue.submit(plain), case let .picture(withLayer) = await queue.submit(printed) else {
            return XCTFail("both renders land")
        }
        XCTAssertNotEqual(alone.rgba, withLayer.rgba, "the print layer reaches the render")
        let sent = await engine.asked
        XCTAssertEqual(EmbeddedRenderEngine.values(sent[0]), ["light.exposure": 0.7])
        XCTAssertEqual(EmbeddedRenderEngine.values(sent[1]), ["light.exposure": 1.0, "light.contrast": 20], "the edit's value plus the layer's")
        XCTAssertEqual(EmbeddedRenderEngine.profile(sent[1]), "lc.mono", "everything else in the edit is as it was")
        XCTAssertEqual(sent[1].filter { $0 == "--set" }.count, 2, "one --set per control: the edit's own is replaced, not doubled")

        session.edit { _ = $0.set(self.catalogue["light.exposure"]!, to: 4.9) }
        let held = brighter.arguments(over: session.renderArguments, edits: session.edits, in: catalogue)
        XCTAssertEqual(EmbeddedRenderEngine.values(held)["light.exposure"], 5, "held to the control's range")
        XCTAssertEqual(PrintLayer().arguments(over: session.renderArguments, edits: session.edits, in: catalogue), session.renderArguments,
                       "no layer: the edit's own render")
    }

    // MARK: Never copied

    func testCopyPasteAndThePresetRecordNeverCarryThePrintLayer() async throws {
        let source = try await session("IMG_0003.CR2")
        source.edit { _ = $0.set(self.catalogue["light.exposure"]!, to: 0.7) }
        source.endGesture()
        _ = try PhotoshootPicks.mark(["IMG_0003.CR2"], .print(brighter), side: .originals, in: folder, photoshoot: "s")

        var clip = try await source.copySnapshot()
        XCTAssertEqual(clip.values["light.exposure"], 0.7, "Copy Settings takes the edit, never the print layer over it")
        XCTAssertEqual(clip.values["light.contrast"], 0)
        clip.groups = Set(EditCopyGroups.groups(for: catalogue).map(\.id))
        let target = try await session("IMG_0004.CR2")
        let pasted = try await target.paste(clip)
        XCTAssertTrue(pasted)
        XCTAssertEqual(target.edits.value(catalogue["light.exposure"]!), 0.7)
        XCTAssertNil(PhotoshootPicks.read(in: folder).prints[.originals]?["IMG_0004.CR2"], "Paste gives the target no print layer")

        _ = try PhotoshootPicks.mark(["IMG_0003.CR2"], .preset(LastPreset(id: "warm", name: "Warm")), side: .originals, in: folder, photoshoot: "s")
        XCTAssertEqual(PhotoshootPicks.read(in: folder).prints[.originals]?["IMG_0003.CR2"], brighter, "the Preset record leaves the layer alone")
        XCTAssertNil(try entry("IMG_0003.CR2")?["preset"].flatMap { ($0 as? [String: Any])?["print"] }, "and never holds it")
    }
}
