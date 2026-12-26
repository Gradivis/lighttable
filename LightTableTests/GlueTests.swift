//
//  GlueTests.swift
//  LightTableTests
//
//  TESTFIX1: the SwiftUI-side glue of SCAN1 and ARROWS1, driven with a real UndoManager and plain values (no view, no key
//  window): the first-open sweep's undo, the rating's one-step undo, the arrow branch of the grid's key handler, and
//  Settings' Cancel on the Finals pass. Synthetic names and temporary folders of the test's own.
//

import LightTableKit
import PhotoSense
import SwiftUI
import XCTest

@MainActor
final class RatedForEditingGlueTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let keys = ["A.CR3", "B.CR3", "C.CR3", "D.CR3", "E.CR3"]

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true).appending(path: "GlueTests-\(UUID().uuidString)", directoryHint: .isDirectory)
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

    /// A manager that closes its groups itself, so a test needs no run loop turn between a step and its undo.
    private func undoManager() -> UndoManager {
        let manager = UndoManager()
        manager.groupsByEvent = false
        return manager
    }

    /// Runs `body` inside one undo group, as a run loop turn would.
    private func grouped(_ manager: UndoManager, _ body: () async -> Void) async {
        manager.beginUndoGrouping()
        await body()
        manager.endUndoGrouping()
    }

    private func ratedShoot(_ library: Library, selected: Set<String> = []) async throws -> Photoshoot {
        let shoot = try shoot()
        await library.reloadPicks(of: shoot)
        try await library.mark(["A.CR3", "D.CR3"], .rating(5), side: .originals, in: shoot, selectRated: false).value
        try await library.mark(["B.CR3"], .rating(4), side: .originals, in: shoot, selectRated: false).value
        try await library.mark(["C.CR3"], .rating(3), side: .originals, in: shoot, selectRated: false).value
        if !selected.isEmpty { try await library.setPicked(selected, true, stage: .editing, in: shoot) }
        return shoot
    }

    // MARK: The sweep

    func testSweepOnOpenRegistersOneUndoThatRevertsOnlyTheSweptPhotos() async throws {
        let library = library(), manager = undoManager()
        let shoot = try await ratedShoot(library, selected: ["D.CR3"])
        await grouped(manager) {
            await RatedForEditingGlue.sweepOnOpen(library: library, shoot: shoot, side: .originals, keys: keys, isCopyOrOffline: false,
                                                  enabled: true, undoManager: manager)
        }
        XCTAssertEqual(library.picks(.editing, of: shoot), ["A.CR3", "B.CR3", "D.CR3"])
        XCTAssertTrue(manager.canUndo)
        XCTAssertEqual(manager.undoActionName, RatedForEditing.undoName)
        manager.undo()
        XCTAssertFalse(manager.canUndo, "exactly one step")
        await library.reloadPicks(of: shoot)
        XCTAssertEqual(library.picks(.editing, of: shoot), ["D.CR3"], "the earlier selection stays")
        XCTAssertEqual(PhotoshootPicks.read(in: shoot.folder).names(.editing), ["D.CR3"])
    }

    func testSweepOnOpenRegistersNothingWhenItGuardsOrSelectsNothing() async throws {
        // A manager that opens its own groups: anything registered at all shows as canUndo (an empty explicit group would too).
        let manager = UndoManager()
        func sweep(_ library: Library, _ shoot: Photoshoot, side: PhotoshootSide = .originals, offline: Bool = false, enabled: Bool = true,
                   keys: [String]? = nil) async {
            await RatedForEditingGlue.sweepOnOpen(library: library, shoot: shoot, side: side, keys: keys ?? self.keys, isCopyOrOffline: offline,
                                                  enabled: enabled, undoManager: manager)
        }
        let library = library()
        let shoot = try await ratedShoot(library)
        await sweep(library, shoot, side: .finals)
        await sweep(library, shoot, offline: true)
        await sweep(library, shoot, enabled: false)
        XCTAssertFalse(manager.canUndo)
        XCTAssertEqual(library.picks(.editing, of: shoot), [], "none of the guarded calls swept")
        XCTAssertEqual(PhotoshootPicks.read(in: shoot.folder).sweeps, [], "and none recorded it")
        // Picks not read yet.
        let unread = self.library()
        await sweep(unread, shoot)
        XCTAssertFalse(manager.canUndo)
        // Nothing to select: recorded, but no undo step.
        let bare = self.library()
        let empty = try shoot0(named: "Empty")
        await bare.reloadPicks(of: empty)
        await sweep(bare, empty)
        XCTAssertFalse(manager.canUndo)
        XCTAssertEqual(PhotoshootPicks.read(in: empty.folder).sweeps, [PhotoshootPicks.ratedSweep])
        // No undo manager at all (a view with none): still sweeps, nothing to register on.
        await RatedForEditingGlue.sweepOnOpen(library: library, shoot: shoot, side: .originals, keys: keys, isCopyOrOffline: false, enabled: true,
                                              undoManager: nil)
        XCTAssertEqual(library.picks(.editing, of: shoot), ["A.CR3", "B.CR3", "D.CR3"])
    }

    private func shoot0(named name: String) throws -> Photoshoot {
        let folder = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return Photoshoot(folder: folder, record: PhotoshootRecord(json: ["id": "shoot-\(name.lowercased())", "name": name]))
    }

    // MARK: The rating

    func testARatingThatSelectsIsOneUndoStepRevertingRatingAndSelection() async throws {
        let library = library(), manager = undoManager()
        let shoot = try shoot()
        await library.reloadPicks(of: shoot)
        try await library.mark(["A.CR3"], .rating(2), side: .originals, in: shoot, selectRated: false).value
        try await library.setPicked(["B.CR3"], true, stage: .editing, in: shoot)
        await grouped(manager) {
            RatedForEditingGlue.mark(["A.CR3", "B.CR3"], .rating(5), side: .originals, shoot: shoot, library: library,
                                     ratings: library.ratings(.originals, of: shoot), picks: library.picks(.editing, of: shoot), isCopy: false,
                                     on: true, undoManager: manager)
        }
        XCTAssertEqual(library.ratings(.originals, of: shoot), ["A.CR3": 5, "B.CR3": 5])
        XCTAssertEqual(library.picks(.editing, of: shoot), ["A.CR3", "B.CR3"])
        XCTAssertTrue(manager.canUndo)
        XCTAssertEqual(manager.undoActionName, PhotoChange.rating(5).label, "BATCH5: named by the rating")
        manager.undo()
        XCTAssertFalse(manager.canUndo, "exactly one step")
        await library.reloadPicks(of: shoot)
        XCTAssertEqual(library.ratings(.originals, of: shoot), ["A.CR3": 2], "A's old rating back; B had none")
        XCTAssertEqual(library.picks(.editing, of: shoot), ["B.CR3"], "only what the rating selected comes off")
    }

    /// BATCH5: stars on the Originals are one undo step whether or not they select; content flags, Finals stars, a
    /// listed copy, nothing named or nothing changed register none.
    func testOnlyAnOriginalsRatingThatChangesSomethingRegistersAnUndo() async throws {
        let library = library(), manager = UndoManager()
        let shoot = try shoot()
        await library.reloadPicks(of: shoot)
        try await library.setPicked(["B.CR3"], true, stage: .editing, in: shoot)
        try await library.mark(["A.CR3"], .rating(2), side: .originals, in: shoot, selectRated: false).value
        func rate(_ names: Set<String>, _ change: PhotoChange, side: PhotoshootSide = .originals, on: Bool = true, copy: Bool = false) async {
            RatedForEditingGlue.mark(names, change, side: side, shoot: shoot, library: library, ratings: library.ratings(side, of: shoot),
                                     picks: library.picks(side.stage, of: shoot), isCopy: copy, on: on, undoManager: manager)
        }
        await rate(["A.CR3"], .rating(2))
        await rate(["C.CR3"], .content(.nudity, true))
        await rate(["C.CR3"], .rating(5), side: .finals)
        XCTAssertFalse(manager.canUndo, "the same stars again, a content flag and a final's stars register nothing")
        XCTAssertEqual(library.ratings(.finals, of: shoot)["C.CR3"], 5, "the final's rating itself was still made")
        // A listed copy or an empty set does nothing at all.
        await rate(["D.CR3"], .rating(5), copy: true)
        await rate([], .rating(5))
        XCTAssertNil(library.ratings(.originals, of: shoot)["D.CR3"])
        XCTAssertFalse(manager.canUndo)
        XCTAssertEqual(library.picks(.editing, of: shoot), ["B.CR3"])
    }

    /// 208-E5: three stars outside decision mode also picks (select for editing), in one undo step, undone together.
    func testThreeStarsAlsoPickAndAreOneUndoStep() async throws {
        let library = library(), manager = undoManager()
        let shoot = try shoot()
        await library.reloadPicks(of: shoot)
        await grouped(manager) {
            RatedForEditingGlue.mark(["A.CR3"], .rating(3), side: .originals, shoot: shoot, library: library,
                                     ratings: library.ratings(.originals, of: shoot), picks: library.picks(.editing, of: shoot), isCopy: false,
                                     on: true, undoManager: manager)
        }
        XCTAssertEqual(library.ratings(.originals, of: shoot), ["A.CR3": 3])
        XCTAssertEqual(library.picks(.editing, of: shoot), ["A.CR3"])
        manager.undo()
        XCTAssertFalse(manager.canUndo, "exactly one step")
        await library.reloadPicks(of: shoot)
        XCTAssertNil(library.ratings(.originals, of: shoot)["A.CR3"])
        XCTAssertEqual(library.picks(.editing, of: shoot), [])
        manager.redo()
        XCTAssertEqual(library.picks(.editing, of: shoot), ["A.CR3"])
        // Picked already, then unpicked by hand (U): the star stays and can be rated again, picking again.
        try await library.setPicked(["A.CR3"], false, stage: .editing, in: shoot)
        await grouped(manager) {
            RatedForEditingGlue.mark(["A.CR3"], .rating(4), side: .originals, shoot: shoot, library: library,
                                     ratings: library.ratings(.originals, of: shoot), picks: library.picks(.editing, of: shoot), isCopy: false,
                                     on: true, undoManager: manager)
        }
        XCTAssertEqual(library.picks(.editing, of: shoot), ["A.CR3"])
    }

    func testARatingThatSelectsWithoutAnUndoManagerStillRatesAndSelects() async throws {
        let library = library()
        let shoot = try shoot()
        await library.reloadPicks(of: shoot)
        RatedForEditingGlue.mark(["A.CR3"], .rating(4), side: .originals, shoot: shoot, library: library, ratings: [:], picks: [], isCopy: false, on: true,
                                 undoManager: nil)
        XCTAssertEqual(library.picks(.editing, of: shoot), ["A.CR3"])
        XCTAssertEqual(library.ratings(.originals, of: shoot), ["A.CR3": 4])
    }

    // MARK: BATCH5: bulk marks outside decision mode

    func testBulkStarsOnCheckedOriginalsAreOneUndoStepThatPutsEveryOneBackAndRedoes() async throws {
        let library = library(), manager = undoManager()
        let shoot = try shoot()
        await library.reloadPicks(of: shoot)
        try await library.mark(["A.CR3"], .rating(2), side: .originals, in: shoot, selectRated: false).value
        try await library.apply(.flag, to: ["C.CR3"], side: .originals, in: shoot).value
        await grouped(manager) {
            RatedForEditingGlue.mark(["A.CR3", "B.CR3", "C.CR3"], .rating(1), side: .originals, shoot: shoot, library: library,
                                     ratings: library.ratings(.originals, of: shoot), picks: library.picks(.editing, of: shoot), isCopy: false,
                                     on: true, undoManager: manager)
        }
        XCTAssertEqual(library.ratings(.originals, of: shoot), ["A.CR3": 1, "B.CR3": 1, "C.CR3": 1])
        XCTAssertEqual(library.flags(of: shoot), [], "stars take the Rejected mark off")
        manager.undo()
        XCTAssertFalse(manager.canUndo, "one step for all three")
        await library.reloadPicks(of: shoot)
        XCTAssertEqual(library.ratings(.originals, of: shoot), ["A.CR3": 2])
        XCTAssertEqual(library.flags(of: shoot), ["C.CR3"], "and C is Rejected again")
        XCTAssertTrue(manager.canRedo)
        manager.redo()
        await library.reloadPicks(of: shoot)
        XCTAssertEqual(library.ratings(.originals, of: shoot), ["A.CR3": 1, "B.CR3": 1, "C.CR3": 1])
        XCTAssertEqual(library.flags(of: shoot), [])
    }

    func testBulkPickAndUnpickAreOneUndoStepWithTheirStars() async throws {
        let library = library(), manager = undoManager()
        let shoot = try shoot()
        await library.reloadPicks(of: shoot)
        try await library.mark(["A.CR3"], .rating(1), side: .originals, in: shoot, selectRated: false).value
        try await library.mark(["B.CR3"], .rating(5), side: .originals, in: shoot, selectRated: false).value
        await grouped(manager) {
            CheckedActionGlue.act(.pick, on: ["A.CR3", "B.CR3"], side: .originals, shoot: shoot, library: library, undoManager: manager)
        }
        XCTAssertEqual(library.picks(.editing, of: shoot), ["A.CR3", "B.CR3"])
        XCTAssertEqual(library.ratings(.originals, of: shoot), ["A.CR3": 3, "B.CR3": 5], "PICK3 raises A to 3")
        XCTAssertEqual(manager.undoActionName, CheckedAction.pick.label(.originals))
        await grouped(manager) {
            CheckedActionGlue.act(.unpick, on: ["A.CR3", "B.CR3"], side: .originals, shoot: shoot, library: library, undoManager: manager)
        }
        XCTAssertEqual(library.picks(.editing, of: shoot), [])
        XCTAssertEqual(library.ratings(.originals, of: shoot), ["A.CR3": 2, "B.CR3": 2], "PICK3 lowers both to 2")
        manager.undo()
        await library.reloadPicks(of: shoot)
        XCTAssertEqual(library.picks(.editing, of: shoot), ["A.CR3", "B.CR3"], "the unpick undone")
        XCTAssertEqual(library.ratings(.originals, of: shoot), ["A.CR3": 3, "B.CR3": 5])
        manager.undo()
        XCTAssertFalse(manager.canUndo, "two actions, two steps")
        await library.reloadPicks(of: shoot)
        XCTAssertEqual(library.picks(.editing, of: shoot), [])
        XCTAssertEqual(library.ratings(.originals, of: shoot), ["A.CR3": 1, "B.CR3": 5])
    }

    /// 212-P1: Unpick takes the P mark (Final Selection) off too, one undo step with the rest; before, only an undo could.
    func testUnpickTakesThePickForFinalSelectionOffAsOneUndoStep() async throws {
        let library = library(), manager = undoManager()
        let shoot = try shoot()
        await library.reloadPicks(of: shoot)
        try await library.mark(["A.CR3"], .rating(1), side: .originals, in: shoot, selectRated: false).value
        try await library.setPicked(["A.CR3"], true, stage: .picked, in: shoot)
        let picked = library.picks(.picked, of: shoot)
        XCTAssertTrue(CheckedAction.unpick.applies(to: ["A.CR3"], side: .originals, picks: [], flags: [], picked: picked),
                      "picked for final selection, not for editing: U still applies")
        XCTAssertFalse(CheckedAction.unpick.applies(to: ["A.CR3"], side: .originals, picks: [], flags: []))
        await grouped(manager) {
            CheckedActionGlue.act(.unpick, on: ["A.CR3"], side: .originals, shoot: shoot, library: library, undoManager: manager)
        }
        XCTAssertEqual(library.picks(.picked, of: shoot), [])
        await library.reloadPicks(of: shoot)
        XCTAssertEqual(library.picks(.picked, of: shoot), [], "written to picks.json")
        XCTAssertEqual(library.ratings(.originals, of: shoot), ["A.CR3": 1], "1 star stays 1")
        manager.undo()
        await library.reloadPicks(of: shoot)
        XCTAssertEqual(library.picks(.picked, of: shoot), ["A.CR3"], "one undo puts it back")
    }

    func testFinalsActionsAndActionsThatChangeNothingRegisterNoUndo() async throws {
        let library = library(), manager = UndoManager()
        let shoot = try shoot()
        await library.reloadPicks(of: shoot)
        try await library.setPicked(["A.CR3"], true, stage: .editing, in: shoot)
        try await library.mark(["A.CR3"], .rating(3), side: .originals, in: shoot, selectRated: false).value
        CheckedActionGlue.act(.pick, on: ["A.CR3"], side: .originals, shoot: shoot, library: library, undoManager: manager)
        CheckedActionGlue.act(.pick, on: ["F.jpg"], side: .finals, shoot: shoot, library: library, undoManager: manager)
        XCTAssertFalse(manager.canUndo)
        XCTAssertEqual(library.picks(.finals, of: shoot), ["F.jpg"], "the Finals call itself still runs")
    }
}

