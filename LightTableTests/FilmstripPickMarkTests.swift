//
//  FilmstripPickMarkTests.swift
//  LightTableTests
//
//  FILTER1: the filmstrip's pick mark reads `Library.picks(stage, of:)`, the observable state P/U, the grid, the 4/5-star
//  auto-select and the first-open sweep all write; each of them changes it at once (in memory, before the file is written).
//

import Observation
import XCTest

@MainActor
final class FilmstripPickMarkTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true).appending(path: "FilmPick-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func library() -> Library {
        let settings = root.appending(path: "Settings")
        return Library(persist: false, showDemo: false, personas: PersonaRegistry(folder: settings, keys: KeyStore.memory().store),
                       places: StoragePlaces(folder: settings))
    }

    private func shoot() throws -> Photoshoot {
        let folder = root.appending(path: "Harbour", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return Photoshoot(folder: folder, record: PhotoshootRecord(json: ["id": "shoot-harbour", "name": "Harbour"]))
    }

    /// What the strip's tile asks: is this key in the side's picks.
    private func marked(_ library: Library, _ shoot: Photoshoot, _ key: String, _ stage: PickStage = .editing) -> Bool {
        library.picks(stage, of: shoot).contains(key)
    }

    func testPAndUChangeTheMarkAndTheViewIsToldOfIt() async throws {
        let library = library(), shoot = try shoot()
        await library.reloadPicks(of: shoot)
        XCTAssertFalse(marked(library, shoot, "A.CR3"))
        var told = false
        withObservationTracking({ _ = marked(library, shoot, "A.CR3") }, onChange: { told = true })
        let write = library.queuePicked(["A.CR3"], true, stage: .editing, in: shoot)
        XCTAssertTrue(marked(library, shoot, "A.CR3"), "at once, before the file is written")
        XCTAssertTrue(told, "what a view reading it would re-draw on")
        try await write.value
        try await library.setPicked(["A.CR3"], false, stage: .editing, in: shoot)
        XCTAssertFalse(marked(library, shoot, "A.CR3"))
    }

    func testFinalsPickIsItsOwnStage() async throws {
        let library = library(), shoot = try shoot()
        await library.reloadPicks(of: shoot)
        try await library.setPicked(["F.jpg"], true, stage: .finals, in: shoot)
        XCTAssertTrue(marked(library, shoot, "F.jpg", .finals))
        XCTAssertFalse(marked(library, shoot, "F.jpg", .editing))
    }

    func testRatingFourSelectsAtOnce() async throws {
        let library = library(), shoot = try shoot()
        await library.reloadPicks(of: shoot)
        let write = library.mark(["A.CR3"], .rating(4), side: .originals, in: shoot, selectRated: true)
        try await write.value
        XCTAssertTrue(marked(library, shoot, "A.CR3"))
        try await library.mark(["B.CR3"], .rating(2), side: .originals, in: shoot, selectRated: true).value
        XCTAssertFalse(marked(library, shoot, "B.CR3"))
    }

    func testTheSweepSelectsAtOnce() async throws {
        let library = library(), shoot = try shoot()
        await library.reloadPicks(of: shoot)
        try await library.mark(["A.CR3"], .rating(5), side: .originals, in: shoot, selectRated: false).value
        XCTAssertFalse(marked(library, shoot, "A.CR3"))
        _ = await library.sweepRatedForEditing(keys: ["A.CR3", "B.CR3"], in: shoot, enabled: true)
        XCTAssertTrue(marked(library, shoot, "A.CR3"))
        XCTAssertFalse(marked(library, shoot, "B.CR3"))
    }
}
