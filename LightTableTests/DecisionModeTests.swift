//
//  DecisionModeTests.swift
//  LightTableTests
//
//  Decision mode and the one rating rule: the mapping onto the existing stars and flag for
//  deletion, never lowering a 4 or 5, one undo step per decision, the resume point in picks.json, progress counts, a photo
//  removed while deciding, the Keepers filter and X's toggle. Synthetic names and temporary folders of the test's own.
//

import LightTableKit
import XCTest

final class DecisionModeModelTests: XCTestCase {
    private func marks(_ table: [String: DecisionMarks]) -> (String) -> DecisionMarks { { table[$0] ?? DecisionMarks() } }

    /// DK1/DK2: the keys are X, 0 to 5 and P; K and E are no longer decision keys.
    @MainActor
    func testTheKeysAreXZeroToFiveAndP() {
        XCTAssertEqual(DecisionAction.forKey("X"), .reject)
        XCTAssertEqual(DecisionAction.forKey(LoupeShortcut.flag.key), .reject, "X is the existing flag for deletion's key")
        XCTAssertEqual(DecisionAction.forKey("P"), .pick)
        XCTAssertEqual((0...5).compactMap { DecisionAction.forKey(String($0)) }, (0...5).map { .stars($0) })
        for key in ["k", "e", "6", "12"] { XCTAssertNil(DecisionAction.forKey(key), key) }
        // BATCH3A: U is the select-for-editing box's untick, undoable in decision mode.
        XCTAssertEqual(DecisionAction.forKey("u"), .selectForEditing(false))
        // REJ-1: the flag for deletion is called Rejected; X's label says so.
        XCTAssertEqual(DecisionAction.reject.label, "Reject")
        XCTAssertEqual([0, 1, 2, 3].map { DecisionAction.stars($0).label }, ["No Stars", "Decide Later", "Decide Later", "3 Stars"])
        // Outside decision mode the loupe's 0 still clears the stars.
        XCTAssertEqual(OriginalLoupeModel.command("0"), .rate(0))
        // The rating control's clicks are decisions too; every other mark is not.
        XCTAssertEqual(DecisionAction(.rate(5)), DecisionAction.stars(5))
        XCTAssertEqual(DecisionAction(.apply(.flag)), DecisionAction.reject)
        XCTAssertEqual(DecisionAction(.apply(.unflag)), DecisionAction.reject, "never un-rejects in decision mode")
        XCTAssertEqual(DecisionAction(.apply(.pick)), .selectForEditing(true), "the box, undoable (BATCH3A)")
        XCTAssertEqual(DecisionAction(.apply(.unpick)), .selectForEditing(false))
        XCTAssertNil(DecisionAction(.content(ContentFlag.allCases[0], true)))
        let hints = DecisionMode.hints.map(\.key)
        XCTAssertEqual(Array(hints.prefix(5)), ["X", "0", "1 2", "3-5", "P"])
        XCTAssertFalse(DecisionMode.hints.contains { ["park", "keep"].contains(where: $0.words.lowercased().contains) })
    }

    func testEachActionsOutcome() {
        let selected = DecisionState(marks: .rated(4), editing: true)
        XCTAssertEqual(DecisionAction.stars(0).outcome(from: selected), DecisionState(), "0 sets no stars, never rejects")
        XCTAssertEqual(DecisionAction.stars(0).outcome(from: DecisionState(marks: .flaggedForDeletion)), DecisionState(), "0 reverts a photo")
        XCTAssertEqual(DecisionAction.reject.outcome(from: DecisionState(marks: .rated(2))).marks, .flaggedForDeletion)
        XCTAssertEqual(DecisionAction.reject.outcome(from: DecisionState(marks: .flaggedForDeletion)), DecisionState(marks: .flaggedForDeletion),
                       "X on a Rejected photo: no change")
        XCTAssertEqual(DecisionAction.stars(3).outcome(from: DecisionState()), DecisionState(marks: .rated(3), editing: true), "3 selects for editing")
        XCTAssertEqual(DecisionAction.stars(5).outcome(from: DecisionState(marks: .flaggedForDeletion)), DecisionState(marks: .rated(5), editing: true))
        XCTAssertEqual(DecisionAction.stars(2).outcome(from: selected), DecisionState(marks: .rated(2)), "2 takes the selection off")
        XCTAssertEqual(DecisionAction.stars(1).outcome(from: selected), DecisionState(marks: .rated(1)))
        XCTAssertEqual(DecisionAction.pick.outcome(from: DecisionState(marks: .rated(1)), finals: ["A.jpg"]),
                       DecisionState(marks: .rated(3), editing: true, picked: true, finals: ["A.jpg"]), "P raises to 3 and selects")
        XCTAssertEqual(DecisionAction.pick.outcome(from: DecisionState(marks: .rated(5))).marks, .rated(5), "P never lowers")
        XCTAssertEqual(DecisionAction.pick.outcome(from: DecisionState(marks: .flaggedForDeletion)).marks, .rated(3))
    }

    /// BATCH3A: the box and U select or unpick as outside decision mode (PICK3's stars), and stay on the photo.
    func testSelectForEditingFollowsPickThreeAndDoesNotMoveOn() {
        XCTAssertEqual(DecisionAction.selectForEditing(false).outcome(from: DecisionState(marks: .rated(4), editing: true)),
                       DecisionState(marks: .rated(2)), "unpick lowers 3 to 5 to 2, Decide Later")
        XCTAssertEqual(DecisionAction.selectForEditing(true).outcome(from: DecisionState(marks: .rated(1))),
                       DecisionState(marks: .rated(3), editing: true))
        XCTAssertEqual(DecisionAction.selectForEditing(false).outcome(from: DecisionState(marks: .flaggedForDeletion, editing: true)),
                       DecisionState(marks: .flaggedForDeletion), "a Rejected photo keeps its marks")
        XCTAssertEqual(DecisionAction.selectForEditing(false).outcome(from: DecisionState(marks: .rated(4), editing: true, picked: true, finals: ["A.jpg"])),
                       DecisionState(marks: .rated(2), finals: ["A.jpg"]), "212-P1: U takes the P mark off too; the finals stay")
        XCTAssertFalse(DecisionAction.selectForEditing(false).movesOn)
        XCTAssertTrue([DecisionAction.reject, .pick, .stars(0), .stars(4)].allSatisfy(\.movesOn))
        XCTAssertEqual(DecisionAction.selectForEditing(false).label, "Unpick")
    }