// MARK: - The arrows

@MainActor
final class ArrowKeyGlueTests: XCTestCase {
    private let shown = (0..<10).map { URL(fileURLWithPath: "/w/\($0).CR2") }
    /// 760 pt of grid at the standard tile makes four columns.
    private let width: CGFloat = 760
    private let size = GridSize.standard

    private func press(_ key: KeyEquivalent, _ modifiers: EventModifiers = [], selection: inout GridSelection, pointer: inout URL?,
                       arrowedTo: inout URL?, shown: [URL]? = nil) -> Bool {
        ArrowKeyGlue.handle(key, modifiers: modifiers, selection: &selection, pointer: &pointer, arrowedTo: &arrowedTo,
                            shown: shown ?? self.shown, photoSize: size, gridWidth: width)
    }

    func testTheGridHasFourColumnsHere() {
        let tile = GridSize.tile(size, gridWidth: width)
        XCTAssertEqual(GridArrow.columns(width: width, minimum: tile.min, gap: GridSize.gap), 4)
    }

    func testUnmodifiedArrowsMoveByOnePhotoOrOneRowAndSetTheScrollTargetAndClearThePointer() {
        var selection = GridSelection()
        var pointer: URL? = shown[8]
        var arrowedTo: URL?
        selection.apply(.highlight, on: shown[5], shown: shown)
        XCTAssertTrue(press(.rightArrow, selection: &selection, pointer: &pointer, arrowedTo: &arrowedTo))
        XCTAssertEqual(selection.highlighted, shown[6])
        XCTAssertEqual(arrowedTo, shown[6])
        XCTAssertNil(pointer, "the pointer yields to the keyboard")
        XCTAssertTrue(press(.leftArrow, selection: &selection, pointer: &pointer, arrowedTo: &arrowedTo))
        XCTAssertEqual(selection.highlighted, shown[5])
        XCTAssertTrue(press(.downArrow, selection: &selection, pointer: &pointer, arrowedTo: &arrowedTo))
        XCTAssertEqual(selection.highlighted, shown[9], "one row is four photos")
        XCTAssertEqual(arrowedTo, shown[9])
        XCTAssertTrue(press(.upArrow, selection: &selection, pointer: &pointer, arrowedTo: &arrowedTo))
        XCTAssertEqual(selection.highlighted, shown[5])
        XCTAssertTrue(press(.upArrow, selection: &selection, pointer: &pointer, arrowedTo: &arrowedTo))
        XCTAssertTrue(press(.upArrow, selection: &selection, pointer: &pointer, arrowedTo: &arrowedTo))
        XCTAssertEqual(selection.highlighted, shown[1], "no wrap at the top: the second press stays")
    }

