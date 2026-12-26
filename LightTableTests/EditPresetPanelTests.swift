//
//  EditPresetPanelTests.swift
//  LightTableTests
//
//  Presets slice: the Presets group's logic (EditPresetPanel): its note line, the picker's groups, the Amount clamp, and
//  its asks to a session with a fake CLI: choosing applies nothing, a drag is one undo step, Apply is its own step,
//  a failure says why once, and closing the panel forgets the choice.
//

import Foundation
import LightTableKit
import XCTest

@MainActor
final class EditPresetPanelTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
        Control(id: "light.contrast", label: "Contrast", section: "light", min: -100, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "centered"),
    ])
    private let warm = EditPreset(id: "warm", name: "Warm", group: "Color", file: URL(fileURLWithPath: "/presets/a.lcpreset"))
    private let cool = EditPreset(id: "cool", name: "Cool", group: "Color", file: URL(fileURLWithPath: "/presets/a.lcpreset"))
    private let bad = EditPreset(id: "bad", name: "Bad", group: "Mono", file: URL(fileURLWithPath: "/presets/b.lcpreset"))

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTablePresetPanelTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    final class Asks: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [Int] = []
        func record(_ amount: Int) { lock.withLock { list.append(amount) } }
        var all: [Int] { lock.withLock { list } }
    }

    /// A fake CLI that takes a moment: exposure 0.5 and contrast 20 at 100 percent, scaled by the amount; "bad" fails.
    private func session(asks: Asks = Asks()) async throws -> EditSession {
        let raw = folder.appending(path: "IMG_0001.CR3")
        try Data("fake raw".utf8).write(to: raw)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: folder.appending(path: "IMG_0001.xmp"))
        var environment = FakeEditBridge().environment
        environment.preset = { _, edits, _, id, amount in
            let overrides = edits.overrides
            asks.record(amount)
            try await Task.sleep(for: .milliseconds(20))
            if id == "bad" { throw RenderEngineError.other("the preset names no known control") }
            var values = overrides
            if id == "cool" { values["light.exposure"] = -0.5 * Double(amount) / 100; return .init(controls: values) }
            values["light.exposure"] = 0.5 * Double(amount) / 100
            values["light.contrast"] = 20 * Double(amount) / 100
            return .init(controls: values)
        }
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: environment) { true }
        return try XCTUnwrap(opened)
    }

    // MARK: Pure parts

    func testTheNoteLineForEachState() {
        XCTAssertNil(EditPresetPanel.note(listing: nil, failure: nil), "nothing to say before the first read")
        XCTAssertNil(EditPresetPanel.note(listing: EditPresetListing(presets: [warm]), failure: nil))
        XCTAssertEqual(EditPresetPanel.note(listing: EditPresetListing(), failure: nil),
                       EditPresetPanel.Note(text: "No presets yet. Add .lcpreset files to the presets folder.", help: nil, warning: false))
        let problems = EditPresetListing(presets: [warm], problems: [.init(file: "b.lcpreset", reason: "not JSON"),
                                                                 .init(file: "c.lcpreset", reason: "holds no presets"),
                                                                 .init(file: "c.lcpreset", reason: "item 2 has no id")])
        XCTAssertEqual(EditPresetPanel.note(listing: problems, failure: nil),
                       EditPresetPanel.Note(text: EditWords.presetProblems(2), help: "b.lcpreset: not JSON", warning: true), "files counted once, the first problem as the tooltip")
        XCTAssertEqual(EditWords.presetProblems(1), "1 preset file has a problem")
        XCTAssertEqual(EditPresetPanel.note(listing: problems, failure: "boom")?.text, "boom", "a failed apply comes first")
    }

    func testThePickerGroupsThePresetsInTheListingsOrder() {
        XCTAssertEqual(EditPresetPanel.groups([cool, warm, bad]).map(\.name), ["Color", "Mono"])
        XCTAssertEqual(EditPresetPanel.groups([cool, warm, bad]).first?.presets, [cool, warm])
        XCTAssertEqual(EditPresetPanel.groups([]), [])
    }

    func testTheAmountIsHeldToZeroTo200() {
        XCTAssertEqual(EditPresetPanel.clamp(-20), 0)
        XCTAssertEqual(EditPresetPanel.clamp(250), 200)
        XCTAssertEqual(EditPresetPanel.clamp(49.6), 50)
        XCTAssertEqual(EditPresetPanel.clamp(.nan), 100)
        XCTAssertEqual(EditPresetPanel.amountControl.text(Double(EditPresetPanel.defaultAmount)), "100")
    }

    func testTheListingIsReadOnRefreshAndAChoiceThatIsGoneIsDropped() async {
        let box = ListingBox(EditPresetListing(presets: [warm, cool]))
        let panel = EditPresetPanel(list: { box.value })
        XCTAssertNil(panel.listing)
        await panel.refresh()
        XCTAssertEqual(panel.listing?.presets, [warm, cool])
        panel.choose(cool)
        box.value = EditPresetListing(presets: [warm])
        await panel.refresh()
        XCTAssertNil(panel.chosen)
    }

    final class ListingBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: EditPresetListing
        init(_ listing: EditPresetListing) { stored = listing }
        var value: EditPresetListing {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    // MARK: Asking the session

    func testChoosingAppliesNothingAndApplyNeedsAChoice() async throws {
        let asks = Asks()
        let session = try await session(asks: asks)
        let panel = EditPresetPanel(list: { EditPresetListing() })
        panel.apply(session: session)
        panel.choose(warm)
        await panel.settle()
        XCTAssertEqual(asks.all, [])
        XCTAssertEqual(session.edits.overrides, [:])
        XCTAssertTrue(panel.canAdjust(session))
        XCTAssertFalse(panel.canAdjust(nil))
    }

    func testTheAmountAfterAClickRescalesThatPresetAsOneReplacedStep() async throws {
        let session = try await session()
        let panel = EditPresetPanel(list: { EditPresetListing() })
        panel.click(warm, session: session)
        await panel.settle()
        XCTAssertEqual(panel.chosen, warm, "the clicked preset stays chosen")
        XCTAssertEqual(session.edits.overrides["light.contrast"], 20)
        for amount in [30, 60, 50] { panel.setAmount(Double(amount), dragging: true, session: session) }
        panel.endDrag(session: session)
        await panel.settle()
        XCTAssertEqual(session.edits.overrides["light.contrast"], 10, "re-scaled from the edits before the preset, never stacked")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.edits.overrides["light.contrast"], 20, "the whole drag was one step, replacing nothing but itself")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.edits.overrides, [:])
        XCTAssertFalse(session.canUndo)
    }

    // MARK: The applied mark (session only)

    func testNoMarkWhenNothingWasApplied() async throws {
        let session = try await session()
        let panel = EditPresetPanel(list: { EditPresetListing() })
        XCTAssertNil(panel.appliedMark(in: session))
        panel.choose(warm)
        XCTAssertNil(panel.appliedMark(in: session), "choosing applies nothing, so nothing is marked")
        XCTAssertNil(panel.appliedMark(in: nil))
    }

    func testTheMarkShowsAfterApplyAndGoesWithAFurtherEdit() async throws {
        let session = try await session()
        let panel = EditPresetPanel(list: { EditPresetListing() })
        panel.click(warm, session: session)
        await panel.settle()
        XCTAssertEqual(panel.appliedMark(in: session), EditPresetPanel.AppliedMark(presetID: "warm", amount: 100))
        XCTAssertNil(panel.appliedMark(in: session)?.amountText, "the full preset shows no Amount")
        let exposure = try XCTUnwrap(catalogue["light.exposure"])
        session.edit { $0.set(exposure, to: 1.5) }
        XCTAssertNil(panel.appliedMark(in: session))
    }

    func testTheMarkGoesWithUndoAndStaysGoneAfterRedo() async throws {
        let session = try await session()
        let panel = EditPresetPanel(list: { EditPresetListing() })
        panel.click(warm, session: session)
        await panel.settle()
        XCTAssertTrue(session.undo())
        XCTAssertNil(panel.appliedMark(in: session))
        XCTAssertTrue(session.redo())
        XCTAssertNil(panel.appliedMark(in: session), "session only: a redo is a new revision, not a recorded apply")
    }

    func testTheMarkFollowsTheAmount() async throws {
        let session = try await session()
        let panel = EditPresetPanel(list: { EditPresetListing() })
        panel.click(warm, session: session)
        await panel.settle()
        for amount in [30, 60] { panel.setAmount(Double(amount), dragging: true, session: session) }
        panel.endDrag(session: session)
        await panel.settle()
        XCTAssertEqual(panel.appliedMark(in: session), EditPresetPanel.AppliedMark(presetID: "warm", amount: 60))
        XCTAssertEqual(panel.appliedMark(in: session)?.amountText, "60%")
        panel.setAmount(140, dragging: false, session: session)
        await panel.settle()
        XCTAssertEqual(panel.appliedMark(in: session)?.amount, 140)
    }

    func testTheMarkGoesWhenThePanelLeavesThePhotoOrAnotherPhotoOpens() async throws {
        let first = try await session()
        let panel = EditPresetPanel(list: { EditPresetListing() })
        panel.click(warm, session: first)
        await panel.settle()
        let other = try await session()
        XCTAssertNil(panel.appliedMark(in: other), "another session, another photo")
        XCTAssertNotNil(panel.appliedMark(in: first))
        panel.leave(first, closing: false)
        XCTAssertNil(panel.appliedMark(in: first), "reopening the photo starts without a mark")
    }

    // MARK: The Last Preset line (P0-FIX): named only once the apply has landed

    func testAClickNamesTheLastPresetOnlyOnceItsApplyHasLanded() async throws {
        let session = try await session()
        let panel = EditPresetPanel(list: { EditPresetListing() })
        var label: String? = "Before"
        panel.click(warm, session: session) { label = $0 }
        XCTAssertEqual(label, "Before", "not named on the click")
        XCTAssertEqual(panel.applying, "Warm")
        XCTAssertEqual(EditWords.lastPresetNote(label, applying: panel.applying != nil), "Applying…")
        await panel.settle()
        XCTAssertEqual(label, "Warm", "named once it landed")
        XCTAssertNil(panel.applying)
        XCTAssertEqual(EditWords.lastPresetNote(label, applying: panel.applying != nil), "Last Preset: Warm")
    }

    func testAnApplyThatFailsInTheEngineLeavesTheLastPresetAsItWas() async throws {
        let session = try await session()
        let panel = EditPresetPanel(list: { EditPresetListing() })
        var label: String? = "Before"
        panel.click(bad, session: session) { label = $0 }
        await panel.settle()
        XCTAssertEqual(label, "Before")
        XCTAssertNil(panel.applying, "the Applying line goes")
        XCTAssertNotNil(panel.failure)
    }

    func testAnApplyOnAClosedPhotoLeavesTheLastPresetAsItWas() async throws {
        let session = try await session()
        let panel = EditPresetPanel(list: { EditPresetListing() })
        var label: String? = "Before"
        panel.click(warm, session: session) { label = $0 }
        session.abandon()
        await panel.settle()
        XCTAssertEqual(label, "Before", "the answer came back to a closed photo: not landed")
        XCTAssertNil(panel.applying)
        XCTAssertEqual(panel.failure, PresetDropWords.note("Warm", PresetDropWords.closed), "never silent: said on the note line")
        XCTAssertEqual(session.edits.overrides, [:])
    }

    func testAClickReplacedByANewerClickBeforeItRanNeverNamesIt() async throws {
        let asks = Asks()
        let session = try await session(asks: asks)
        let panel = EditPresetPanel(list: { EditPresetListing() })
        var named: [String] = []
        panel.click(warm, session: session) { named.append($0) }
        panel.click(cool, session: session) { named.append($0) }
        XCTAssertEqual(panel.applying, "Cool")
        await panel.settle()
        XCTAssertEqual(named, ["Cool"], "only the click that landed")
        XCTAssertEqual(asks.all.count, 1)
        XCTAssertNil(panel.applying)
    }

    func testTheMarkDecisionIsPure() {
        let id = ObjectIdentifier(EditPresetPanel.self)
        let applied = EditPresetPanel.Applied(mark: .init(presetID: "warm", amount: 50), session: id, revision: 3)
        XCTAssertEqual(EditPresetPanel.appliedMark(applied, session: id, revision: 3)?.presetID, "warm")
        XCTAssertNil(EditPresetPanel.appliedMark(applied, session: id, revision: 4))
        XCTAssertNil(EditPresetPanel.appliedMark(applied, session: ObjectIdentifier(EditSession.self), revision: 3))
        XCTAssertNil(EditPresetPanel.appliedMark(nil, session: id, revision: 3))
    }

    func testADragOfTheAmountIsOneUndoStepAndAsksOneAtATime() async throws {
        let asks = Asks()
        let session = try await session(asks: asks)
        let panel = EditPresetPanel(list: { EditPresetListing() })
        panel.choose(warm)
        for amount in stride(from: 10, through: 100, by: 10) { panel.setAmount(Double(amount), dragging: true, session: session) }
        panel.endDrag(session: session)
        await panel.settle()
        XCTAssertEqual(asks.all.last, 100)
        XCTAssertLessThan(asks.all.count, 10, "ticks wait behind the ask in flight; only the newest is asked")
        XCTAssertEqual(session.edits.overrides["light.contrast"], 20)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.edits.overrides, [:], "the whole drag was one step")
        XCTAssertFalse(session.canUndo)
    }

    func testTheGestureEndsOnlyOnceTheLastAnswerHasLanded() async throws {
        let session = try await session()
        let panel = EditPresetPanel(list: { EditPresetListing() })
        panel.choose(warm)
        panel.setAmount(50, dragging: true, session: session)
        await panel.settle()
        panel.setAmount(100, dragging: true, session: session)
        panel.endDrag(session: session)
        await panel.settle()
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.edits.overrides, [:], "a let-go while the answer was out still makes one step")
    }

    func testApplyIsItsOwnStepAndATypedAmountEndsItsStep() async throws {
        let session = try await session()
        let panel = EditPresetPanel(list: { EditPresetListing() })
        panel.choose(warm)
        panel.setAmount(50, dragging: false, session: session)
        await panel.settle()
        XCTAssertEqual(session.edits.overrides["light.contrast"], 10)
        panel.choose(cool)
        panel.apply(session: session)
        await panel.settle()
        XCTAssertEqual(session.edits.overrides["light.exposure"], -0.25)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.edits.overrides["light.exposure"], 0.25, "Apply was a step of its own")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.edits.overrides, [:])
    }

    func testAFailedApplySaysWhyOnceAndAChoiceClearsIt() async throws {
        let session = try await session()
        let panel = EditPresetPanel(list: { EditPresetListing() })
        panel.choose(bad)
        panel.apply(session: session)
        await panel.settle()
        XCTAssertEqual(panel.note?.text, "the preset names no known control")
        XCTAssertEqual(session.edits.overrides, [:])
        panel.choose(warm)
        XCTAssertNil(panel.failure)
        panel.choose(bad)
        panel.apply(session: session)
        await panel.settle()
        XCTAssertNotNil(panel.failure)
        panel.apply(session: session)
        await panel.settle()
        XCTAssertNotNil(panel.failure, "the same failure again")
    }

    func testALateFailureForAPhotoThePanelLeftSaysNothingAndClosingForgetsTheChoice() async throws {
        let session = try await session()
        let panel = EditPresetPanel(list: { EditPresetListing() })
        panel.choose(bad)
        panel.setAmount(150, dragging: false, session: session)
        for _ in 0..<5 { await Task.yield() }
        panel.leave(session, closing: false)
        await panel.settle()
        XCTAssertNil(panel.failure)
        XCTAssertEqual(panel.chosen, bad, "stepping keeps the choice")
        XCTAssertEqual(panel.amount, 150)
        panel.leave(nil, closing: true)
        XCTAssertNil(panel.chosen)
        XCTAssertEqual(panel.amount, 100)
    }

    // MARK: PN1 names without the family in front

    private func preset(_ name: String, _ group: String) -> EditPreset {
        EditPreset(id: name, name: name, group: group, file: URL(fileURLWithPath: "/presets/m.lcpreset"))
    }

    func testAListedNameDropsItsFamilyInFront() {
        XCTAssertEqual(EditPresetPanel.shownName(preset("Meadow - Blue Dusk", "Meadow")), "Blue Dusk")
        XCTAssertEqual(EditPresetPanel.shownName(preset("Fernhill - Mea (Cooler Film)", "Fernhill")), "Mea (Cooler Film)")
        XCTAssertEqual(EditPresetPanel.shownName(preset("meadow: Cool", "Meadow")), "Cool", "any case, a colon too")
        XCTAssertEqual(EditPresetPanel.shownName(preset("Meadow – Deep", "Meadow")), "Deep", "an en dash too")
        XCTAssertEqual(EditPresetPanel.shownName(preset("Meadow-Matte", "Meadow")), "Matte")
    }

    func testANameWithoutItsFamilyInFrontStaysWhole() {
        XCTAssertEqual(EditPresetPanel.shownName(preset("Adobe Monochrome", "Profiles")), "Adobe Monochrome")
        XCTAssertEqual(EditPresetPanel.shownName(preset("Meadowville - Dusk", "Meadow")), "Meadowville - Dusk", "a longer word is not the family")
        XCTAssertEqual(EditPresetPanel.shownName(preset("Meadow Cool", "Meadow")), "Meadow Cool", "no separator, no cut")
        XCTAssertEqual(EditPresetPanel.shownName(preset("Meadow - ", "Meadow")), "Meadow - ", "nothing left: the whole name")
        XCTAssertEqual(EditPresetPanel.shownName(preset("Warm", "")), "Warm")
    }

    func testTheShownNameNeverChangesTheStoredOne() {
        let meadow = preset("Meadow - Cool", "Meadow")
        let groups = EditPresetPanel.groups([meadow])
        XCTAssertEqual(groups.first?.name, "Meadow", "the family stays the heading")
        XCTAssertEqual(groups.first?.presets.first?.name, "Meadow - Cool")
        XCTAssertEqual(groups.first?.presets.first?.id, "Meadow - Cool")
    }

    // MARK: FB2 rename

    private func renamePanel() throws -> EditPresetPanel {
        let pack = #"{"format":"lightcraft.preset","version":1,"presets":[{"id":"m-cool","name":"Meadow - Cool","group":"Meadow","settings":{}},{"id":"m-warm","name":"Meadow - Warm","group":"Meadow","settings":{}}]}"#
        try Data(pack.utf8).write(to: folder.appending(path: "Meadow.lcpreset"))
        try Data(#"{"id":"f1","name":"Film","group":"Fernhill","settings":{}}"#.utf8).write(to: folder.appending(path: "film.lcpreset"))
        let folder = self.folder!
        return EditPresetPanel(list: { EditPresetLibrary.read(folder: folder) })
    }

    func testRenamingThePresetInUseKeepsItChosenById() async throws {
        let panel = try renamePanel()
        await panel.refresh()
        panel.choose(try XCTUnwrap(panel.listing?.presets.first { $0.id == "m-cool" }))
        let renamed = await panel.rename(.preset(panel.chosen!), to: "Meadow - Ice")
        XCTAssertTrue(renamed)
        XCTAssertEqual(panel.chosen?.id, "m-cool")
        XCTAssertEqual(panel.chosen?.name, "Meadow - Ice")
        XCTAssertEqual(panel.listing?.presets.count, 3)
        XCTAssertNil(panel.note)
    }

    func testRenamingAFamilyMovesTheOpenTabAndTheFoldedHeading() async throws {
        let panel = try renamePanel()
        await panel.refresh()
        panel.category = "Meadow"
        panel.toggleFamily("Meadow")
        let renamed = await panel.rename(.family("Meadow"), to: "Mead")
        XCTAssertTrue(renamed)
        XCTAssertEqual(panel.category, "Mead")
        XCTAssertEqual(panel.collapsedFamilies, ["Mead"])
        XCTAssertEqual(panel.categories, ["Fernhill", "Mead"])
    }

    func testATakenNameRenamesNothingAndSaysWhy() async throws {
        let panel = try renamePanel()
        await panel.refresh()
        let before = try Data(contentsOf: folder.appending(path: "Meadow.lcpreset"))
        let renamed = await panel.rename(.family("Meadow"), to: "fernhill")
        XCTAssertFalse(renamed)
        XCTAssertEqual(panel.note?.text, RenamePresetWords.failure(EditPresetRename.Failure.nameTaken("fernhill")))
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: "Meadow.lcpreset")), before)
    }
}
