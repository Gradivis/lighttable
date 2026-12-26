//
//  SliceED1Tests.swift
//  LightTableTests
//
//  ED1: F full screen shows an edited photo's engine render at screen size, never its unedited
//  original; the last Preset applied to a photo is kept in picks.json and follows undo and redo; the last Preset clicked
//  is kept in preferences.json; Settings › Modules › Show Webshop hides the webshop's views only. Unique temporary
//  folders only; nothing is deleted.
//

import AppKit
import LightTableKit
import XCTest

@MainActor
final class SliceED1Tests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableED1/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        SaveNotice.shared.reset()
    }

    override func tearDown() { SaveNotice.shared.reset() }

    // MARK: A. Full screen


    func testAnEditedPhotoNeverShowsItsUneditedOriginal() {
        let (landed, original, stand) = ("render", "original", "stand")
        XCTAssertEqual(PhotoOnlyModel.picture(landed: landed, decodedOriginal: original, stand: stand, edits: true), "render")
        XCTAssertEqual(PhotoOnlyModel.picture(landed: nil, decodedOriginal: original, stand: stand, edits: true), "stand",
                       "until the render lands the caller's edited picture stands in")
        XCTAssertNil(PhotoOnlyModel.picture(landed: nil, decodedOriginal: original, stand: nil, edits: true), "black, never the original")
        XCTAssertEqual(PhotoOnlyModel.picture(landed: nil, decodedOriginal: original, stand: stand, edits: false), "original",
                       "a photo without edits keeps the fast path")
        XCTAssertEqual(PhotoOnlyModel.picture(landed: nil, decodedOriginal: nil, stand: stand, edits: false), "stand")
    }

    private actor ScreenEngine: EditorEngine {
        nonisolated let info = LightTableKit.EngineInfo(version: "test", process: 0)
        nonisolated let key = "test"
        nonisolated let draftsAndRegions = true
        let opens: Bool
        private(set) var asked: [(Int, Int, RenderFlags)] = []
        private(set) var edits: [[String]] = []
        private(set) var closed = 0
        init(opens: Bool = true) { self.opens = opens }
        func open(_ original: URL) async throws -> PhotoID {
            guard opens else { throw RenderEngineError.originalUnreachable(original.path) }
            return PhotoID("p")
        }
        func settings(of photo: PhotoID) async throws -> String { "{}" }
        func setSettings(_ json: String, of photo: PhotoID) async throws {}
        func setEdits(_ arguments: [String], of photo: PhotoID) async throws { edits.append(arguments) }
        func closePhoto(_ photo: PhotoID) async { closed += 1 }
        func render(_ request: RenderRequest) async throws -> RenderedImage { try await render(request, priority: .editor) }
        func render(_ request: RenderRequest, priority: CLIRenderEngine.Priority) async throws -> RenderedImage {
            asked.append((request.width, request.height, request.flags))
            return RenderedImage(width: 3, height: 2, stride: 12, rgba: Data(count: 24), requestID: request.requestID)
        }
        func develop(_ original: URL, to target: URL, maxPixelSize: Int) async throws {}
        func fullSize(_ original: URL) async throws -> CGImage { throw RenderEngineError.cancelled }
        func fullSize(of photo: PhotoID) async throws -> CGImage { throw RenderEngineError.cancelled }
    }

    func testFullScreenOfAnEditedPhotoIsTheEnginesRenderOfItsSavedEditsAtTheScreensSize() async throws {
        let engine = ScreenEngine()
        // Q1b2: the laptop's full screen (1512 x 982 points at 2x), its exact pixels, not a rounded square.
        let box = FitRenderSize.box(view: CGSize(width: 1512, height: 982), scale: 2)
        XCTAssertEqual(box, FitRenderSize.Box(width: 3024, height: 1964))
        let picture = await FullSizePictures.screenSized(URL(fileURLWithPath: "/nonexistent/IMG.CR3"), engine: engine, box: box)
        let image = try XCTUnwrap(picture)
        XCTAssertEqual(image.size, NSSize(width: 3, height: 2))
        let asked = await engine.asked
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(asked.first?.0, 3024)
        XCTAssertEqual(asked.first?.1, 1964)
        XCTAssertEqual(asked.first?.2.contains(.applyCrop), true, "cropped as the photo is shown")
        let edits = await engine.edits
        XCTAssertTrue(edits.isEmpty, "the saved edits as the engine opens them; nothing is set over them")
    }

    func testFullScreenOfAnUnreachableEditedPhotoGivesNothingRatherThanTheOriginal() async {
        let image = await FullSizePictures.screenSized(URL(fileURLWithPath: "/nonexistent/IMG.CR3"), engine: ScreenEngine(opens: false), box: FitRenderSize.Box(square: 2048))
        XCTAssertNil(image)
    }

    // MARK: C. The last Preset

    private let warm = LastPreset(id: "warm", name: "Warm")
    private let cool = LastPreset(id: "cool", name: "Cool")

    func testPresetStepsFollowUndoAndRedoAndIgnoreOtherEdits() {
        var steps = PresetSteps<Int>()
        let recorded = LastPreset(id: "old", name: "Old")
        steps.applied(warm, before: 0, after: 1, previous: recorded)
        XCTAssertEqual(steps.record(at: 1), .some(warm))
        XCTAssertEqual(steps.record(at: 0), .some(recorded), "undone: the record before it comes back")
        XCTAssertNil(steps.record(at: 5), "any other edits say nothing")
        steps.applied(cool, before: 1, after: 2, previous: warm)
        XCTAssertEqual(steps.record(at: 2), .some(cool))
        XCTAssertEqual(steps.record(at: 1), .some(warm), "one undo goes back to the first")
        XCTAssertEqual(steps.record(at: 0), .some(recorded), "two to what was recorded before both")
    }

    func testATryFromTheSameEditsReplacesTheStepAndKeepsWhatCameBefore() {
        var steps = PresetSteps<Int>()
        steps.applied(warm, before: 0, after: 1, previous: nil)
        steps.applied(cool, before: 0, after: 3, previous: warm)
        XCTAssertEqual(steps.record(at: 3), .some(cool))
        XCTAssertEqual(steps.record(at: 0), .some(nil), "back to no Preset, not to the one tried before")
        XCTAssertNil(steps.record(at: 1), "the replaced step is gone")
    }

    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
        Control(id: "light.contrast", label: "Contrast", section: "light", min: -100, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "centered"),
    ])

    private func session() async throws -> EditSession {
        let raw = folder.appending(path: "IMG_0001.CR3")
        try Data("fake raw".utf8).write(to: raw)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: folder.appending(path: "IMG_0001.xmp"))
        var environment = FakeEditBridge().environment
        environment.preset = { _, edits, _, id, amount in
            var values = edits.overrides
            values["light.contrast"] = (id == "warm" ? 20 : -20) * Double(amount) / 100
            return .init(controls: values)
        }
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: environment) { true }
        return try XCTUnwrap(opened)
    }

    private func preset(_ record: LastPreset) -> EditPreset {
        EditPreset(id: record.id, name: record.name, group: "Presets", file: URL(fileURLWithPath: "/presets/\(record.id).lcpreset"))
    }

    func testTheSessionsLastPresetFollowsApplyUndoRedoAndLaterEdits() async throws {
        let session = try await session()
        let recorded = LastPreset(id: "old", name: "Old")
        var told: [LastPreset?] = []
        session.seedLastPreset(recorded) { told.append($0) }
        XCTAssertEqual(session.lastPreset, recorded, "seeded from picks.json")

        try await session.applyPreset(preset(warm), amount: 100)
        session.endGesture()
        XCTAssertEqual(session.lastPreset, warm)
        session.edit { _ = $0.set(catalogue["light.exposure"]!, to: 1) }
        session.endGesture()
        XCTAssertEqual(session.lastPreset, warm, "a later edit keeps the record")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.lastPreset, warm, "undoing the later edit keeps it too")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.lastPreset, recorded, "undoing the apply puts the old record back")
        XCTAssertTrue(session.redo())
        XCTAssertEqual(session.lastPreset, warm, "redo brings it back")
        XCTAssertEqual(told, [warm, recorded, warm], "each change told once, for picks.json")
    }

    func testAHistoryJumpAcrossAPresetApplyMovesTheLastPresetToo() async throws {
        let session = try await session()
        let recorded = LastPreset(id: "old", name: "Old")
        session.seedLastPreset(recorded) { _ in }
        try await session.applyPreset(preset(warm), amount: 100)
        session.endGesture()
        XCTAssertEqual(session.lastPreset, warm)
        XCTAssertTrue(session.jump(to: 0))
        XCTAssertEqual(session.lastPreset, recorded, "a jump back before the apply puts the old record back, as undo does")
        XCTAssertTrue(session.jump(to: 1))
        XCTAssertEqual(session.lastPreset, warm)
    }

    func testTheLastPresetIsKeptInPicksJsonBesideEverythingElse() throws {
        try Data(#"{"version":1,"photoshoot":"s","other":true,"photos":{"originals":{"A.CR3":{"rating":3,"mine":"kept"}}}}"#.utf8)
            .write(to: folder.appending(path: PhotoshootPicks.fileName))
        var read = try XCTUnwrap(PhotoshootPicks.mark(["A.CR3"], .preset(warm), side: .originals, in: folder, photoshoot: "s"))
        XCTAssertEqual(read.presets[.originals]?["A.CR3"], warm)
        XCTAssertEqual(read.rating("A.CR3", side: .originals), 3)
        let json = try XCTUnwrap(JSONFile.read(folder.appending(path: PhotoshootPicks.fileName)))
        XCTAssertEqual(json["other"] as? Bool, true)
        let entry = ((json["photos"] as? [String: Any])?["originals"] as? [String: Any])?["A.CR3"] as? [String: Any]
        XCTAssertEqual(entry?["mine"] as? String, "kept")
        XCTAssertEqual(entry?["preset"] as? [String: String], ["id": "warm", "name": "Warm"])
        XCTAssertEqual(PhotoshootPicks.read(in: folder).presets[.originals]?["A.CR3"], warm, "survives a reread (a relaunch)")

        read = try XCTUnwrap(PhotoshootPicks.mark(["A.CR3"], .preset(nil), side: .originals, in: folder, photoshoot: "s"))
        XCTAssertNil(read.presets[.originals]?["A.CR3"], "undone to none: the record goes")
        XCTAssertEqual(read.rating("A.CR3", side: .originals), 3)

        var memory = PhotoshootPicks()
        memory.change("B.CR3", side: .originals, .preset(cool))
        XCTAssertEqual(memory.presets[.originals]?["B.CR3"], cool)
    }

    func testAPresetRecordOfAnotherShapeReadsAsNone() throws {
        try Data(#"{"version":1,"photoshoot":"s","photos":{"originals":{"A.CR3":{"preset":"Warm"},"B.CR3":{"preset":{"id":"x"}}}}}"#.utf8)
            .write(to: folder.appending(path: PhotoshootPicks.fileName))
        let read = PhotoshootPicks.read(in: folder)
        XCTAssertNil(read.presets[.originals]?["A.CR3"])
        XCTAssertNil(read.presets[.originals]?["B.CR3"])
    }

    func testTheLastPresetClickedIsKeptInPreferences() throws {
        let ui = UISettings(store: PreferencesStore(folder: folder))
        XCTAssertNil(ui.lastPreset)
        XCTAssertEqual(EditWords.lastPresetNote(ui.lastPreset), "", "an empty line until one is clicked")
        ui.lastPreset = "Warm"
        XCTAssertEqual(UISettings(store: PreferencesStore(folder: folder)).lastPreset, "Warm")
        XCTAssertEqual(EditWords.lastPresetNote("Warm"), "Last Preset: Warm")
        XCTAssertEqual(UISettings.kinds[UISettings.lastPresetKey].map { "\($0)" }, "text")
    }

    func testThePresetAppliedToThisPhotoLineNamesTheSessionsLastPreset() {
        XCTAssertEqual(EditWords.appliedPresetNote(nil), "", "an empty line while the photo has none")
        XCTAssertEqual(EditWords.appliedPresetNote("Warm"), "Preset Applied to this photo: Warm")
    }

    // MARK: D. Modules

    func testShowWebshopIsOnUntilTurnedOffAndKeptInPreferences() throws {
        let ui = UISettings(store: PreferencesStore(folder: folder))
        XCTAssertTrue(ui.isOn(.webshop), "nothing changes until he flips it")
        ui.set(.webshop, on: false)
        XCTAssertFalse(UISettings(store: PreferencesStore(folder: folder)).isOn(.webshop))
        let json = try XCTUnwrap(JSONFile.read(folder.appending(path: PreferencesStore.fileName)))
        XCTAssertEqual((json["ui"] as? [String: Any])?["showWebshop"] as? Bool, false)
        XCTAssertEqual(UISettings.kinds["showWebshop"].map { "\($0)" }, "bool")
        ui.set(.webshop, on: true)
        XCTAssertTrue(UISettings(store: PreferencesStore(folder: folder)).isOn(.webshop))
    }

    /// ASK-UX-f: the PhotoBomb switch is on by default, kept in preferences.json's `ui` map like every Modules switch
    /// (so it survives a relaunch and an update), and on again brings everything back.
    func testPhotoBombIsOnUntilTurnedOffAndKeptInPreferences() throws {
        let ui = UISettings(store: PreferencesStore(folder: folder))
        XCTAssertTrue(ui.isOn(.photoBomb), "unset reads as on: nothing changes until he flips it")
        XCTAssertEqual(ModuleSwitch.photoBomb.label, "PhotoBomb")
        ui.set(.photoBomb, on: false)
        XCTAssertFalse(UISettings(store: PreferencesStore(folder: folder)).isOn(.photoBomb), "read back off from the same store")
        let json = try XCTUnwrap(JSONFile.read(folder.appending(path: PreferencesStore.fileName)))
        XCTAssertEqual((json["ui"] as? [String: Any])?["photoBomb"] as? Bool, false)
        XCTAssertEqual(UISettings.kinds["photoBomb"].map { "\($0)" }, "bool")
        ui.set(.photoBomb, on: true)
        XCTAssertTrue(UISettings(store: PreferencesStore(folder: folder)).isOn(.photoBomb))
    }

    /// ASK-UX-f: off hides the button, menu item and status chip; the status read is kept, only not shown.
    func testWithPhotoBombOffItsButtonsAndChipsAreHidden() {
        let item = PhotoBombStatus.Item(path: "/shoot/A.jpg", state: .queued, channels: [])
        var action = PhotoBombAction(unavailable: { _ in nil }, send: { _ in })
        XCTAssertTrue(action.shown)
        XCTAssertNotNil(action.chip(item))
        action.shown = false
        XCTAssertNil(action.chip(item), "no chip while off")
        XCTAssertNil(action.chip(nil))
        action.shown = true
        XCTAssertEqual(action.chip(item), PhotoBombStatus.chip(item), "on again, the same chip")
    }

    func testWithTheWebshopHiddenTheLicensedFilterGoesAndIsNotOffered() {
        XCTAssertTrue(PhotoMarksFilter.Content.offered(finals: true, webshop: true).contains(.licensed))
        XCTAssertFalse(PhotoMarksFilter.Content.offered(finals: true, webshop: false).contains(.licensed))
        XCTAssertFalse(PhotoMarksFilter.Content.offered(finals: false, webshop: true).contains(.licensed))
        XCTAssertEqual(PhotoMarksFilter.Content.offered(finals: true, webshop: false).count, PhotoMarksFilter.Content.all.count - 1)
        var filter = PhotoMarksFilter(minRating: 2, content: .licensed)
        filter = filter.withoutWebshop()
        XCTAssertEqual(filter, PhotoMarksFilter(minRating: 2, content: .any), "only the Licensed choice is reset")
        let flagged = PhotoMarksFilter(minRating: 0, content: .flag(.nudity))
        XCTAssertEqual(flagged.withoutWebshop(), flagged)
    }
}