    func testNothingSelectedLandsOnTheFirstPhotoAndTheSelectionCollapses() {
        var selection = GridSelection()
        var pointer: URL?, arrowedTo: URL?
        selection.apply(.toggle, on: shown[3], shown: shown)
        selection.apply(.extend, on: shown[5], shown: shown)
        XCTAssertEqual(selection.checked.files.count, 3)
        selection.reset()
        XCTAssertTrue(press(.downArrow, selection: &selection, pointer: &pointer, arrowedTo: &arrowedTo))
        XCTAssertEqual(arrowedTo, shown[0])
        selection.apply(.toggle, on: shown[3], shown: shown)
        selection.apply(.extend, on: shown[5], shown: shown)
        XCTAssertTrue(press(.leftArrow, selection: &selection, pointer: &pointer, arrowedTo: &arrowedTo))
        XCTAssertTrue(selection.checked.isEmpty, "the arrow collapses a multiple selection to the photo it lands on")
        XCTAssertEqual(selection.highlighted, arrowedTo)
    }

    func testAnArrowWithNothingShownIsHandledAndChangesNothing() {
        var selection = GridSelection()
        var pointer: URL? = shown[1]
        var arrowedTo: URL?
        XCTAssertTrue(press(.rightArrow, selection: &selection, pointer: &pointer, arrowedTo: &arrowedTo, shown: []))
        XCTAssertNil(selection.highlighted)
        XCTAssertNil(arrowedTo)
        XCTAssertEqual(pointer, shown[1])
    }