    /// BATCH3A: two or more checked with the one on screen among them: all of them; else the one on screen.
    func testTheCheckedPhotosAreTheTargetsOnlyWithTheOneOnScreenAmongThem() {
        XCTAssertEqual(DecisionMode.targets(current: "B", checked: ["A", "B", "C"]), ["A", "B", "C"])
        XCTAssertEqual(DecisionMode.targets(current: "D", checked: ["A", "B", "C"]), ["D"])
        XCTAssertEqual(DecisionMode.targets(current: "B", checked: ["B"]), ["B"])
        XCTAssertEqual(DecisionMode.targets(current: "B", checked: []), ["B"])
    }

    /// 212-P1: a decision is taken on any photo still in the photoshoot. Before, only the grid's filtered list counted, so
    /// a photo rated out of a filter (Decide Later rated 3, say) could not be decided again until the loupe was reopened.
    func testADecisionIsTakenOnAPhotoTheGridFilterNoLongerShows() {
        let photoshoot: Set<String> = ["A", "B", "C"]
        XCTAssertEqual(DecisionMode.taken(["B"], photoshoot: photoshoot), ["B"], "B left the grid's filter but is still in the photoshoot")
        XCTAssertEqual(DecisionMode.taken(["A", "Z"], photoshoot: photoshoot), ["A"], "a photo that left the photoshoot takes none")
    }

    /// BATCH3A: the filmstrip's Undecided only.
    func testTheUndecidedFilterKeepsOnlyUndecidedPhotos() {
        let filter = FilmstripFilter(undecidedOnly: true)
        XCTAssertTrue(filter.isActive)
        let facts: [String: FilmstripFilter.Facts] = ["A": .init(undecided: true), "B": .init(quality: 2), "C": .init(undecided: true)]
        XCTAssertEqual(filter.matching(keys: ["A", "B", "C"]) { facts[$0] ?? .init() }, ["A", "C"])
        XCTAssertNil(FilmstripFilter().matching(keys: ["A", "B"]) { facts[$0] ?? .init() }, "off: every photo")
    }

    func testUnratedIsUndecidedAndTheBarWords() {
        XCTAssertFalse(DecisionMarks().isDecided, "a fresh ingest is undecided, never flagged")
        XCTAssertTrue(DecisionMarks(stars: 1).isDecided)
        XCTAssertTrue(DecisionMarks.flaggedForDeletion.isDecided)
        XCTAssertEqual(DecisionWords.state(DecisionMarks()), "Undecided")
        XCTAssertEqual(DecisionWords.state(DecisionMarks(stars: 1)), "Decide Later (1★)")
        XCTAssertEqual(DecisionWords.state(DecisionMarks(stars: 2)), "Decide Later (2★)")
        XCTAssertEqual(DecisionWords.state(DecisionMarks(stars: 4)), "4★")
        XCTAssertEqual(DecisionWords.state(DecisionMarks(stars: 3), picked: true), "Picked (3★)")
        XCTAssertEqual(DecisionWords.state(.flaggedForDeletion), "Rejected")
    }

    func testProgressCountsDecidedPhotosOfTheList() {
        let table = ["A": DecisionMarks(stars: 3), "B": .flaggedForDeletion, "C": DecisionMarks(), "D": DecisionMarks(stars: 5)]
        let progress = DecisionMode.progress(["A", "B", "C", "D"], marks: marks(table))
        XCTAssertEqual(progress, DecisionMode.Progress(decided: 3, total: 4))
        XCTAssertEqual(progress.text, "3 of 4 decided")
        XCTAssertEqual(progress.fraction, 0.75)
        XCTAssertEqual(DecisionMode.progress([], marks: marks(table)).fraction, 0)
    }

    func testItStartsWhereItWasLeftElseAtTheFirstUndecided() {
        let table = ["A": DecisionMarks(stars: 3), "B": DecisionMarks(), "C": DecisionMarks()]
        XCTAssertEqual(DecisionMode.start(["A", "B", "C"], last: nil, marks: marks(table)), "B")
        XCTAssertEqual(DecisionMode.start(["A", "B", "C"], last: "C", marks: marks(table)), "C")
        XCTAssertEqual(DecisionMode.start(["A", "B", "C"], last: "A", marks: marks(table)), "A", "even on a decided photo")
        XCTAssertEqual(DecisionMode.start(["A"], last: nil, marks: marks(table)), "A", "all decided: the first")
        XCTAssertNil(DecisionMode.start([], last: "A", marks: marks(table)))
    }

    func testAPhotoRemovedWhileDecidingIsSkipped() {
        let table = ["A": DecisionMarks(stars: 3), "C": DecisionMarks(), "D": DecisionMarks()]
        // B was decided on, then left the list (a reload, a batch delete): the resume point falls back, the next is looked for from the start.
        XCTAssertEqual(DecisionMode.start(["A", "C", "D"], last: "B", marks: marks(table)), "C")
        XCTAssertEqual(DecisionMode.next(after: "B", in: ["A", "C", "D"], marks: marks(table)), "C")
        XCTAssertEqual(DecisionMode.next(after: "C", in: ["A", "C", "D"], marks: marks(table)), "D")
        XCTAssertNil(DecisionMode.next(after: "D", in: ["A", "C", "D"], marks: marks(table)), "end of the list: stay")
        XCTAssertEqual(DecisionMode.next(after: "A", in: ["A", "B2", "C"], marks: marks(["B2": DecisionMarks(stars: 1)])), "C", "decided photos are passed")
    }

