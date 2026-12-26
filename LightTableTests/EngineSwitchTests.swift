//
//  EngineSwitchTests.swift
//  LightTableTests
//
//  S3b-2 slice B: the visible switch for the linked-in engine, the developed-preview
//  cache told apart by engine, and what a kept edit session does when the engine changes under it. An in-memory
//  preferences store and fake files in unique temporary folders only.
//

import LightTableKit
import XCTest

@MainActor
final class EngineSwitchTests: XCTestCase {
    private var folder: URL!
    private var cache: URL!
    private var defaults: PreferencesStore!
    private let fm = FileManager.default
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
    ])

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableEngineSwitchTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        cache = folder.appending(path: "cache", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defaults = PreferencesStore(folder: nil)
    }

    // MARK: The switch

    /// S4: the linked-in engine is the default when nothing is stored; a stored choice is kept, and reading never writes.
    func testTheLinkedInEngineIsTheDefaultAndAStoredChoiceIsKept() {
        XCTAssertTrue(EngineChoice.embedded(in: defaults), "nothing stored: the linked-in engine")
        XCTAssertNil(defaults.ui(EngineChoice.key), "asking stores nothing")
        defaults.setUI(false, forKey: EngineChoice.key)
        XCTAssertFalse(EngineChoice.embedded(in: defaults), "an explicit older-engine choice is respected")
        defaults.setUI(true, forKey: EngineChoice.key)
        XCTAssertTrue(EngineChoice.embedded(in: defaults))
        XCTAssertEqual(EngineChoice.key, "LightTable.embeddedEngine", "the stored key is unchanged")
    }

    /// S4 review: chosen but unable to start means the CLI is in use, and Settings says so; otherwise nothing is shown.
    func testSettingsSaysWhenTheBuiltInEngineCouldNotStart() {
        XCTAssertEqual(EngineChoice.unavailableNotice(chosen: true, started: false), TestFeatureWords.unavailable)
        XCTAssertNil(EngineChoice.unavailableNotice(chosen: true, started: true))
        XCTAssertNil(EngineChoice.unavailableNotice(chosen: false, started: false), "the older engine was chosen: nothing to say")
        XCTAssertTrue(TestFeatureWords.unavailable.contains("older engine"))
    }

    func testTheSettingsWordsSayItIsAFallbackWhatItCostsAndWhenAChangeLands() {
        let text = TestFeatureWords.all.joined(separator: " ")
        for needle in ["older engine", "1.5 GB", "3.2 GB", "next photo you open", "Color profile"] {
            XCTAssertTrue(text.contains(needle), "the settings text names: \(needle)")
        }
        XCTAssertTrue(TestFeatureWords.switchLabel.contains("fallback"))
        for words in TestFeatureWords.all {
            let text = words.lowercased().replacingOccurrences(of: "photoshoot", with: "")
            for banned in ["project", "shoot", "session", "import", "catalog", "draft", "—"] { XCTAssertFalse(text.contains(banned), "\(words): \(banned)") }
        }
    }

    // MARK: The cache key

    private func edited(_ name: String = "IMG_0001.CR3") throws -> (raw: URL, sidecar: URL) {
        let raw = folder.appending(path: name)
        try Data("fake raw".utf8).write(to: raw)
        let side = raw.deletingPathExtension().appendingPathExtension("xmp")
        try Data(#"""
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:lc="http://ns.lightcraft.app/lc/1.0/"><lc:settings>{"version":1,"process":8,"light":{"exposure":0.7}}</lc:settings></rdf:Description></rdf:RDF></x:xmpmeta>
        """#.utf8).write(to: side)
        return (raw, side)
    }

    func testEachEngineGetsItsOwnPreviewName() throws {
        let (raw, side) = try edited()
        let cli = try XCTUnwrap(DevelopedPreviews.url(of: raw, sidecar: side, key: "IMG_0001.CR3", in: cache, engine: "cli:/fake/lightcraft-cli"))
        let embedded = try XCTUnwrap(DevelopedPreviews.url(of: raw, sidecar: side, key: "IMG_0001.CR3", in: cache, engine: "embedded"))
        XCTAssertNotEqual(cli, embedded)
        XCTAssertEqual(DevelopedPreviews.url(of: raw, sidecar: side, key: "IMG_0001.CR3", in: cache), cli, "no engine given: the CLI's")
        XCTAssertTrue(embedded.lastPathComponent.hasSuffix("-embedded-vivid.jpg"))
    }

    /// RIM1: a photo edited only in Lightroom opens on the newest process, so its preview's name carries it.
    func testAnUntouchedPreviewIsNamedWithTheProcess() throws {
        let (raw, side) = try edited()
        func name(_ engine: String, _ owner: EditApp) throws -> String {
            try XCTUnwrap(DevelopedPreviews.url(of: raw, sidecar: side, key: "IMG_0001.CR3", in: cache, engine: engine, owner: owner)).lastPathComponent
        }
        XCTAssertTrue(try name("embedded", .lightroom).hasSuffix("-embedded-vivid-untouched-p\(EmbeddedRenderEngine.currentProcess).jpg"))
        XCTAssertTrue(try name("embedded", .lightCraft).hasSuffix("-embedded-vivid.jpg"), "its own process is in the sidecar")
        XCTAssertTrue(try name("cli:/fake/lightcraft-cli", .lightroom).hasSuffix("-untouched.jpg"), "the CLI has its own process")
    }

    /// S4: previews the linked-in engine made before it started photos from Vivid are not read (they were Color).
    func testEmbeddedPreviewsFromBeforeTheVividStartAreNotRead() throws {
        let (raw, side) = try edited()
        let digest = try XCTUnwrap(PreviewKey.digest(original: raw, sidecar: side))
        let old = DevelopedPreviews.folder(in: cache).appending(path: "IMG_0001.CR3-\(digest)-embedded.jpg")
        try fm.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        FakeCLI.jpeg(width: 10, height: 10, to: old)
        guard case let .needsRender(target)? = DevelopedOriginals.entry(of: raw, key: "IMG_0001.CR3", in: cache, engine: "embedded")?.state else {
            return XCTFail("the old embedded preview is not shown")
        }
        XCTAssertNotEqual(target, old)
        XCTAssertTrue(fm.fileExists(atPath: old.path), "and it is left where it was")
    }

    /// Compat fixture: every preview cached before slice B is named `<key>-<12 hex>.jpg`, and that is still the CLI's name.
    func testPreviewsCachedBeforeTheSwitchKeepTheirNameAndStayTheCLIs() throws {
        let (raw, side) = try edited()
        let digest = try XCTUnwrap(PreviewKey.digest(original: raw, sidecar: side))
        let old = DevelopedPreviews.folder(in: cache).appending(path: "IMG_0001.CR3-\(digest).jpg")
        let cli = try XCTUnwrap(DevelopedPreviews.url(of: raw, sidecar: side, key: "IMG_0001.CR3", in: cache, engine: "cli:/any/path"))
        XCTAssertEqual(cli, old)
        try fm.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        FakeCLI.jpeg(width: 10, height: 10, to: old)
        XCTAssertEqual(DevelopedOriginals.entry(of: raw, key: "IMG_0001.CR3", in: cache, engine: "cli:/any/path")?.state, .cached(old), "the old entry is read")
        guard case let .needsRender(target)? = DevelopedOriginals.entry(of: raw, key: "IMG_0001.CR3", in: cache, engine: "embedded")?.state else {
            return XCTFail("the embedded engine does not borrow the CLI's picture")
        }
        XCTAssertNotEqual(target, old)
        FakeCLI.jpeg(width: 10, height: 10, to: target)
        XCTAssertEqual(DevelopedOriginals.entry(of: raw, key: "IMG_0001.CR3", in: cache, engine: "embedded")?.state, .cached(target))
        XCTAssertEqual(DevelopedOriginals.entry(of: raw, key: "IMG_0001.CR3", in: cache, engine: "cli:/any/path")?.state, .cached(old), "and the CLI keeps its own")
    }

    // MARK: A photo open while the engine changes

    private func session(_ sessions: EditSessions, _ raw: URL, _ bridge: FakeEditBridge, engine: String) async throws -> EditSession {
        let opened = try await sessions.open(raw, catalogue: catalogue, environment: bridge.environment, engine: engine) { true }
        return try XCTUnwrap(opened)
    }

    private func photo() throws -> URL {
        let raw = folder.appending(path: "IMG_0001.CR3")
        try Data("fake raw".utf8).write(to: raw)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: folder.appending(path: "IMG_0001.xmp"))
        return raw
    }

    func testASessionIsKeptOnItsOwnEngineWhileTheSwitchHoldsStill() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge()
        let raw = try photo()
        let first = try await session(sessions, raw, bridge, engine: "embedded")
        let again = try await session(sessions, raw, bridge, engine: "embedded")
        XCTAssertTrue(first === again)
    }

    func testASavedSessionIsLetGoAndOpenedAgainOnTheNewEngine() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge()
        let raw = try photo()
        let first = try await session(sessions, raw, bridge, engine: "cli:/fake")
        let second = try await session(sessions, raw, bridge, engine: "embedded")
        XCTAssertFalse(first === second, "a new session on the new engine")
        XCTAssertTrue(sessions.session(for: raw) === second)
    }

    func testEditsNotYetSavedAreNeverHandedToTheOtherEngine() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge()
        let raw = try photo()
        let first = try await session(sessions, raw, bridge, engine: "cli:/fake")
        bridge.failure = "boom"
        first.edit { $0.set(catalogue["light.exposure"]!, to: 1) }
        do {
            _ = try await session(sessions, raw, bridge, engine: "embedded")
            XCTFail("the other engine must not open a session that holds unsaved edits")
        } catch {
            XCTAssertEqual(error as? RenderEngineError, .other(EditWords.otherEngineHoldsEdits))
        }
        XCTAssertTrue(sessions.session(for: raw) === first, "the edits are still there")
        let back = try await session(sessions, raw, bridge, engine: "cli:/fake")
        XCTAssertTrue(back === first, "and come back on the engine that made them")
    }

    func testEditorFeaturesTabListsEverySwitch() {
        XCTAssertEqual(TestFeatureWords.tab, "Editor Features")
        XCTAssertEqual(EditorFeaturesTab.sections.map { $0.heading }, ["Engine", "Loupe", "Crop", "Neural brush"])
        XCTAssertEqual(EditorFeaturesTab.sections.map { $0.key }, [EngineChoice.key, SuperLoupePreference.key, CropSuggestion.preferencesKey, NeuralBrushSwitch.key])
    }

    func testTheNeuralBrushIsOnUnlessSwitchedOff() throws {
        let defaults = PreferencesStore(folder: nil)
        XCTAssertTrue(NeuralBrushSwitch.on(in: defaults), "an unset key means on")
        defaults.setUI(false, forKey: NeuralBrushSwitch.key)
        XCTAssertFalse(NeuralBrushSwitch.on(in: defaults))
        defaults.setUI(true, forKey: NeuralBrushSwitch.key)
        XCTAssertTrue(NeuralBrushSwitch.on(in: defaults))
    }
}