    func testShiftCommandOptionControlArrowsAreLeftAlone() {
        for modifier: EventModifiers in [.shift, .command, .option, .control, [.shift, .command]] {
            var selection = GridSelection()
            var pointer: URL? = shown[2]
            var arrowedTo: URL?
            selection.apply(.highlight, on: shown[5], shown: shown)
            for key in [KeyEquivalent.leftArrow, .rightArrow, .upArrow, .downArrow] {
                XCTAssertFalse(press(key, modifier, selection: &selection, pointer: &pointer, arrowedTo: &arrowedTo), "\(modifier) \(key)")
            }
            XCTAssertEqual(selection.highlighted, shown[5])
            XCTAssertEqual(pointer, shown[2])
            XCTAssertNil(arrowedTo)
        }
    }

    func testTheNumericPadFlagAloneStillCountsAsUnmodified() {
        var selection = GridSelection()
        var pointer: URL?, arrowedTo: URL?
        XCTAssertTrue(press(.rightArrow, .numericPad, selection: &selection, pointer: &pointer, arrowedTo: &arrowedTo))
        XCTAssertEqual(arrowedTo, shown[0])
    }

    /// ARROWFIX1: the flags AppKit puts on a plain arrow press. `.function` by its raw value (64 on macOS 26, printed from the
    /// SDK) because naming it is deprecated; it sits outside `.all`, so a test reading `.all` would miss it.
    private static let function = EventModifiers(rawValue: 64)