    /// DK1: with no undecided photo left after this one, on to the next photo the strip shows; never stuck, the last stays.
    func testWithNothingUndecidedAfterItMovesToTheNextShownPhoto() {
        let table = ["A": DecisionMarks(), "B": DecisionMarks(stars: 3), "C": .flaggedForDeletion, "D": DecisionMarks(stars: 1)]
        let keys = ["A", "B", "C", "D"]
        XCTAssertEqual(DecisionMode.next(after: "B", in: keys, marks: marks(table)), "C", "nothing undecided after B: the next photo")
        XCTAssertEqual(DecisionMode.next(after: "B", in: keys, marks: marks(table), shown: { $0 != "C" }), "D", "a hidden (Rejected) photo is passed")
        XCTAssertNil(DecisionMode.next(after: "D", in: keys, marks: marks(table)), "the last photo stays")
        XCTAssertNil(DecisionMode.next(after: "B", in: keys, marks: marks(table), shown: { _ in false }), "nothing shown after it: stay")
        XCTAssertEqual(DecisionMode.next(after: "D", in: ["D", "A"], marks: marks(table), shown: { _ in false }), "A", "an undecided photo still comes first")
    }

    func testXTogglesAndKeepersFilterShowsThreeStarsAndAbove() {
        XCTAssertEqual(CheckedAction.flagToggle(["A"], flags: []), .flag)
        XCTAssertEqual(CheckedAction.flagToggle(["A"], flags: ["A"]), .unflag)
        XCTAssertEqual(CheckedAction.flagToggle(["A", "B"], flags: ["A"]), .flag, "some flagged: X flags them all")
        let folder = URL(fileURLWithPath: "/tmp/RAW", isDirectory: true)
        let files = ["A.CR3", "B.CR3", "C.CR3", "D.CR3"].map { folder.appending(path: $0) }
        let shown = OriginalsFilter.keepers.apply(files, in: folder, picks: [], ratings: ["A.CR3": 3, "B.CR3": 2, "D.CR3": 5])
        XCTAssertEqual(shown.map(\.lastPathComponent), ["A.CR3", "D.CR3"])
        XCTAssertEqual(OriginalsFilter.keepers.label, Keepers.filterLabel)
        XCTAssertEqual(OriginalsFilter.missingShown(.keepers, files, in: folder, picks: ["Z.CR3"], flags: []), [])
    }

    /// CULL1: "Culled means picks or 3+ stars"; a Rejected photo never is.
    func testCulledMeansPicksOrThreeStarsAndAbove() {
        XCTAssertTrue(Keepers.isCulled(stars: 0, picked: true), "picked only")
        XCTAssertTrue(Keepers.isCulled(stars: 3, picked: false), "3 stars only")
        XCTAssertTrue(Keepers.isCulled(stars: 5, picked: true), "both")
        XCTAssertFalse(Keepers.isCulled(stars: 2, picked: false), "2 stars, not picked")
        XCTAssertFalse(Keepers.isCulled(stars: 4, picked: true, rejected: true), "rejected, even picked")
    }

    func testTheCulledTabShowsPicksAndDecideLaterLeavesThemOut() {
        let folder = URL(fileURLWithPath: "/tmp/RAW", isDirectory: true)
        let files = ["A.CR3", "B.CR3", "C.CR3", "D.CR3", "E.CR3"].map { folder.appending(path: $0) }
        let ratings = ["A.CR3": 3, "B.CR3": 2, "C.CR3": 1, "E.CR3": 4]
        let picked: Set<String> = ["B.CR3", "D.CR3", "E.CR3"]
        let culled = OriginalsFilter.keepers.apply(files, in: folder, picks: [], flags: ["E.CR3"], ratings: ratings, picked: picked)
        XCTAssertEqual(culled.map(\.lastPathComponent), ["A.CR3", "B.CR3", "D.CR3"], "a Rejected pick is not culled")
        let later = OriginalsFilter.decideLater.apply(files, in: folder, picks: [], ratings: ratings, picked: picked)
        XCTAssertEqual(later.map(\.lastPathComponent), ["C.CR3"], "a 2-star pick is culled, not Decide Later")
    }

    func testAPickWithNoStarsCountsAsDecided() {
        let marks = { (_: String) in DecisionMarks() }
        let picked = { (key: String) in key == "A" }
        XCTAssertEqual(DecisionMode.progress(["A", "B"], marks: marks, picked: picked).decided, 1)
        XCTAssertEqual(DecisionMode.start(["A", "B"], last: nil, marks: marks, picked: picked), "B")
        XCTAssertEqual(DecisionMode.next(after: "B", in: ["B", "A", "C"], marks: marks, picked: picked), "C")
    }

    func testTheDecisionFixtureReadsAndAnOlderFileHasNoPosition() throws {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/compat", directoryHint: .isDirectory)
        let read = PhotoshootPicks.read(in: fixtures.appending(path: "alpha-decision", directoryHint: .isDirectory))
        XCTAssertEqual(read.decisionLast, "IMG_0003.CR3")
        XCTAssertEqual(read.rating("IMG_0001.CR3", side: .originals), 3)
        XCTAssertEqual(Set(read.flagged.keys), ["IMG_0003.CR3"])
        XCTAssertNil(PhotoshootPicks.read(in: fixtures.appending(path: "alpha-sp2", directoryHint: .isDirectory)).decisionLast)
    }

    func testPickRaisesBelowThreeToThreeAndUnpickLowersThreeToFiveToTwo() {
        XCTAssertEqual((0...5).map(PickRating.afterPick), [3, 3, 3, 3, 4, 5])
        XCTAssertEqual((0...5).map(PickRating.afterUnpick), [0, 1, 2, 2, 2, 2])
    }

    func testPickRatingChangesOnlyWhatMovesAndLeavesRejectedAlone() {
        let ratings = ["B": 2, "C": 3, "D": 4, "E": 5, "R": 1]
        XCTAssertEqual(PickRating.changes(["A", "B", "C", "D", "R"], picked: true, ratings: ratings, rejected: ["R"]), ["A": 3, "B": 3])
        XCTAssertEqual(PickRating.changes(["A", "B", "C", "D", "E", "R"], picked: false, ratings: ratings.merging(["R": 5]) { $1 }, rejected: ["R"]),
                       ["C": 2, "D": 2, "E": 2])
    }

