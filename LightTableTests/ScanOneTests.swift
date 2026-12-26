//
//  ScanOneTests.swift
//  LightTableTests
//
//  SCAN1: the Finals analysis pass writes a photoshoot's analysis.json once per batch, not once per final; a 4 or 5 star
//  rating on an original selects it for editing, going forward only; the catch-up counts what it would change.
//  Synthetic names and temporary folders of the test's own.
//

import XCTest

final class FinalsWriteBatchTests: XCTestCase {
    private func item(_ name: String, in file: URL, note: String = "x") -> FinalsWriteBatch.Item {
        FinalsWriteBatch.Item(path: "/f/\(name)", place: AnalysisPlace(file: file, name: name, raw: nil), entry: .init(stamp: "s", caption: Caption(), model: "m"),
                              stored: Caption(), embedded: Caption(),
                              change: { var c = $0; c.description = note; c.descriptionSource = .generated; return c })
    }

    func testDueAtTheCountOrTheAgeWhicheverFirst() {
        let file = URL(fileURLWithPath: "/tmp/a.json")
        var batch = FinalsWriteBatch()
        let start = Date(timeIntervalSince1970: 1000)
        XCTAssertFalse(batch.isDue(every: 3, after: 30, now: start))
        batch.add(item("1", in: file), now: start)
        batch.add(item("2", in: file), now: start.addingTimeInterval(1))
        XCTAssertFalse(batch.isDue(every: 3, after: 30, now: start.addingTimeInterval(29.9)))
        XCTAssertTrue(batch.isDue(every: 3, after: 30, now: start.addingTimeInterval(30)), "age counts from the first one waiting")
        batch.add(item("3", in: file), now: start.addingTimeInterval(2))
        XCTAssertTrue(batch.isDue(every: 3, after: 30, now: start.addingTimeInterval(2)), "the count")
        XCTAssertEqual(batch.take().count, 3)
        XCTAssertTrue(batch.isEmpty)
        XCTAssertFalse(batch.isDue(every: 3, after: 30, now: start.addingTimeInterval(500)), "nothing waiting, nothing due")
    }