    func testTheFunctionFlagIsNoneOfTheNamedOnes() {
        XCTAssertTrue(Self.function.isDisjoint(with: .all))
        XCTAssertTrue(Self.function.isDisjoint(with: .numericPad))
    }

    func testOnlyShiftCommandOptionAndControlCountAsModifiers() {
        for flags: EventModifiers in [[], .numericPad, Self.function, [.numericPad, Self.function], [.numericPad, Self.function, .capsLock], .capsLock] {
            XCTAssertTrue(ArrowKeyGlue.isPlain(flags), "\(flags.rawValue)")
        }
        for held: EventModifiers in [.shift, .command, .option, .control] {
            XCTAssertFalse(ArrowKeyGlue.isPlain(held.union([.numericPad, Self.function])), "\(held.rawValue)")
        }
    }

    func testArrowsAsAppKitDeliversThemMoveFromAClickedTile() {
        for flags: EventModifiers in [.numericPad, Self.function, [.numericPad, Self.function], [.numericPad, Self.function, .capsLock]] {
            var selection = GridSelection()
            var pointer: URL? = shown[5]
            var arrowedTo: URL?
            selection.apply(.highlight, on: shown[5], shown: shown)
            XCTAssertTrue(press(.downArrow, flags, selection: &selection, pointer: &pointer, arrowedTo: &arrowedTo), "\(flags.rawValue)")
            XCTAssertEqual(selection.highlighted, shown[9], "one row is four photos")
            XCTAssertTrue(press(.leftArrow, flags, selection: &selection, pointer: &pointer, arrowedTo: &arrowedTo))
            XCTAssertEqual(selection.highlighted, shown[8])
            XCTAssertEqual(arrowedTo, shown[8])
            XCTAssertNil(pointer, "the pointer yields to the keyboard")
        }
    }

