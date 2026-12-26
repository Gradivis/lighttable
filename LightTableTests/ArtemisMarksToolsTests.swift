//
//  ArtemisMarksToolsTests.swift
//  LightTableTests
//
//  TOOLS2 group 2: set_original_marks and send_finals_to_gallery through the registry, on a fake photoshoot in this run's
//  own temporary folder: ask, Do It, then read picks.json and gallery.json back. Nothing is deleted.
//

import XCTest

@MainActor
final class ArtemisMarksToolsTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableMarksTools/\(UUID().uuidString)", directoryHint: .isDirectory)
        for folder in ["Photography/Fixture Studio", "Bench", "Clients"] {
            try fm.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        }
    }

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(root.appending(path: "Photography/Fixture Studio"))
        p.photoDumpFolder = FolderRef(root.appending(path: "Bench"))
        p.clientsFolder = FolderRef(root.appending(path: "Clients"))
        registry.update(p)
        return Library(persist: false, showDemo: false, personas: registry, places: StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)")))
    }

    private func shoot(_ library: Library, finals: [String] = ["Rooftops-A1.jpg", "Rooftops-A2.jpg"]) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let record = try library.createPhotoshoot(PhotoshootPlan.make(name: "Rooftops", kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        for (folder, names) in [(shoot.record.photoDumpPath, ["A1.CR2", "A2.CR2", "A3.CR2", "A4.CR2"]), (shoot.record.finalsPath, finals)] {
            try fm.createDirectory(at: URL(fileURLWithPath: folder), withIntermediateDirectories: true)
            for name in names { try Data([1]).write(to: URL(fileURLWithPath: folder).appending(path: name)) }
        }
        return shoot
    }

    private func registry(_ library: Library) throws -> ToolRegistry {
        try ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: ArtemisSwitches.Values())).makeRegistry()
    }

    private func run(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async throws -> ToolResult { try await XCTUnwrap(registry.tools[name]).run(a) }

    private func ok(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async throws -> JSON {
        guard case let .ok(out) = try await run(registry, name, a) else { XCTFail("\(name) asked"); return .null }
        return out
    }

    private func asks(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async throws -> PendingItem {
        guard case let .needsConfirmation(pending) = try await run(registry, name, a) else { XCTFail("\(name) ran without asking"); return PendingItem(summary: "") }
        return pending
    }

    private func refused(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async -> String? {
        do { _ = try await run(registry, name, a); return nil } catch let error as ToolError { return error.message } catch { return "\(error)" }
    }

    private func onDisk(_ shoot: Photoshoot) throws -> PhotoshootPicks { try XCTUnwrap(PhotoshootPicks.readChecked(in: shoot.folder)) }

    // MARK: set_original_marks

    func testAsksThenDoItSavesTheMarksTheGridWouldMake() async throws {
        let library = library(), shoot = try shoot(library), registry = try registry(library)
        try await library.setFlagged(["A2.CR2"], true, in: shoot)
        let pending = try await asks(registry, "set_original_marks", ["photoshoot": "Rooftops", "photos": ["A1", "A2.CR2"], "pick": true, "reject": false,
                                                                     "stars": 5, "content": ["nudity": true]])
        XCTAssertTrue(pending.summary.contains("A2.CR2: Rejected \u{2192} 5\u{2605}, picked, nudity"), pending.summary)
        XCTAssertEqual(try onDisk(shoot).ratings[.originals] ?? [:], [:], "nothing before Do It")
        XCTAssertEqual(library.artemisRequest?.safety.preTicked, false)
        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        let picks = try onDisk(shoot)
        XCTAssertEqual(picks.ratings[.originals], ["A1.CR2": 5, "A2.CR2": 5])
        XCTAssertEqual(picks.names(.editing), ["A1.CR2", "A2.CR2"])
        XCTAssertTrue(picks.flagged.isEmpty)
        XCTAssertEqual(picks.content[.originals], ["A1.CR2": ["nudity"], "A2.CR2": ["nudity"]])
    }

    func testDryRunSaysWhatDoItThenDoesAndWritesNothing() async throws {
        let library = library(), shoot = try shoot(library), registry = try registry(library)
        try await library.mark(["A1.CR2"], .rating(4), side: .originals, in: shoot, selectRated: false).value
        let before = try onDisk(shoot)
        let a: [String: JSON] = ["photoshoot": "Rooftops", "photos": ["A1", "A3"], "reject": true]
        let out = try await ok(registry, "set_original_marks", a.merging(["dry_run": true]) { $1 })
        XCTAssertEqual(out["changed"], 2)
        XCTAssertEqual(out["photos"]?.arrayValue?.first?["from"]?["stars"], 4)
        XCTAssertEqual(out["photos"]?.arrayValue?.first?["to"], ["stars": 0, "picked": false, "rejected": true, "content": []])
        XCTAssertNil(library.artemisRequest)
        XCTAssertEqual(try onDisk(shoot), before)

        _ = try await asks(registry, "set_original_marks", a)
        _ = await library.confirmArtemisRequest()
        let picks = try onDisk(shoot)
        XCTAssertEqual(Set(picks.flagged.keys), ["A1.CR2", "A3.CR2"])
        XCTAssertNil(picks.ratings[.originals]?["A1.CR2"])
        for name in ["A1.CR2", "A3.CR2"] { XCTAssertTrue(fm.fileExists(atPath: shoot.record.photoDumpPath + "/" + name), "rejected, never moved") }
        // Again: nothing to change, so nothing is asked.
        let again = try await ok(registry, "set_original_marks", a)
        XCTAssertEqual(again["changed"], 0)
    }

    func testMarksLeftOutAreNeverTouched() async throws {
        let library = library(), shoot = try shoot(library), registry = try registry(library)
        try await library.mark(["A1.CR2"], .rating(5), side: .originals, in: shoot, selectRated: true).value
        try await library.mark(["A1.CR2"], .content(.explicit, true), side: .originals, in: shoot).value
        _ = try await asks(registry, "set_original_marks", ["photoshoot": "Rooftops", "photos": ["A1"], "content": ["nudity": true]])
        _ = await library.confirmArtemisRequest()
        let picks = try onDisk(shoot)
        XCTAssertEqual(picks.ratings[.originals], ["A1.CR2": 5])
        XCTAssertEqual(picks.names(.editing), ["A1.CR2"])
        XCTAssertEqual(picks.content[.originals]?["A1.CR2"], ["explicit", "nudity"])
    }

    func testMarksChangedSinceAreNotWrittenOver() async throws {
        let library = library(), shoot = try shoot(library), registry = try registry(library)
        _ = try await asks(registry, "set_original_marks", ["photoshoot": "Rooftops", "photos": ["A1", "A2"], "stars": 1])
        try await library.mark(["A1.CR2"], .rating(5), side: .originals, in: shoot, selectRated: false).value
        let problem = await library.confirmArtemisRequest()
        XCTAssertTrue(problem?.contains("have changed") == true, problem ?? "")
        XCTAssertEqual(try onDisk(shoot).ratings[.originals], ["A1.CR2": 5], "neither photo was written")
    }

    func testMarksThatUndoEachOtherAndUnknownPhotosAreRefused() async throws {
        let library = library(), registry = try registry(library)
        _ = try shoot(library)
        let bad: [[String: JSON]] = [["pick": true, "reject": true], ["reject": true, "stars": 3], ["pick": true, "stars": 2], ["pick": false, "stars": 4], [:],
                                     ["content": ["violence": true]], ["stars": 6], ["photos": ["Z9"], "stars": 1]]
        for a in bad {
            let why = await refused(registry, "set_original_marks", ["photoshoot": "Rooftops", "photos": ["A1"]].merging(a) { $1 })
            XCTAssertNotNil(why, "\(a)")
        }
        XCTAssertNil(library.artemisRequest)
    }

    func testTheRulesAreTheGridsOwn() {
        func after(_ change: MarksChange, stars: Int = 0, flagged: Bool = false, editing: Bool = false, picked: Bool = false, rated: Bool = true) -> DecisionState {
            change.applied(to: OriginalMarks(state: DecisionState(marks: DecisionMarks(stars: stars, flagged: flagged), editing: editing, picked: picked)), selectsRated: rated).state
        }
        XCTAssertEqual(after(MarksChange(pick: true), stars: 1), DecisionState(marks: .rated(3), editing: true))
        XCTAssertEqual(after(MarksChange(pick: true), stars: 5).marks.stars, 5)
        XCTAssertEqual(after(MarksChange(pick: false), stars: 4, editing: true, picked: true), DecisionState(marks: .rated(2)))
        XCTAssertEqual(after(MarksChange(stars: 3)), DecisionState(marks: .rated(3), editing: true))
        XCTAssertEqual(after(MarksChange(stars: 3), rated: false), DecisionState(marks: .rated(3)))
        XCTAssertEqual(after(MarksChange(stars: 0), flagged: true).marks, .flaggedForDeletion, "no stars leaves Rejected on")
        XCTAssertEqual(after(MarksChange(reject: true), stars: 5, editing: true), DecisionState(marks: .flaggedForDeletion, editing: true))
    }

    // MARK: send_finals_to_gallery

    func testMakesOneLocalGalleryAfterDoItWithTheClient() async throws {
        let library = library(), shoot = try shoot(library), registry = try registry(library)
        let anna = try library.createClient(Client(id: "anna", name: "Anna"), persona: "fx-studio", in: root.appending(path: "Clients"))
        let pending = try await asks(registry, "send_finals_to_gallery", ["photoshoot": "Rooftops", "client": "ANNA"])
        XCTAssertTrue(pending.summary.contains("2 now") && pending.summary.contains("Client: Anna"), pending.summary)
        XCTAssertTrue(library.galleries.isEmpty)
        XCTAssertEqual(library.artemisRequest?.safety.preTicked, false)
        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        let gallery = try XCTUnwrap(library.galleries.first)
        XCTAssertEqual(library.galleries.count, 1)
        XCTAssertEqual(gallery.client?.id, anna.id)
        XCTAssertEqual(gallery.state, .draft, "never published")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: shoot.record.finalsPath).sorted(), ["Rooftops-A1.jpg", "Rooftops-A2.jpg", Gallery.sidecarName].sorted())
        let ended = try await ok(registry, "get_request", ["id": .string(pending.id)])
        XCTAssertTrue(ended["note"]?.stringValue?.contains(ArtemisTools.id(of: gallery)) == true, "\(ended)")

        let again = try await ok(registry, "send_finals_to_gallery", ["photoshoot": "Rooftops"])
        XCTAssertEqual(again["created"], false)
        XCTAssertEqual(again["gallery"]?["id"]?.stringValue, ArtemisTools.id(of: gallery))
    }

    func testAGalleryFileThatAppearsBeforeDoItMakesNoGallery() async throws {
        let library = library(), shoot = try shoot(library), registry = try registry(library)
        _ = try library.createClient(Client(id: "anna", name: "Anna"), persona: "fx-studio", in: root.appending(path: "Clients"))
        _ = try await asks(registry, "send_finals_to_gallery", ["photoshoot": "Rooftops", "client": "anna"])
        let sidecar = URL(fileURLWithPath: shoot.record.finalsPath).appending(path: Gallery.sidecarName)
        let other = Data(#"{"contract_version":1,"id":"old","name":"Old"}"#.utf8)
        try other.write(to: sidecar)
        let problem = await library.confirmArtemisRequest()
        XCTAssertTrue(problem?.contains("has changed") == true, problem ?? "made")
        XCTAssertTrue(library.galleries.isEmpty)
        XCTAssertEqual(try Data(contentsOf: sidecar), other)
        XCTAssertEqual(library.photoshoot(shoot.id)?.record.galleries, [])
    }

    func testRefusesWithNoFinalsAnUnknownClientOrAKeptGalleryFile() async throws {
        let library = library(), shoot = try shoot(library, finals: []), registry = try registry(library)
        let none = await refused(registry, "send_finals_to_gallery", ["photoshoot": "Rooftops"])
        XCTAssertTrue(none?.contains(FinalsGalleryPlan.noFinals) == true, none ?? "")
        try Data([1]).write(to: URL(fileURLWithPath: shoot.record.finalsPath).appending(path: "R-1.jpg"))
        let unknown = await refused(registry, "send_finals_to_gallery", ["photoshoot": "Rooftops", "client": "nobody"])
        XCTAssertTrue(unknown?.contains("No client") == true, unknown ?? "")
        _ = try library.createClient(Client(id: "anna", name: "Anna"), persona: "fx-studio", in: root.appending(path: "Clients"))
        try Data(#"{"contract_version":1,"id":"old","name":"Old"}"#.utf8).write(to: URL(fileURLWithPath: shoot.record.finalsPath).appending(path: Gallery.sidecarName))
        let kept = await refused(registry, "send_finals_to_gallery", ["photoshoot": "Rooftops", "client": "anna"])
        XCTAssertTrue(kept?.contains("kept as it is") == true, kept ?? "")
        XCTAssertNil(library.artemisRequest)
        XCTAssertTrue(library.galleries.isEmpty)
    }
}