    func testOneWritePerPhotoshootAndNoResultLost() throws {
        let dir = FileManager.default.testTemporaryDirectory.appending(path: "Scan1-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let (a, b) = (dir.appending(path: "a.json"), dir.appending(path: "b.json"))
        var writes: [URL] = []
        let items = (1...5).map { item("A\($0).jpg", in: a) } + (1...2).map { item("B\($0).jpg", in: b) }
        let out = FinalsWriteBatch.write(items) { url, change in
            writes.append(url)
            return try ShootAnalysis.update(url, change: change)
        }
        XCTAssertEqual(writes.sorted { $0.path < $1.path }, [a, b], "one write per file")
        XCTAssertEqual(out.count, 7)
        XCTAssertTrue(out.allSatisfy { $0.entry.problem == nil && $0.entry.caption.description == "x" })
        let loaded = try XCTUnwrap(ShootAnalysis.load(a))
        for n in 1...5 { XCTAssertEqual(loaded.entry(final: "A\(n).jpg", raw: nil)?.description, "x") }
        XCTAssertEqual(try XCTUnwrap(ShootAnalysis.load(b)).entry(final: "B2.jpg", raw: nil)?.description, "x")
    }

    func testAnUnwritableFileKeepsTheResultsInTheCacheWithTheReason() {
        struct Refused: LocalizedError { var errorDescription: String? { "newer file" } }
        let out = FinalsWriteBatch.write([item("A.jpg", in: URL(fileURLWithPath: "/tmp/none.json"))]) { _, _ in throw Refused() }
        XCTAssertEqual(out.first?.entry.problem, "newer file")
        XCTAssertEqual(out.first?.entry.caption.description, "x")
    }

    func testUnchangedContentWritesNothingNew() throws {
        let dir = FileManager.default.testTemporaryDirectory.appending(path: "Scan1-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appending(path: "a.json")
        _ = FinalsWriteBatch.write([item("A.jpg", in: file)])
        let first = try XCTUnwrap(try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        Thread.sleep(forTimeInterval: 1.1)
        _ = FinalsWriteBatch.write([item("A.jpg", in: file)])
        let second = try XCTUnwrap(try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        XCTAssertEqual(first, second)
    }

    func testProgressStatusWords() {
        XCTAssertEqual(FinalsCaptionWords.progress(done: 3, of: 10), "Analysing photos: 3 of 10")
        XCTAssertNil(FinalsCaptionWords.progress(.finished(described: 2)))
        XCTAssertEqual(FinalsCaptionWords.progress(.working(done: 3, of: 10)), "Analysing photos: 3 of 10")
    }
}

final class RatedForEditingRuleTests: XCTestCase {
    func testThreeFourAndFiveSelectOnlyOnOriginalsOnlyWhenOnAndNotAlreadySelected() {
        let names: Set<String> = ["A", "B"]
        func pick(_ change: PhotoChange, side: PhotoshootSide = .originals, picks: Set<String> = [], on: Bool = true) -> Set<String> {
            RatedForEditing.newlySelected(names, change: change, side: side, picks: picks, on: on)
        }
        XCTAssertEqual(pick(.rating(3)), names, "208-E5: 3 stars picks, as decision mode does")
        XCTAssertEqual(pick(.rating(4)), names)
        XCTAssertEqual(pick(.rating(5)), names)
        for stars in 0...2 { XCTAssertEqual(pick(.rating(stars)), [], "\(stars) stars selects nothing") }
        XCTAssertEqual(pick(.rating(5), picks: ["A"]), ["B"], "already selected is left alone")
        XCTAssertEqual(pick(.rating(5), on: false), [], "switch off")
        XCTAssertEqual(pick(.rating(5), side: .finals), [])
        XCTAssertEqual(pick(.content(.nudity, true)), [])
    }

    func testCandidatesAreRatedFourOrFiveAndNotSelected() {
        let ratings = ["A": 5, "B": 4, "C": 3, "D": 5, "Gone": 5]
        XCTAssertEqual(RatedForEditing.candidates(keys: ["A", "B", "C", "D", "E"], ratings: ratings, picks: ["D"]), ["A", "B"])
        XCTAssertEqual(RatedForEditing.candidates(keys: ["C"], ratings: ratings, picks: []), [])
    }

    func testNoticeWords() {
        XCTAssertEqual(RatedForEditing.notice(24), "24 photos rated 4 or 5 selected for editing.")
        XCTAssertEqual(RatedForEditing.notice(1), "1 photo rated 4 or 5 selected for editing.")
    }
}

@MainActor
final class RatedForEditingLibraryTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true).appending(path: "Scan1Rated-\(UUID().uuidString)", directoryHint: .isDirectory)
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

    func testRatingFourSelectsAndLoweringKeepsTheSelectionAndOffDoesNothing() async throws {
        let library = library(), shoot = try shoot()
        try await library.mark(["A.CR3", "B.CR3"], .rating(2), side: .originals, in: shoot, selectRated: true).value
        XCTAssertEqual(library.picks(.editing, of: shoot), [], "1 and 2 select nothing; nothing swept at start")
        try await library.mark(["A.CR3"], .rating(4), side: .originals, in: shoot, selectRated: true).value
        XCTAssertEqual(library.picks(.editing, of: shoot), ["A.CR3"])
        try await library.mark(["A.CR3"], .rating(1), side: .originals, in: shoot, selectRated: true).value
        XCTAssertEqual(library.picks(.editing, of: shoot), ["A.CR3"], "lowering never deselects")
        try await library.mark(["B.CR3"], .rating(5), side: .originals, in: shoot, selectRated: false).value
        XCTAssertEqual(library.picks(.editing, of: shoot), ["A.CR3"], "switch off")
        // The file holds it too, and the rating.
        let saved = PhotoshootPicks.read(in: shoot.folder)
        XCTAssertEqual(saved.names(.editing), ["A.CR3"])
        XCTAssertEqual(saved.rating("B.CR3", side: .originals), 5)
    }

    func testAlreadySelectedKeepsItsDate() async throws {
        let library = library(), shoot = try shoot()
        let early = Date(timeIntervalSince1970: 1_000_000)
        try await library.setPicked(["A.CR3"], true, stage: .editing, in: shoot, now: early)
        try await library.mark(["A.CR3"], .rating(5), side: .originals, in: shoot, selectRated: true).value
        XCTAssertEqual(PhotoshootPicks.read(in: shoot.folder).stages[.editing]?["A.CR3"], early)
    }

    // MARK: The first-open sweep

    private func rated(_ library: Library, _ shoot: Photoshoot, selected: Set<String> = []) async throws {
        await library.reloadPicks(of: shoot)
        try await library.mark(["A.CR3", "D.CR3"], .rating(5), side: .originals, in: shoot, selectRated: false).value
        try await library.mark(["B.CR3"], .rating(4), side: .originals, in: shoot, selectRated: false).value
        try await library.mark(["C.CR3"], .rating(3), side: .originals, in: shoot, selectRated: false).value
        if !selected.isEmpty { try await library.setPicked(selected, true, stage: .editing, in: shoot) }
    }

    private let keys = ["A.CR3", "B.CR3", "C.CR3", "D.CR3", "E.CR3"]

    func testSweepSelectsFourAndFiveOnceLeavingSelectedAloneAndNeverAgain() async throws {
        let library = library(), shoot = try shoot()
        try await rated(library, shoot, selected: ["D.CR3"])
        XCTAssertEqual(library.picks(.editing, of: shoot), ["D.CR3"], "nothing swept just by rating with the rule off or by loading")
        let selected = await library.sweepRatedForEditing(keys: keys, in: shoot, enabled: true)
        XCTAssertEqual(selected, ["A.CR3", "B.CR3"], "the count is what it changed: D was already selected")
        XCTAssertEqual(library.picks(.editing, of: shoot), ["A.CR3", "B.CR3", "D.CR3"])
        XCTAssertEqual(library.sweepNotice(for: shoot), ["A.CR3", "B.CR3"])
        // Recorded in the photoshoot's own picks.json.
        XCTAssertEqual(PhotoshootPicks.read(in: shoot.folder).sweeps, [PhotoshootPicks.ratedSweep])
        XCTAssertEqual(PhotoshootPicks.read(in: shoot.folder).names(.editing), ["A.CR3", "B.CR3", "D.CR3"])
        // He unselects one; a second look (here and in a fresh Library, as after a reinstall) selects nothing.
        try await library.setPicked(["A.CR3"], false, stage: .editing, in: shoot)
        let nothing1 = await library.sweepRatedForEditing(keys: keys, in: shoot, enabled: true)
        XCTAssertNil(nothing1)
        let again = self.library()
        await again.reloadPicks(of: shoot)
        let nothing2 = await again.sweepRatedForEditing(keys: keys, in: shoot, enabled: true)
        XCTAssertNil(nothing2)
        XCTAssertEqual(again.picks(.editing, of: shoot), ["B.CR3", "D.CR3"])
    }

    func testSwitchOffSweepsNothingAndRecordsNothingSoOnSweepsOnce() async throws {
        let library = library(), shoot = try shoot()
        try await rated(library, shoot)
        let nothing3 = await library.sweepRatedForEditing(keys: keys, in: shoot, enabled: false)
        XCTAssertNil(nothing3)
        XCTAssertEqual(library.picks(.editing, of: shoot), [])
        XCTAssertEqual(PhotoshootPicks.read(in: shoot.folder).sweeps, [])
        let on = await library.sweepRatedForEditing(keys: keys, in: shoot, enabled: true)
        XCTAssertEqual(on, ["A.CR3", "B.CR3", "D.CR3"])
    }

    func testZeroToSelectGivesNoNoticeButRecordsTheSweep() async throws {
        let library = library(), shoot = try shoot()
        await library.reloadPicks(of: shoot)
        let none = await library.sweepRatedForEditing(keys: keys, in: shoot, enabled: true)
        XCTAssertEqual(none, [])
        XCTAssertNil(library.sweepNotice(for: shoot))
        XCTAssertEqual(PhotoshootPicks.read(in: shoot.folder).sweeps, [PhotoshootPicks.ratedSweep])
        // A rating made later is the going-forward rule's, not the sweep's.
        try await library.mark(["A.CR3"], .rating(5), side: .originals, in: shoot, selectRated: false).value
        let nothing4 = await library.sweepRatedForEditing(keys: keys, in: shoot, enabled: true)
        XCTAssertNil(nothing4)
        XCTAssertEqual(library.picks(.editing, of: shoot), [])
    }

    func testUndoPutsBackExactlyWhatTheSweepSelected() async throws {
        let library = library(), shoot = try shoot()
        try await rated(library, shoot, selected: ["D.CR3"])
        _ = await library.sweepRatedForEditing(keys: keys, in: shoot, enabled: true)
        library.undoSweep(in: shoot)
        XCTAssertNil(library.sweepNotice(for: shoot))
        await library.reloadPicks(of: shoot)
        XCTAssertEqual(library.picks(.editing, of: shoot), ["D.CR3"], "one step; the earlier selection is untouched")
        XCTAssertEqual(PhotoshootPicks.read(in: shoot.folder).names(.editing), ["D.CR3"])
        let nothing5 = await library.sweepRatedForEditing(keys: keys, in: shoot, enabled: true)
        XCTAssertNil(nothing5, "still swept after an undo")
    }

    func testRatingAndSelectionLandTogetherInOneWrite() async throws {
        let library = library(), shoot = try shoot()
        await library.reloadPicks(of: shoot)
        try await library.mark(["A.CR3"], .rating(5), side: .originals, in: shoot, selectRated: true).value
        let saved = PhotoshootPicks.read(in: shoot.folder)
        XCTAssertEqual(saved.rating("A.CR3", side: .originals), 5)
        XCTAssertEqual(saved.names(.editing), ["A.CR3"])
    }

    func testOneUndoStepPutsTheRatingAndTheSelectionBack() async throws {
        let library = library(), shoot = try shoot()
        await library.reloadPicks(of: shoot)
        try await library.mark(["A.CR3"], .rating(2), side: .originals, in: shoot, selectRated: false).value
        try await library.setPicked(["B.CR3"], true, stage: .editing, in: shoot)
        try await library.mark(["A.CR3", "B.CR3"], .rating(5), side: .originals, in: shoot, selectRated: true).value
        XCTAssertEqual(library.picks(.editing, of: shoot), ["A.CR3", "B.CR3"])
        for task in library.undoRating(["A.CR3", "B.CR3"], before: ["A.CR3": 2], selected: ["A.CR3"], side: .originals, in: shoot) { try await task.value }
        XCTAssertEqual(library.picks(.editing, of: shoot), ["B.CR3"], "only what the rating selected comes off")
        XCTAssertEqual(library.ratings(.originals, of: shoot), ["A.CR3": 2])
    }

    func testASweepOfManyPhotosIsOneWrite() async throws {
        let library = library(), shoot = try shoot()
        await library.reloadPicks(of: shoot)
        let many = (1...200).map { "IMG_\($0).CR3" }
        try await library.mark(Set(many), .rating(5), side: .originals, in: shoot, selectRated: false).value
        let counter = WriteCounter()
        PhotoshootPicks.gate = { phase, _ in if phase == .write { counter.add() } }
        defer { PhotoshootPicks.gate = nil }
        let selected = await library.sweepRatedForEditing(keys: many, in: shoot, enabled: true)
        XCTAssertEqual(selected?.count, 200)
        XCTAssertEqual(counter.count, 1, "the selection and the swept record are one coordinated write")
        XCTAssertEqual(PhotoshootPicks.read(in: shoot.folder).names(.editing).count, 200)
        XCTAssertEqual(PhotoshootPicks.read(in: shoot.folder).sweeps, [PhotoshootPicks.ratedSweep])
    }
}

private final class WriteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() { lock.withLock { n += 1 } }
    var count: Int { lock.withLock { n } }
}