    func testShiftArrowWithTheAppKitFlagsIsStillLeftAlone() {
        var selection = GridSelection()
        var pointer: URL?, arrowedTo: URL?
        selection.apply(.highlight, on: shown[5], shown: shown)
        XCTAssertFalse(press(.rightArrow, [.shift, .numericPad, Self.function], selection: &selection, pointer: &pointer, arrowedTo: &arrowedTo))
        XCTAssertEqual(selection.highlighted, shown[5])
    }

    func testOtherKeysAreNotArrows() {
        var selection = GridSelection()
        var pointer: URL?, arrowedTo: URL?
        for key in [KeyEquivalent("a"), .space, .return, .escape, .tab] {
            XCTAssertFalse(press(key, selection: &selection, pointer: &pointer, arrowedTo: &arrowedTo))
        }
        XCTAssertNil(arrowedTo)
    }
}

// MARK: - Settings' Cancel

@MainActor
final class CancelPassTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var finals: URL!

    override func setUpWithError() throws {
        root = fm.testTemporaryDirectory.appending(path: "GlueCancel/\(UUID().uuidString)", directoryHint: .isDirectory)
        finals = root.appending(path: "Shoot/Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
    }

    private final class Describer: PhotoDescriber, @unchecked Sendable {
        let model = "fake-1"
        private let lock = NSLock()
        private var asked: [String] = []
        var calls: [String] { lock.withLock { asked } }
        func unavailable() async -> String? { nil }
        func describe(_ photo: URL) async throws -> GeneratedCaption {
            lock.withLock { asked.append(photo.lastPathComponent) }
            return GeneratedCaption(description: "A photo.", keywords: ["photo"])
        }
    }

    /// Holds the pass at its first wait until the test lets it go (cancelled or not).
    private final class Held: IdleGate, @unchecked Sendable {
        private let lock = NSLock()
        private var reached = false, open = false
        var isHeld: Bool { lock.withLock { reached } }
        func release() { lock.withLock { open = true } }
        func waitUntilIdle() async {
            lock.withLock { reached = true }
            while !lock.withLock({ open }) { try? await Task.sleep(for: .milliseconds(5)) }
        }
    }

    private struct Idle: IdleGate { func waitUntilIdle() async {} }

    private func run(describer: Describer, gate: any IdleGate) throws -> (FinalsCaptions, AnalysisPlaces) {
        for name in ["One.jpg", "Two.jpg", "Three.jpg"] { try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: finals.appending(path: name)) }
        let places = AnalysisPlaces(folders: [.init(finals: finals, store: finals.deletingLastPathComponent(), shoot: finals.deletingLastPathComponent())])
        let run = FinalsCaptions(indexURL: root.appending(path: "Support/analysis.json"), describer: describer, vision: NoVision(), gate: gate,
                                 pause: .zero)
        run.places = { places }
        return (run, places)
    }

    func testCancellingARunningPassStopsItBeforeTheNextPhotoAndSaysSo() async throws {
        let describer = Describer(), gate = Held()
        let (run, places) = try run(describer: describer, gate: gate)
        let pass = Task { await run.pass(places: places) }
        while !gate.isHeld { try await Task.sleep(for: .milliseconds(5)) }
        run.cancelPass()
        gate.release()
        await pass.value
        XCTAssertEqual(describer.calls, [], "stopped after the wait, before describing")
        XCTAssertEqual(run.state, .waiting(FinalsCaptionWords.cancelled))
        XCTAssertNil(FinalsCaptionWords.progress(run.state), "the progress line goes, so Settings' Cancel dims")
    }

    func testCancellingWhenNothingIsRunningIsANoOpTheNextPassIgnores() async throws {
        let describer = Describer()
        let (run, places) = try run(describer: describer, gate: Idle())
        run.cancelPass()
        XCTAssertEqual(run.state, .off, "nothing changes at once")
        XCTAssertFalse(run.isRunning)
        await run.pass(places: places)
        XCTAssertEqual(describer.calls.sorted(), ["One.jpg", "Three.jpg", "Two.jpg"], "the next pass starts clean and does all of it")
        guard case .finished = run.state else { return XCTFail("expected finished, got \(run.state)") }
    }
}
