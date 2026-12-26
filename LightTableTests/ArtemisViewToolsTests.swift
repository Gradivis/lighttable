//
//  ArtemisViewToolsTests.swift
//  LightTableTests
//
//  TOOLS2 group 1: open_view and set_presentation through the registry. What the photoshoot's screen does with the ask is
//  in the views, which this target does not have; here is what it is asked, and that nothing is written. The window, the
//  side panels and Public Mode are stand-ins, so no window or setting of this Mac's changes.
//

import XCTest

@MainActor
final class ArtemisViewToolsTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private var navigator: Navigator!
    private var window: Window!
    private var sheet = false

    private final class Window: PresentationHost {
        var frame: CGRect? = CGRect(x: 100, y: 100, width: 1280, height: 820)
        var room: CGRect? = CGRect(x: 0, y: 0, width: 1800, height: 1100)
        var sizeRefusal: String?
        var panelsHidden = false
        var publicMode = false
        func setFrame(_ frame: CGRect) { self.frame = frame }
    }

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableViewTools/\(UUID().uuidString)", directoryHint: .isDirectory)
        for folder in ["Photography/Fixture Studio", "Bench"] {
            try fm.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        }
        navigator = Navigator(start: .personas)
        window = Window()
        sheet = false
    }

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(root.appending(path: "Photography/Fixture Studio"))
        p.photoDumpFolder = FolderRef(root.appending(path: "Bench"))
        registry.update(p)
        let library = Library(persist: false, showDemo: false, personas: registry, places: StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)")))
        let window = window!
        library.artemisPublicModeOff = { window.publicMode = false }
        return library
    }

    private func shoot(_ library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let record = try library.createPhotoshoot(PhotoshootPlan.make(name: "Rooftops", kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        for (folder, names) in [(shoot.record.photoDumpPath, ["A1.CR2", "A2.CR2", "2026-12-01/B1.CR2", "2026-12-02/B1.CR2", "P.CR2", "P.JPG"]), (shoot.record.finalsPath, ["Rooftops-A1.jpg"])] {
            for name in names {
                let url = URL(fileURLWithPath: folder, isDirectory: true).appending(path: name)
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([1]).write(to: url)
            }
        }
        return shoot
    }

    private func tools(_ library: Library) -> ArtemisTools {
        let tools = ArtemisTools(library: library, navigator: navigator, switches: ArtemisSwitches(values: ArtemisSwitches.Values()), underSheet: { self.sheet })
        tools.presentation = window
        return tools
    }

    private func run(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async throws -> ToolResult { try await XCTUnwrap(registry.tools[name]).run(a) }

    private func ok(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async throws -> JSON {
        guard case let .ok(out) = try await run(registry, name, a) else { XCTFail("\(name) asked"); return .null }
        return out
    }

    private func refused(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async -> String? {
        do { _ = try await run(registry, name, a); return nil } catch let error as ToolError { return error.message } catch { return "\(error)" }
    }

    /// Every file under the photoshoot's folders, with its bytes.
    private func contents(_ shoot: Photoshoot) throws -> [String: Data] {
        var out: [String: Data] = [:]
        for folder in [shoot.folder.path, shoot.record.photoDumpPath] {
            for name in try fm.subpathsOfDirectory(atPath: folder) { out[folder + "/" + name] = fm.contents(atPath: folder + "/" + name) }
        }
        return out
    }

    // MARK: open_view

    func testOpensAPhotoshootAtEachStageAndWritesNothing() async throws {
        let library = library(), shoot = try shoot(library)
        let registry = try tools(library).makeRegistry(), before = try contents(shoot)
        for (view, stage, mode) in [("import", "ingest", ShootViewAsk.Mode.grid), ("cull", "cull", .grid), ("edit", "edit", .editor), ("finals", "finals", .grid)] {
            let out = try await ok(registry, "open_view", ["view": .string(view), "photoshoot": "Rooftops"])
            let ask = try XCTUnwrap(library.viewAsk, view)
            XCTAssertEqual([ask.stage, ask.mode.rawValue], [stage, mode.rawValue], view)
            XCTAssertEqual(ask.shoot, shoot.id)
            XCTAssertNil(ask.key)
            XCTAssertEqual(out["screen"], "photoshoot")
            XCTAssertEqual(navigator.current, .photoshoot(shoot.id))
            XCTAssertEqual(navigator.scope, .persona("fx-studio"))
        }
        XCTAssertEqual(try contents(shoot), before)
    }

    func testAPhotoIsFoundByPathNameOrStemAndOpensInEachMode() async throws {
        let library = library(), shoot = try shoot(library)
        let registry = try tools(library).makeRegistry()
        for (photo, mode, key) in [("A1", "grid", "A1.CR2"), ("a2.cr2", "editor", "A2.CR2"), ("2026-12-02/B1.CR2", "decision", "2026-12-02/B1.CR2")] {
            let out = try await ok(registry, "open_view", ["view": "cull", "photoshoot": .string(ArtemisTools.id(of: shoot)), "photo": .string(photo), "mode": .string(mode)])
            XCTAssertEqual(library.viewAsk?.key, key)
            XCTAssertEqual(library.viewAsk?.mode.rawValue, mode)
            XCTAssertEqual(out["photo"]?.stringValue, key)
        }
        _ = try await ok(registry, "open_view", ["view": "finals", "photoshoot": "Rooftops", "photo": "Rooftops-A1", "mode": "editor"])
        XCTAssertEqual(library.viewAsk?.key, "Rooftops-A1.jpg")
        _ = try await ok(registry, "open_view", ["view": "edit", "photoshoot": "Rooftops", "photo": "A1"])
        XCTAssertEqual(library.viewAsk?.mode, .grid, "a photo with no mode is highlighted")
        let ambiguous = await refused(registry, "open_view", ["view": "cull", "photoshoot": "Rooftops", "photo": "B1"])
        XCTAssertTrue(ambiguous?.contains("more than one") == true, ambiguous ?? "")
        let pair = await refused(registry, "open_view", ["view": "cull", "photoshoot": "Rooftops", "photo": "P"])
        XCTAssertTrue(pair?.contains("P.JPG") == true, pair ?? "")
        let missing = await refused(registry, "open_view", ["view": "finals", "photoshoot": "Rooftops", "photo": "A1.CR2"])
        XCTAssertTrue(missing?.contains("No final") == true, missing ?? "")
    }

    func testRefusalsMoveNothing() async throws {
        let library = library(), shoot = try shoot(library)
        try await library.setFlagged(["A2.CR2"], true, in: shoot)
        let registry = try tools(library).makeRegistry()
        let bad: [[String: JSON]] = [
            ["view": "vault", "photoshoot": "Rooftops"], ["view": "cull"], ["view": "cull", "photoshoot": "Nope"],
            ["view": "import", "photoshoot": "Rooftops", "mode": "decision"], ["view": "cull", "photoshoot": "Rooftops", "mode": "editor"],
            ["view": "cull", "photoshoot": "Rooftops", "photo": "A2", "mode": "decision"], ["view": "cull", "photoshoot": "Rooftops", "persona": "fx-studio"],
            ["view": "collages"], ["view": "collages", "persona": "nobody"], ["view": "galleries", "persona": "fx-studio", "photo": "A1"],
        ]
        for a in bad {
            let why = await refused(registry, "open_view", a)
            XCTAssertNotNil(why, "\(a)")
        }
        sheet = true
        let under = await refused(registry, "open_view", ["view": "cull", "photoshoot": "Rooftops"])
        XCTAssertNotNil(under)
        XCTAssertNil(library.viewAsk)
        XCTAssertEqual(navigator.current, .personas)
    }

    func testCollagesAndGalleriesOpenForAPersona() async throws {
        let registry = try tools(library()).makeRegistry()
        _ = try await ok(registry, "open_view", ["view": "collages", "persona": "fx-studio"])
        XCTAssertEqual(navigator.current, .collages)
        XCTAssertEqual(navigator.scope, .persona("fx-studio"))
        _ = try await ok(registry, "open_view", ["view": "galleries"])
        XCTAssertEqual(navigator.current, .galleries, "the persona on screen")
    }

    func testTheFilterAlwaysShowsThePhotoAskedFor() {
        let shoot = URL(fileURLWithPath: "/x")
        func ask(_ stage: String, _ key: String?, _ mode: ShootViewAsk.Mode) -> ShootViewAsk { ShootViewAsk(shoot: shoot, stage: stage, key: key, mode: mode) }
        XCTAssertEqual(ask("edit", nil, .grid).filter(rejected: []), .keepers, "the stage's own")
        XCTAssertEqual(ask("edit", "A", .editor).filter(rejected: ["B"]), .all, "a photo not culled still shows")
        XCTAssertEqual(ask("cull", "A", .grid).filter(rejected: ["A"]), .flagged)
        XCTAssertTrue(ask("edit", nil, .editor).landsOnEdit)
        XCTAssertFalse(ask("edit", nil, .grid).landsOnEdit)
        XCTAssertFalse(ask("edit", "A", .editor).landsOnEdit)
    }

    // MARK: set_presentation

    func testSizesHidesAndBlursThenRestoresAskingOnlyToUncover() async throws {
        let library = library(), registry = try tools(library).makeRegistry(), start = window.frame
        let out = try await ok(registry, "set_presentation", ["width": 1440, "height": 900, "side_panels": false, "public_mode": true])
        XCTAssertEqual(window.frame, CGRect(x: 100, y: 20, width: 1440, height: 900), "the top left corner stays")
        XCTAssertTrue(window.panelsHidden && window.publicMode)
        XCTAssertEqual([out["width"], out["side_panels"], out["public_mode"], out["can_restore"]], [1440, false, true, true])
        _ = try await ok(registry, "set_presentation", ["width": 1000])

        guard case let .needsConfirmation(pending) = try await run(registry, "set_presentation", ["restore": true]) else { return XCTFail("uncovered without asking") }
        XCTAssertTrue(pending.summary.contains("Turn Public Mode off?"), pending.summary)
        XCTAssertEqual(window.frame, start, "back to before the first change, not the last")
        XCTAssertFalse(window.panelsHidden)
        XCTAssertTrue(window.publicMode, "still blurred until Do It")
        let request = try XCTUnwrap(library.artemisRequest)
        XCTAssertFalse(request.safety.preTicked)
        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        XCTAssertFalse(window.publicMode)
        let again = await refused(registry, "set_presentation", ["restore": true])
        XCTAssertNotNil(again)
    }

    func testPublicModeOffAlwaysAsksAndARefusedAskChangesNothing() async throws {
        let library = library(), registry = try tools(library).makeRegistry()
        window.publicMode = true
        guard case .needsConfirmation = try await run(registry, "set_presentation", ["public_mode": false, "side_panels": false]) else { return XCTFail("uncovered without asking") }
        XCTAssertTrue(window.publicMode && window.panelsHidden)
        library.declineArtemisRequest()
        window.panelsHidden = false
        let cooling = await refused(registry, "set_presentation", ["public_mode": false, "side_panels": false])
        XCTAssertNotNil(cooling)
        XCTAssertFalse(window.panelsHidden)
        XCTAssertTrue(window.publicMode)
    }

    func testDontOnARestoreKeepsWhatToRestore() async throws {
        let library = library(), registry = try tools(library).makeRegistry(), start = window.frame
        _ = try await ok(registry, "set_presentation", ["width": 1440, "public_mode": true])
        guard case .needsConfirmation = try await run(registry, "set_presentation", ["restore": true]) else { return XCTFail("uncovered without asking") }
        library.declineArtemisRequest()
        library.artemisDeclinedAt = nil
        XCTAssertTrue(window.publicMode)
        _ = try await ok(registry, "set_presentation", ["width": 1000])
        guard case .needsConfirmation = try await run(registry, "set_presentation", ["restore": true]) else { return XCTFail("the snapshot was lost") }
        XCTAssertEqual(window.frame, start)
        _ = await library.confirmArtemisRequest()
        XCTAssertFalse(window.publicMode)
        let out = await refused(registry, "set_presentation", ["restore": true])
        XCTAssertNotNil(out, "all restored, so nothing is left to restore")
    }

    func testRestoreWithNothingToUncoverRunsAtOnce() async throws {
        let registry = try tools(library()).makeRegistry()
        _ = try await ok(registry, "set_presentation", ["side_panels": false])
        let out = try await ok(registry, "set_presentation", ["restore": true])
        XCTAssertFalse(window.panelsHidden)
        XCTAssertEqual(out["can_restore"], false)
    }

    func testSizesThatCannotBeAreRefusedAndTheWindowStaysOnScreen() async throws {
        let registry = try tools(library()).makeRegistry(), start = window.frame
        for a: [String: JSON] in [[:], ["width": 500], ["width": 2000], ["restore": true], ["restore": true, "width": 1000]] {
            let why = await refused(registry, "set_presentation", a)
            XCTAssertNotNil(why, "\(a)")
        }
        window.sizeRefusal = "The window fills the screen."
        let full = await refused(registry, "set_presentation", ["width": 1000, "side_panels": false])
        XCTAssertNotNil(full)
        XCTAssertEqual(window.frame, start)
        XCTAssertFalse(window.panelsHidden)
        XCTAssertEqual(PresentationSnapshot.resized(CGRect(x: 1000, y: 50, width: 700, height: 600), to: CGSize(width: 1200, height: 900), in: CGRect(x: 0, y: 0, width: 1800, height: 1100)),
                       CGRect(x: 600, y: 0, width: 1200, height: 900))
    }
}