    func testPOnARejectedPhotoKeepsTodaysOutcome() {
        let after = DecisionAction.pick.outcome(from: DecisionState(marks: .flaggedForDeletion))
        XCTAssertEqual(after.marks, .rated(3))
        XCTAssertTrue(after.picked)
    }
}

@MainActor
final class DecisionModeLibraryTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true).appending(path: "DecisionModeTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func library() -> Library {
        let settings = root.appending(path: "Settings")
        return Library(persist: false, showDemo: false, personas: PersonaRegistry(folder: settings, keys: KeyStore.memory().store),
                       places: StoragePlaces(folder: settings))
    }

    private func shoot() async throws -> (Library, Photoshoot) {
        let folder = root.appending(path: "Harbour", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let shoot = Photoshoot(folder: folder, record: PhotoshootRecord(json: ["id": "shoot-harbour", "name": "Harbour"]))
        let library = library()
        await library.reloadPicks(of: shoot)
        return (library, shoot)
    }

    private func undoManager() -> UndoManager {
        let manager = UndoManager()
        manager.groupsByEvent = false
        return manager
    }

    private func decide(_ action: DecisionAction, _ key: String, _ library: Library, _ shoot: Photoshoot, _ manager: UndoManager,
                        finals: Set<String> = []) {
        manager.beginUndoGrouping()
        DecisionGlue.decide(action, key: key, shoot: shoot, library: library, undoManager: manager, finals: finals)
        manager.endUndoGrouping()
    }

    private func settle(_ library: Library, _ shoot: Photoshoot) async throws {
        // Every write goes through one queue per photoshoot: a write queued last ends after all of them.
        let folder = shoot.folder
        try await library.queuePicksChange(["settle"], in: shoot) { _ in } write: { PhotoshootPicks.readChecked(in: folder) }.value
    }

    func testStarsTakeTheFlagOffAndTheFlagTakesTheStarsOff() async throws {
        let (library, shoot) = try await shoot()
        try await library.mark(["A.CR3", "B.CR3"], .rating(4), side: .originals, in: shoot, selectRated: false).value
        try await library.queueFlagged(["A.CR3"], true, in: shoot).value
        XCTAssertEqual(library.decisionMarks("A.CR3", of: shoot), .flaggedForDeletion)
        XCTAssertEqual(library.decisionMarks("B.CR3", of: shoot), DecisionMarks(stars: 4))
        try await library.mark(["A.CR3"], .rating(2), side: .originals, in: shoot, selectRated: false).value
        XCTAssertEqual(library.decisionMarks("A.CR3", of: shoot), DecisionMarks(stars: 2))
        let file = PhotoshootPicks.read(in: shoot.folder)
        XCTAssertEqual(file.rating("A.CR3", side: .originals), 2)
        XCTAssertTrue(file.flagged.isEmpty, "the file holds the same")
        // Clearing stars (0) leaves the flag as it is; the Finals side has no flag to take off.
        try await library.queueFlagged(["B.CR3"], true, in: shoot).value
        try await library.mark(["B.CR3"], .rating(0), side: .originals, in: shoot, selectRated: false).value
        XCTAssertEqual(library.decisionMarks("B.CR3", of: shoot), .flaggedForDeletion)
    }

    func testEachDecisionIsOneUndoStepAndRedoes() async throws {
        let (library, shoot) = try await shoot()
        let manager = undoManager()
        decide(.stars(3), "A.CR3", library, shoot, manager)
        XCTAssertEqual(library.decisionState("A.CR3", of: shoot), DecisionState(marks: .rated(3), editing: true))
        XCTAssertEqual(manager.undoActionName, "3 Stars")
        decide(.reject, "A.CR3", library, shoot, manager)
        XCTAssertEqual(library.decisionMarks("A.CR3", of: shoot), .flaggedForDeletion, "deciding again replaces")
        // A manager that opens its own groups: anything registered at all shows as canUndo.
        let quiet = UndoManager()
        DecisionGlue.decide(.reject, key: "A.CR3", shoot: shoot, library: library, undoManager: quiet)
        XCTAssertFalse(quiet.canUndo, "X on a Rejected photo changes nothing and registers nothing")
        manager.undo()
        XCTAssertEqual(library.decisionState("A.CR3", of: shoot), DecisionState(marks: .rated(3), editing: true), "one step: the flag only")
        manager.undo()
        XCTAssertEqual(library.decisionState("A.CR3", of: shoot), DecisionState(), "back to undecided, the selection off too")
        XCTAssertFalse(manager.canUndo, "two decisions, two steps")
        manager.redo()
        XCTAssertEqual(library.decisionState("A.CR3", of: shoot), DecisionState(marks: .rated(3), editing: true))
        try await settle(library, shoot)
        let file = PhotoshootPicks.read(in: shoot.folder)
        XCTAssertEqual(file.rating("A.CR3", side: .originals), 3)
        XCTAssertTrue(file.flagged.isEmpty)
        XCTAssertEqual(file.names(.editing), ["A.CR3"])
    }

    /// DK2: 0 sets no stars, 1 and 2 take a selection for editing off, 3 to 5 select; each one undo step.
    func testNumbersSelectAndDeselectForEditingInOneUndoStep() async throws {
        let (library, shoot) = try await shoot()
        let manager = undoManager()
        decide(.stars(4), "A.CR3", library, shoot, manager)
        decide(.stars(2), "A.CR3", library, shoot, manager)
        XCTAssertEqual(library.decisionState("A.CR3", of: shoot), DecisionState(marks: .rated(2)), "2 deselects")
        XCTAssertEqual(manager.undoActionName, "Decide Later")
        decide(.stars(0), "A.CR3", library, shoot, manager)
        XCTAssertEqual(library.decisionState("A.CR3", of: shoot), DecisionState(), "0 is no stars, not Rejected")
        manager.undo()
        XCTAssertEqual(library.decisionState("A.CR3", of: shoot), DecisionState(marks: .rated(2)))
        manager.undo()
        XCTAssertEqual(library.decisionState("A.CR3", of: shoot), DecisionState(marks: .rated(4), editing: true), "undo selects again")
        try await settle(library, shoot)
        XCTAssertEqual(PhotoshootPicks.read(in: shoot.folder).names(.editing), ["A.CR3"])
    }

    /// BATCH3A: one action on several checked photos is one undo step that puts each back as it was, and redoes.
    func testABulkDecisionIsOneUndoStep() async throws {
        let (library, shoot) = try await shoot()
        let manager = undoManager()
        decide(.stars(4), "A.CR3", library, shoot, manager)
        manager.beginUndoGrouping()
        DecisionGlue.decide(.reject, keys: ["A.CR3", "B.CR3", "C.CR3"], shoot: shoot, library: library, undoManager: manager)
        manager.endUndoGrouping()
        for key in ["A.CR3", "B.CR3", "C.CR3"] { XCTAssertEqual(library.decisionMarks(key, of: shoot), .flaggedForDeletion, key) }
        XCTAssertEqual(manager.undoActionName, "Reject")
        manager.undo()
        XCTAssertEqual(library.decisionState("A.CR3", of: shoot), DecisionState(marks: .rated(4), editing: true), "each back as it was")
        XCTAssertEqual(library.decisionState("B.CR3", of: shoot), DecisionState())
        XCTAssertEqual(library.decisionState("C.CR3", of: shoot), DecisionState())
        XCTAssertTrue(manager.canUndo, "the 4 stars are their own earlier step")
        manager.redo()
        XCTAssertEqual(library.flags(of: shoot), ["A.CR3", "B.CR3", "C.CR3"])
        try await settle(library, shoot)
        XCTAssertEqual(PhotoshootPicks.read(in: shoot.folder).flagged.count, 3)
    }

    /// BATCH3A: U or the box's untick lowers a keeper to
    /// Decide Later (so a Culled view drops it) and ⌘Z brings back its stars and its selection.
    func testUnpickIsUndoneWithItsStars() async throws {
        let (library, shoot) = try await shoot()
        let manager = undoManager()
        decide(.stars(4), "A.CR3", library, shoot, manager)
        decide(.selectForEditing(false), "A.CR3", library, shoot, manager)
        XCTAssertEqual(library.decisionState("A.CR3", of: shoot), DecisionState(marks: .rated(2)))
        XCTAssertEqual(manager.undoActionName, "Unpick")
        manager.undo()
        XCTAssertEqual(library.decisionState("A.CR3", of: shoot), DecisionState(marks: .rated(4), editing: true))
        try await settle(library, shoot)
        let file = PhotoshootPicks.read(in: shoot.folder)
        XCTAssertEqual(file.rating("A.CR3", side: .originals), 4)
        XCTAssertEqual(file.names(.editing), ["A.CR3"])
    }

    /// BATCH3A: with the editing panel open in decision mode, ⌘Z undoes the edits first, then the decisions.
    func testTheDecisionUndoHistoryReachesTheDecisionsWithNoEditsToUndo() async throws {
        let (library, shoot) = try await shoot()
        let manager = undoManager()
        decide(.reject, "A.CR3", library, shoot, manager)
        let history = DecisionUndoHistory(edits: nil, decisions: manager)
        XCTAssertTrue(history.canUndo)
        XCTAssertTrue(history.undo())
        XCTAssertEqual(library.decisionState("A.CR3", of: shoot), DecisionState())
        XCTAssertFalse(history.canUndo)
        XCTAssertTrue(history.canRedo)
        XCTAssertTrue(history.redo())
        XCTAssertEqual(library.decisionMarks("A.CR3", of: shoot), .flaggedForDeletion)
    }

    /// DK2: P picks the original for final selection, raises it to 3 stars (so selects it), selects its matched finals as
    /// final, all one undo step; with no final yet only the original's pick is stored.
    func testPPicksRaisesAndSelectsMatchedFinalsInOneUndoStep() async throws {
        let (library, shoot) = try await shoot()
        let manager = undoManager()
        try await library.mark(["A.CR3"], .rating(1), side: .originals, in: shoot, selectRated: false).value
        decide(.pick, "A.CR3", library, shoot, manager, finals: ["A.jpg"])
        XCTAssertEqual(library.decisionState("A.CR3", of: shoot, finals: ["A.jpg"]),
                       DecisionState(marks: .rated(3), editing: true, picked: true, finals: ["A.jpg"]))
        XCTAssertEqual(manager.undoActionName, "Pick")
        decide(.pick, "B.CR3", library, shoot, manager)
        try await settle(library, shoot)
        let file = PhotoshootPicks.read(in: shoot.folder)
        XCTAssertEqual(file.names(.picked), ["A.CR3", "B.CR3"], "stored on the original, with or without a final")
        XCTAssertEqual(file.names(.finals), ["A.jpg"])
        XCTAssertEqual(file.rating("B.CR3", side: .originals), 3)
        let quiet = UndoManager()
        DecisionGlue.decide(.pick, key: "B.CR3", shoot: shoot, library: library, undoManager: quiet)
        XCTAssertFalse(quiet.canUndo, "P again: no change")
        manager.undo()
        manager.undo()
        XCTAssertEqual(library.decisionState("A.CR3", of: shoot, finals: ["A.jpg"]), DecisionState(marks: .rated(1)), "one step puts it all back")
        try await settle(library, shoot)
        XCTAssertEqual(PhotoshootPicks.read(in: shoot.folder).names(.picked), [])
        XCTAssertEqual(PhotoshootPicks.read(in: shoot.folder).names(.finals), [])
    }

    func testTheResumePointIsKeptInPicksJsonWithEveryOtherKey() async throws {
        let (library, shoot) = try await shoot()
        let url = RecordStore.url(PhotoshootPicks.fileName, in: shoot.folder)
        try Data(#"{"version": 1, "decisionMode": {"originals": {"otherTool": 1}, "finals": {"x": 2}}, "mine": true}"#.utf8).write(to: url)
        await library.reloadPicks(of: shoot)
        XCTAssertNil(library.decisionPosition(of: shoot))
        try await library.setDecisionPosition("C.CR3", in: shoot).value
        XCTAssertEqual(library.decisionPosition(of: shoot), "C.CR3")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let mode = try XCTUnwrap(json["decisionMode"] as? [String: Any])
        let originals = try XCTUnwrap(mode["originals"] as? [String: Any])
        XCTAssertEqual(originals["last"] as? String, "C.CR3")
        XCTAssertEqual(originals["otherTool"] as? Int, 1)
        XCTAssertEqual((mode["finals"] as? [String: Any])?["x"] as? Int, 2)
        XCTAssertEqual(json["mine"] as? Bool, true)
        XCTAssertEqual(json["version"] as? Int, 1, "additive, still version 1")
        let reread = self.library()
        await reread.reloadPicks(of: shoot)
        XCTAssertEqual(reread.decisionPosition(of: shoot), "C.CR3", "read back after a relaunch")
    }

    /// REJ-1: Rejected is only a new word for `flags.deletion`; an existing picks.json's flags read as Rejected and are
    /// written back exactly as they were, the stored label included.
    func testAnOlderFlagsDeletionRoundTripsUnchangedAsRejected() async throws {
        let (library, shoot) = try await shoot()
        let url = RecordStore.url(PhotoshootPicks.fileName, in: shoot.folder)
        let deletion: [String: Any] = ["label": "Flagged for deletion", "folder": "/RAW", "updated": "2026-12-01T10:00:00Z",
                                       "files": ["A.CR3": ["flagged": "2026-12-01T10:00:00Z"]]]
        try JSONSerialization.data(withJSONObject: ["version": 1, "photoshoot": "shoot-harbour", "flags": ["deletion": deletion]]).write(to: url)
        await library.reloadPicks(of: shoot)
        XCTAssertEqual(library.flags(of: shoot), ["A.CR3"])
        XCTAssertEqual(DecisionWords.state(library.decisionMarks("A.CR3", of: shoot)), PhotoshootPicks.rejectedLabel)
        try await library.mark(["B.CR3"], .rating(3), side: .originals, in: shoot, selectRated: false).value
        try await library.setDecisionPosition("B.CR3", in: shoot).value
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let kept = try XCTUnwrap((json["flags"] as? [String: Any])?["deletion"] as? [String: Any])
        XCTAssertEqual(kept as NSDictionary, deletion as NSDictionary, "flags.deletion is written back unchanged")
        XCTAssertEqual(PhotoshootPicks.deletionFlag, "deletion")
        XCTAssertEqual(PhotoshootPicks.deletionLabel, "Flagged for deletion", "the stored label never changes")
    }

    /// REJ-2: X in decision mode rejects, the loupe hides the photo, progress counts it decided and the next undecided
    /// comes up; the undo puts it back in the loupe's list.
    func testRejectingInDecisionModeHidesThePhotoAndTheUndoPutsItBack() async throws {
        let (library, shoot) = try await shoot()
        let manager = undoManager()
        let folder = URL(fileURLWithPath: "/tmp/RAW", isDirectory: true)
        let files = ["A.CR3", "B.CR3", "C.CR3"].map { folder.appending(path: $0) }
        let model = try XCTUnwrap(OriginalLoupeModel.open(shown: files, pointer: files[0], inspected: nil, folder: folder))
        let marks = { (key: String) in library.decisionMarks(key, of: shoot) }
        decide(.reject, "A.CR3", library, shoot, manager)
        model.sync(rejected: library.flags(of: shoot))
        XCTAssertEqual(model.hidden, ["A.CR3"])
        XCTAssertEqual(DecisionMode.progress(model.keys, marks: marks), DecisionMode.Progress(decided: 1, total: 3), "a Rejected photo is decided")
        XCTAssertEqual(DecisionMode.next(after: "A.CR3", in: model.keys, marks: marks), "B.CR3")
        XCTAssertEqual(model.stepAway(), 1, "the loupe moves on to B")
        manager.undo()
        model.sync(rejected: library.flags(of: shoot))
        XCTAssertTrue(model.hidden.isEmpty, "the undo puts A back in the list")
        XCTAssertEqual(DecisionMode.progress(model.keys, marks: marks).decided, 0)
    }

    func testADecisionModeOfAnotherShapeIsNeverReplaced() async throws {
        let (library, shoot) = try await shoot()
        let url = RecordStore.url(PhotoshootPicks.fileName, in: shoot.folder)
        try Data(#"{"version": 1, "decisionMode": "another tool's"}"#.utf8).write(to: url)
        await library.reloadPicks(of: shoot)
        do {
            try await library.setDecisionPosition("A.CR3", in: shoot).value
            XCTFail("refused")
        } catch {}
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(json["decisionMode"] as? String, "another tool's")
    }

    /// PICK3: P on the grid, the editor and checked photos all go through `Library.apply`; it raises below 3 to 3, U
    /// lowers 3 to 5 to 2, and a Rejected original keeps its stars and its flag.
    func testPickRaisesToThreeAndUnpickLowersThreeToFiveToTwoThroughTheGridPath() async throws {
        let (library, shoot) = try await shoot()
        try await library.mark(["B.CR3"], .rating(1), side: .originals, in: shoot, selectRated: false).value
        try await library.mark(["C.CR3"], .rating(5), side: .originals, in: shoot, selectRated: false).value
        try await library.queueFlagged(["R.CR3"], true, in: shoot).value
        try await library.apply(.pick, to: ["A.CR3", "B.CR3", "C.CR3", "R.CR3"], side: .originals, in: shoot).value
        let picked = PhotoshootPicks.read(in: shoot.folder)
        XCTAssertEqual(["A.CR3", "B.CR3", "C.CR3", "R.CR3"].map { picked.rating($0, side: .originals) }, [3, 3, 5, 0])
        XCTAssertEqual(picked.names(.editing), ["A.CR3", "B.CR3", "C.CR3", "R.CR3"])
        XCTAssertEqual(Set(picked.flagged.keys), ["R.CR3"], "picking a Rejected original leaves it Rejected")

        try await library.apply(.unpick, to: ["A.CR3", "C.CR3", "R.CR3"], side: .originals, in: shoot).value
        let unpicked = PhotoshootPicks.read(in: shoot.folder)
        XCTAssertEqual(["A.CR3", "B.CR3", "C.CR3", "R.CR3"].map { unpicked.rating($0, side: .originals) }, [2, 3, 2, 0])
        XCTAssertEqual(unpicked.names(.editing), ["B.CR3"])
        XCTAssertEqual(Set(unpicked.flagged.keys), ["R.CR3"])

        try await library.mark(["D.CR3"], .rating(3), side: .originals, in: shoot, selectRated: false).value
        try await library.apply(.unpick, to: ["D.CR3"], side: .originals, in: shoot).value
        XCTAssertEqual(PhotoshootPicks.read(in: shoot.folder).rating("D.CR3", side: .originals), 3, "U on one not picked changes nothing")
    }
}

/// REJ-2: Rejected originals leave every list but the Rejected filter at once: the grid, the loupe's strip and steps, the
/// pictures made ahead and the preview plan. Synthetic names; the plan's files are the test's own, in a temporary folder.
@MainActor
final class RejectedTests: XCTestCase {
    private let folder = URL(fileURLWithPath: "/tmp/RAW", isDirectory: true)
    private func urls(_ names: [String]) -> [URL] { names.map { folder.appending(path: $0) } }

    /// A new folder of the test's own, by its real path (the temporary folder is reached through a symbolic link).
    private func realFolder() throws -> URL {
        let fm = FileManager.default
        let made = fm.testTemporaryDirectory.appending(path: "RejectedTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: made, withIntermediateDirectories: true)
        let real = try XCTUnwrap(realpath(made.path, nil))
        defer { free(real) }
        return URL(fileURLWithPath: String(cString: real), isDirectory: true)
    }

    func testEveryFilterButRejectedLeavesRejectedOut() {
        let names = ["A.CR3", "B.CR3", "C.CR3"]
        let files = urls(names)
        let rejected: Set<String> = ["B.CR3"]
        XCTAssertEqual(Rejects.visible(files, in: folder, rejected: rejected, filter: .all).map(\.lastPathComponent), ["A.CR3", "C.CR3"])
        XCTAssertEqual(Rejects.visible(files, in: folder, rejected: rejected, filter: .flagged).map(\.lastPathComponent), ["B.CR3"])
        XCTAssertEqual(Rejects.visible(files, in: folder, rejected: [], filter: .flagged), [])
        XCTAssertEqual(Rejects.visible(files, in: folder, rejected: [], filter: .keepers), files)
        let everything = Set(names)
        for filter in OriginalsFilter.allCases where filter != .flagged && filter != .decideLater {
            let shown = filter.apply(files, in: folder, picks: everything, flags: rejected, notExported: everything,
                                     ratings: Dictionary(uniqueKeysWithValues: names.map { ($0, 3) }))
            XCTAssertEqual(shown.map(\.lastPathComponent), ["A.CR3", "C.CR3"], "\(filter)")
        }
        XCTAssertEqual(OriginalsFilter.flagged.apply(files, in: folder, picks: [], flags: rejected).map(\.lastPathComponent), ["B.CR3"])
        XCTAssertEqual(OriginalsFilter.flagged.label, "Rejected")
        XCTAssertEqual(OriginalsFilter.flagged.rawValue, "flagged", "the stored filter value is unchanged")
    }

    /// Review fix: a photo both selected for editing and Rejected is left out of the count line, never called missing.
    func testTheCountLineNeverCallsARejectedPickMissing() {
        let files = urls(["A.CR3", "B.CR3", "C.CR3"])
        let rejected: Set<String> = ["B.CR3"]
        let kept = Rejects.visible(files, in: folder, rejected: rejected, filter: .all)
        XCTAssertEqual(OriginalsFilter.count(kept, in: folder, picks: ["A.CR3", "B.CR3"], rejected: rejected), "1 of 2 selected for editing")
        XCTAssertEqual(OriginalsFilter.count(kept, in: folder, picks: ["A.CR3", "B.CR3", "Gone.CR3"], rejected: rejected),
                       "1 of 2 selected for editing · 1 missing", "a pick whose file has gone is still missing")
    }

    func testTheLoupeStepsAndPrefetchesPastARejectedPhotoAndLeavesIt() throws {
        let files = urls(["A.CR3", "B.CR3", "C.CR3", "D.CR3"])
        let model = try XCTUnwrap(OriginalLoupeModel.open(shown: files, pointer: files[0], inspected: nil, folder: folder))
        model.sync(rejected: ["B.CR3", "Z.CR3"])
        XCTAssertEqual(model.hidden, ["B.CR3"], "only the loupe's own photos are hidden")
        XCTAssertFalse(model.canStep(1), "B is hidden")
        XCTAssertEqual(FilmstripFilter.offset(from: model.index, direction: 1, matching: nil, keys: model.keys, hidden: model.hidden), 2)
        XCTAssertEqual(FilmstripFilter.visible(matching: nil, keys: model.keys, current: model.index, hidden: model.hidden), [0, 2, 3])
        XCTAssertEqual(model.neighbours, [2], "the next made ahead is C, past B")
        XCTAssertEqual(model.ahead.map { $0.key }, ["C.CR3", "D.CR3"])
        XCTAssertEqual(model.shownPosition.count, 3)
        XCTAssertTrue(model.step(2))
        XCTAssertEqual(model.neighbours, [3, 0], "the previous made ahead is A, past B")
        // Rejecting the photo on screen: on to the next shown one; the last one goes back to the previous.
        model.sync(rejected: ["B.CR3", "C.CR3"])
        XCTAssertEqual(model.stepAway(), 1, "on to D")
        XCTAssertTrue(model.step(1))
        model.sync(rejected: ["B.CR3", "C.CR3", "D.CR3"])
        XCTAssertEqual(model.stepAway(), -3, "D was last: back to A, past C and B")
        XCTAssertEqual(model.stepAway(matching: ["Z.CR3"]), nil, "nothing passes the strip's filter")
        model.sync(rejected: Set(model.keys))
        XCTAssertNil(model.stepAway(), "none left: the loupe closes")
        model.sync(rejected: [])
        XCTAssertTrue(model.hidden.isEmpty, "Un-reject or an undo puts them back")
        XCTAssertEqual(model.shownPosition.count, 4)
    }

    /// Review fix: leaving a Rejected photo is tried once per photo, so a step held by an edit conflict never loops.
    func testLeavingARejectedPhotoIsTriedOncePerPhoto() throws {
        let files = urls(["A.CR3", "B.CR3", "C.CR3"])
        let model = try XCTUnwrap(OriginalLoupeModel.open(shown: files, pointer: files[0], inspected: nil, folder: folder))
        XCTAssertFalse(model.takeLeave(), "nothing hidden")
        model.sync(rejected: ["A.CR3"])
        XCTAssertTrue(model.takeLeave())
        XCTAssertFalse(model.takeLeave(), "the step was held: not tried again")
        model.sync(rejected: [])
        model.sync(rejected: ["A.CR3"])
        XCTAssertTrue(model.takeLeave(), "shown again and Rejected again: tried again")
        XCTAssertTrue(model.step(1))
        model.sync(rejected: ["A.CR3", "B.CR3"])
        XCTAssertTrue(model.takeLeave(), "another photo on screen")
    }

    func testNeighboursPassOverSkippedPhotosAndAreUnchangedWithoutThem() {
        XCTAssertEqual(NeighbourPrefetch.neighbours(of: 1, count: 3), [2, 0])
        XCTAssertEqual(NeighbourPrefetch.neighbours(of: 0, count: 1), [])
        XCTAssertEqual(NeighbourPrefetch.neighbours(of: 2, count: 5) { [1, 3].contains($0) }, [4, 0])
        XCTAssertEqual(NeighbourPrefetch.neighbours(of: 0, count: 3) { _ in true }, [])
    }

    func testThePreviewPlanNeverHoldsARejectedOriginal() throws {
        let fm = FileManager.default
        let root = try realFolder()
        let working = root.appending(path: "RAW", directoryHint: .isDirectory)
        try fm.createDirectory(at: working, withIntermediateDirectories: true)
        for name in ["A.jpg", "B.jpg"] { try Data("not a picture".utf8).write(to: working.appending(path: name)) }
        let shoot = Photoshoot(folder: root, record: PhotoshootRecord(json: ["id": "rej-\(UUID().uuidString)", "name": "Rejects", "photoDumpPath": working.path]))
        let files = Originals.list(working.path).files
        XCTAssertEqual(files.count, 2)
        let all = PreviewCache.plan(.originals, files: Rejects.visible(files, in: working, rejected: ["B.jpg"], filter: .all), listed: working, shoot: shoot)
        XCTAssertEqual(Set(all.entries.keys), ["A.jpg"])
        XCTAssertEqual(all.work.map(\.key), ["A.jpg"], "a Rejected original is never previewed")
        let only = PreviewCache.plan(.originals, files: Rejects.visible(files, in: working, rejected: ["B.jpg"], filter: .flagged), listed: working, shoot: shoot)
        XCTAssertEqual(only.work.map(\.key), ["B.jpg"], "the Rejected filter still shows them")
    }

    /// REJ-3: nothing under Originals/Rejected is listed (so never previewed or loaded); the resolver finds an original
    /// at its key or, moved there, under Rejected.
    func testTheScannerPassesOverTheRejectedFolderAndTheResolverFindsBoth() throws {
        let fm = FileManager.default
        let working = try realFolder().appending(path: "RAW", directoryHint: .isDirectory)
        let paths = ["2026-12-01/A.jpg", "D.jpg", "Rejected/C.jpg", "Rejected/2026-12-01/B.jpg"]
        for path in paths {
            let url = working.appending(path: path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("not a picture".utf8).write(to: url)
        }
        let listed = Originals.list(working.path, skipRejected: true).files.map { Originals.key($0, in: working) }
        XCTAssertEqual(listed, ["2026-12-01/A.jpg", "D.jpg"], "Rejected/C.jpg, one level down, is passed over")
        XCTAssertEqual(Originals.list(working.path).files.map { Originals.key($0, in: working) }, ["2026-12-01/A.jpg", "D.jpg", "Rejected/C.jpg"],
                       "every other caller (Finals, Batch delete, list_flags) lists it as before")
        let record = PhotoshootRecord(json: ["id": "rej-side", "name": "Rejects", "photoDumpPath": working.path, "finalsPath": working.path])
        XCTAssertEqual(PhotoshootSide.originals.listing(of: record).files.count, 2, "the Originals side skips it")
        XCTAssertEqual(PhotoshootSide.finals.listing(of: record).files.count, 3, "the Finals side lists it")
        XCTAssertEqual(Rejects.resolve("2026-12-01/A.jpg", in: working)?.path, working.appending(path: "2026-12-01/A.jpg").path)
        XCTAssertEqual(Rejects.resolve("2026-12-01/B.jpg", in: working)?.path, working.appending(path: "Rejected/2026-12-01/B.jpg").path)
        XCTAssertEqual(Rejects.resolve("C.jpg", in: working)?.path, working.appending(path: "Rejected/C.jpg").path)
        XCTAssertNil(Rejects.resolve("Gone.jpg", in: working))
        for name in ["Rejected", "rejected", "REJECTED"] { XCTAssertTrue(Rejects.isFolder(name), name) }
        for name in ["Rejected 2", VideosFolder.folderName, "2026-12-01", LightroomCatalogue.folderName] { XCTAssertFalse(Rejects.isFolder(name), name) }
    }
}
