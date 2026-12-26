//
//  AlphaFortyOneTests.swift
//  LightTableTests
//
//  Alpha 41: one selection on a photoshoot's screen. Clicking a tile checks it; every action (select for editing or
//  as final, flag for deletion, and their undoing) applies to exactly the checked files. Picks and flags stay data,
//  shown as marks. Every folder is a fake one in a temporary folder.
//

import XCTest

@MainActor
final class AlphaFortyOneTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha41-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        guard let root else { return }
        try? fm.removeItem(at: root)
    }

    private func files(_ count: Int) -> [URL] { (1...count).map { root.appending(path: "IMG_000\($0).JPG") } }

    // MARK: The checked set

    func testAClickChecksAFileAndASecondClickUnchecksIt() {
        let f = files(3)
        var checked = CheckedSet()
        XCTAssertTrue(checked.isEmpty)
        checked.click(f[1], extending: false, shown: f)
        XCTAssertEqual(checked.files, [f[1]])
        XCTAssertEqual(checked.last, f[1], "the info panel describes the last one clicked")
        checked.click(f[2], extending: false, shown: f)
        XCTAssertEqual(checked.files, [f[1], f[2]], "a plain click adds; there is no separate highlight to replace")
        checked.click(f[1], extending: false, shown: f)
        XCTAssertEqual(checked.files, [f[2]])
        XCTAssertEqual(checked.last, f[1], "still described after being unchecked")
    }

    func testShiftClickChecksTheRangeShownFromTheLastClick() {
        let f = files(6)
        var checked = CheckedSet()
        checked.click(f[1], extending: false, shown: f)
        checked.click(f[4], extending: true, shown: f)
        XCTAssertEqual(checked.files, Set(f[1...4]))
        // Under a filter only the shown files in between are checked.
        let shown = [f[0], f[2], f[5]]
        var filtered = CheckedSet()
        filtered.click(f[0], extending: false, shown: shown)
        filtered.click(f[5], extending: true, shown: shown)
        XCTAssertEqual(filtered.files, Set(shown))
        // With no earlier click, a shift-click is a plain click.
        var fresh = CheckedSet()
        fresh.click(f[3], extending: true, shown: f)
        XCTAssertEqual(fresh.files, [f[3]])
    }

    func testSelectAllChecksWhatIsShownAndClearEmptiesEverything() {
        let f = files(5)
        var checked = CheckedSet()
        checked.click(f[4], extending: false, shown: f)
        checked.checkAll([f[0], f[1]])
        XCTAssertEqual(checked.files, [f[0], f[1], f[4]], "select all never unchecks a file the filter hides")
        XCTAssertEqual(checked.hidden(shown: [f[0], f[1]]), 1)
        checked.clear()
        XCTAssertTrue(checked.isEmpty)
        XCTAssertNil(checked.last)
    }

    func testTheCheckedSetSurvivesAFilterAndDropsFilesThatHaveGone() {
        let f = files(4)
        var checked = CheckedSet()
        checked.checkAll(f)
        // A filter or sort changes only what is shown; nothing in the set depends on it.
        XCTAssertEqual(checked.hidden(shown: [f[0]]), 3)
        XCTAssertEqual(checked.count, 4)
        checked.click(f[3], extending: false, shown: f)
        checked.click(f[3], extending: false, shown: f)
        checked.keep([f[0], f[1]])
        XCTAssertEqual(checked.files, [f[0], f[1]])
        XCTAssertNil(checked.last, "the last one clicked went, so the panel describes nothing")
    }

    func testKeysAndTheRightClickMenuActOnTheCheckedFilesOrTheOneFile() {
        let f = files(3)
        var checked = CheckedSet()
        XCTAssertEqual(checked.targets(pointer: f[2]), [f[2]], "nothing checked: the file under the pointer (alpha 36)")
        XCTAssertEqual(checked.targets(pointer: nil), [])
        checked.click(f[0], extending: false, shown: f)
        checked.click(f[1], extending: false, shown: f)
        XCTAssertEqual(checked.targets(pointer: f[2]), [f[0], f[1]], "the checked files win over the pointer")
        XCTAssertEqual(checked.menuTargets(f[0]), [f[0], f[1]], "right-click on a checked file: every checked file")
        XCTAssertEqual(checked.menuTargets(f[2]), [f[2]], "right-click on an unchecked file: that file alone")
    }

    // MARK: The actions

    func testActionsAreDisabledWithNothingCheckedAndFlagsAreForOriginalsOnly() {
        let none = Set<String>()
        for action in CheckedAction.allCases {
            XCTAssertFalse(action.applies(to: none, side: .originals, picks: [], flags: []), "\(action) with nothing checked")
        }
        let keys: Set = ["a.jpg", "b.jpg"]
        XCTAssertTrue(CheckedAction.pick.applies(to: keys, side: .originals, picks: ["a.jpg"], flags: []))
        XCTAssertFalse(CheckedAction.pick.applies(to: keys, side: .originals, picks: keys, flags: []), "all already selected")
        XCTAssertTrue(CheckedAction.unpick.applies(to: keys, side: .finals, picks: ["b.jpg"], flags: []))
        XCTAssertFalse(CheckedAction.unpick.applies(to: keys, side: .originals, picks: [], flags: []))
        XCTAssertTrue(CheckedAction.flag.applies(to: keys, side: .originals, picks: [], flags: []))
        XCTAssertFalse(CheckedAction.flag.applies(to: keys, side: .finals, picks: [], flags: []), "flagging is for originals only")
        XCTAssertTrue(CheckedAction.unflag.applies(to: keys, side: .originals, picks: [], flags: ["a.jpg"]))
        XCTAssertFalse(CheckedAction.unflag.applies(to: keys, side: .finals, picks: [], flags: ["a.jpg"]))
    }

    func testEveryActionNamesItsSideAndTheCountOfCheckedFiles() {
        XCTAssertEqual(CheckedAction.pick.label(.originals), "Select for Editing")
        XCTAssertEqual(CheckedAction.pick.label(.finals), "Select as Final")
        XCTAssertEqual(CheckedAction.unpick.label(.originals), "Remove from Editing")
        XCTAssertEqual(CheckedAction.unpick.label(.finals), "Deselect as Final")
        XCTAssertEqual(CheckedAction.flag.label(.originals), "Reject")
        XCTAssertEqual(CheckedAction.unflag.label(.originals), "Un-reject")
        XCTAssertEqual(CheckedAction.flag.label(.originals), CheckedAction.flag.label(.finals), "one slot, the same word on both sides")
        XCTAssertTrue(CheckedAction.pick.help(count: 3, side: .originals).contains("3 checked originals"))
        XCTAssertTrue(CheckedAction.pick.help(count: 1, side: .finals).contains("1 checked final"))
        XCTAssertFalse(CheckedAction.pick.help(count: 1, side: .finals).contains("1 checked finals"))
        XCTAssertEqual(CheckedAction.flag.help(count: 2, side: .finals), "Rejecting is for originals only.")
        XCTAssertEqual(CheckedSet.summary(count: 0, hidden: 0), "No photo highlighted")
        XCTAssertEqual(CheckedSet.summary(count: 4, hidden: 0), "4 checked")
        XCTAssertEqual(CheckedSet.summary(count: 4, hidden: 3), "4 checked · 3 hidden by the filter")
    }

    func testAnActionWritesExactlyTheCheckedFilesAndKeepsTheRest() async throws {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(root.appending(path: "Photography"))
        p.photoDumpFolder = FolderRef(root.appending(path: "Photo Dump"))
        registry.update(p)
        try fm.createDirectory(at: root.appending(path: "Photography"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appending(path: "Photo Dump"), withIntermediateDirectories: true)
        let library = Library(persist: false, showDemo: false, personas: registry, places: StoragePlaces(folder: root.appending(path: "Settings/Places")))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Rooftops", kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        let record0 = try Data(contentsOf: shoot.folder.appending(path: PhotoshootRecord.fileName))

        try await library.apply(.pick, to: ["keep.jpg"], side: .originals, in: shoot).value
        try await library.apply(.flag, to: ["old.jpg"], side: .originals, in: shoot).value
        // Two checked, one of them hidden by the filter: both are acted on, nothing else.
        try await library.apply(.pick, to: ["a.jpg", "hidden.jpg"], side: .originals, in: shoot).value
        var picks = PhotoshootPicks.read(in: shoot.folder)
        XCTAssertEqual(picks.names(.editing), ["keep.jpg", "a.jpg", "hidden.jpg"])
        XCTAssertEqual(picks.names(.finals), [])
        try await library.apply(.flag, to: ["a.jpg"], side: .originals, in: shoot).value
        picks = PhotoshootPicks.read(in: shoot.folder)
        XCTAssertEqual(Set(picks.flagged.keys), ["old.jpg", "a.jpg"])
        XCTAssertEqual(picks.names(.editing), ["keep.jpg", "a.jpg", "hidden.jpg"], "a flag leaves the picks")
        try await library.apply(.unpick, to: ["a.jpg", "keep.jpg"], side: .originals, in: shoot).value
        try await library.apply(.unflag, to: ["old.jpg"], side: .originals, in: shoot).value
        try await library.apply(.pick, to: ["x.webp"], side: .finals, in: shoot).value
        do {
            try await library.apply(.flag, to: ["x.webp"], side: .finals, in: shoot).value
            XCTFail("a final is never flagged")
        } catch {
            XCTAssertEqual(error.localizedDescription, CheckedAction.finalsCannotFlag)
        }
        picks = PhotoshootPicks.read(in: shoot.folder)
        XCTAssertEqual(picks.names(.editing), ["hidden.jpg"])
        XCTAssertEqual(picks.names(.finals), ["x.webp"])
        XCTAssertEqual(Set(picks.flagged.keys), ["a.jpg"])
        XCTAssertEqual(library.picks(.editing, of: shoot), ["hidden.jpg"])
        XCTAssertEqual(library.flags(of: shoot), ["a.jpg"])
        XCTAssertEqual(try Data(contentsOf: shoot.folder.appending(path: PhotoshootRecord.fileName)), record0, "photoshoot.json untouched")
    }

    // MARK: The navigation map

    func testTheMapWalksTheActionBarAndNoLongerTheInfoPanelsCheckbox() {
        let rows = NavigationMap.edges(from: .photoshoot).map(\.input)
        XCTAssertTrue(rows.contains(.originalTile))
        XCTAssertTrue(rows.contains(.flagButton))
        XCTAssertTrue(rows.contains(.clearSelectionButton))
        XCTAssertTrue(rows.contains(.flagKey))
        XCTAssertFalse(NavigationMap.Input.allCases.map(\.rawValue).contains("Flag for deletion in the info panel"))
        for input in [NavigationMap.Input.flagButton, .clearSelectionButton, .flagKey] {
            XCTAssertEqual(NavigationMap.edges(from: .photoshoot).first { $0.input == input }?.outcome, .stays)
        }
    }
}
