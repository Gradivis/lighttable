//
//  EditPanelTests.swift
//  LightTableTests
//
//  S3a step 4: the editing panel's logic: the registry that keeps an original's edits while the loupe steps
//  (EditSessions), the panel's open, follow, step and close (LoupeEditor), the saving line and banner, the sections,
//  the wording, and the reworded action bar. The CLI is a fake (FakeEditBridge); the originals and sidecars are real
//  files in a unique temporary folder each. Nothing is deleted.
//

import Foundation
import LightTableKit
import XCTest

@MainActor
final class EditPanelTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
        Control(id: "color.vibrance", label: "Vibrance", section: "color", min: -100, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "centered"),
    ])
    private var exposure: Control { catalogue["light.exposure"]! }

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableEditPanelTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func original(_ name: String, sidecar: String? = LightCraftSidecarFixture.edited) throws -> URL {
        let raw = folder.appending(path: "\(name).CR3")
        try Data("fake raw".utf8).write(to: raw)
        if let sidecar { try Data(sidecar.utf8).write(to: folder.appending(path: "\(name).xmp")) }
        return raw
    }

    private func sidecar(_ name: String) -> URL { folder.appending(path: "\(name).xmp") }

    private func editor(_ sessions: EditSessions, _ bridge: FakeEditBridge, lightroomOK: Bool = true, catalogueLoads: Counter? = nil,
                        store: Store = Store()) -> LoupeEditor {
        let catalogue = self.catalogue
        return LoupeEditor(sessions: sessions, context: LoupeEditor.Context(
            catalogue: { try await sessions.catalogue(cli: "/fake/lightcraft-cli") { catalogueLoads?.count += 1; return catalogue } },
            environment: { _ in bridge.environment },
            confirmLightroom: { lightroomOK }), preference: store.preference)
    }

    final class Counter { var count = 0 }

    /// The panel's shown preference in memory (never the real defaults); `failing` makes every read and write throw.
    final class Store {
        struct Failure: Error {}
        var value: Any?
        var failing = false
        init(_ value: Any? = nil) { self.value = value }
        var preference: EditPanelPreference {
            EditPanelPreference(load: { [self] in if failing { throw Failure() }; return value },
                                save: { [self] in if failing { throw Failure() }; value = $0 })
        }
    }

    private func opened(_ sessions: EditSessions, _ raw: URL, _ bridge: FakeEditBridge) async throws -> EditSession {
        let opened = try await sessions.open(raw, catalogue: catalogue, environment: bridge.environment) { true }
        return try XCTUnwrap(opened)
    }

    // MARK: The registry

    func testTheSameOriginalGivesTheSameSessionWhileItIsKept() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge()
        let raw = try original("IMG_0001", sidecar: nil)
        let first = try await opened(sessions, raw, bridge)
        let again = try await opened(sessions, raw, bridge)
        XCTAssertTrue(first === again)
    }

    func testEditsThatCantBeSavedSurviveTheStepInMemoryAndComeBack() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge()
        let raw = try original("IMG_0001", sidecar: nil)
        let session = try await opened(sessions, raw, bridge)
        bridge.failure = "boom"
        session.edit { $0.set(exposure, to: 1) }
        let free = await sessions.leave(raw)
        XCTAssertTrue(free, "not saved is not a conflict: the step goes on")
        XCTAssertEqual(session.saving, .notSaved(.engineFailed("boom")))
        XCTAssertEqual(sessions.unsaved, 1, "the quit warning counts it")
        let back = try await opened(sessions, raw, bridge)
        XCTAssertTrue(back === session)
        XCTAssertEqual(back.edits.value(exposure), 1)
        XCTAssertFalse(fm.fileExists(atPath: sidecar("IMG_0001").path), "no sidecar is made without settings")
    }

    func testASavedSessionIsSavedThenLetGoWhenTheLoupeMovesOn() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge()
        let raw = try original("IMG_0001")
        let session = try await opened(sessions, raw, bridge)
        session.edit { $0.set(exposure, to: 0.5) }
        let free = await sessions.leave(raw)
        XCTAssertTrue(free)
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(SidecarReader.read(sidecar("IMG_0001"))?.lcSettings, FakeEditBridge.json(["light.exposure": 0.5]), "saved before the step")
        XCTAssertNil(sessions.session(for: raw), "let go")
        XCTAssertEqual(sessions.unsaved, 0)
    }

    func testASessionAPanelIsEditingIsSavedButNeverClosedUnderIt() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge()
        let raw = try original("IMG_0001")
        let session = try await opened(sessions, raw, bridge)
        sessions.attach(raw)
        session.edit { $0.set(exposure, to: 0.5) }
        _ = await sessions.leave(raw)
        XCTAssertEqual(session.saving, .saved)
        XCTAssertTrue(sessions.session(for: raw) === session, "still registered and open for the panel that is using it")
        sessions.detach(raw)
        _ = await sessions.leave(raw)
        XCTAssertNil(sessions.session(for: raw), "let go once no panel uses it")
    }

    /// A2: a drag cut off by the panel closing, the loupe following another original or the registry letting go never
    /// sends its end; the kept session comes back settled (not drafting), and a change with no gesture settles it too.
    func testADragCutOffNeverLeavesAKeptSessionDrafting() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge()
        let raw = try original("IMG_0001", sidecar: nil), other = try original("IMG_0002", sidecar: nil)
        let editor = editor(sessions, bridge)
        await editor.open(raw)
        let session = try XCTUnwrap(editor.session)
        bridge.failure = "boom"
        session.edit(gesture: exposure.id) { $0.set(exposure, to: 1) }
        XCTAssertTrue(session.interacting)
        await editor.close()
        XCTAssertFalse(session.interacting, "closing the panel ends the drag")
        XCTAssertTrue(sessions.session(for: raw) === session, "kept: its edits are only in memory")

        // A late slider value after the panel went: the session comes back settled all the same.
        session.edit(gesture: exposure.id) { $0.set(exposure, to: 1.2) }
        XCTAssertTrue(session.interacting)
        await editor.open(raw)
        XCTAssertTrue(editor.session === session)
        XCTAssertFalse(session.interacting, "a kept session comes back settled")

        session.edit(gesture: exposure.id) { $0.set(exposure, to: 1.4) }
        await editor.follow(other)
        XCTAssertFalse(session.interacting, "following another original ends the drag")

        session.edit(gesture: exposure.id) { $0.set(exposure, to: 1.6) }
        _ = await sessions.leave(raw)
        XCTAssertFalse(session.interacting, "the registry letting go ends the drag")

        session.edit(gesture: exposure.id) { $0.set(exposure, to: 1.8) }
        session.edit { $0.set(exposure, to: 2) }
        XCTAssertFalse(session.interacting, "a typed number or reset is complete in itself")
    }

    func testAConflictHoldsTheStepAndKeepsTheSession() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge()
        let raw = try original("IMG_0001")
        let session = try await opened(sessions, raw, bridge)
        try Data((LightCraftSidecarFixture.edited + "\n<!-- theirs -->").utf8).write(to: sidecar("IMG_0001"))
        session.edit { $0.set(exposure, to: 1) }
        let free = await sessions.leave(raw)
        XCTAssertFalse(free)
        XCTAssertTrue(sessions.session(for: raw) === session)
        XCTAssertNotNil(EditPanel.banner(session.saving))
    }

    func testQuittingSavesWhatItCanAndCountsTheRest() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge()
        let saved = try original("IMG_0001"), memoryOnly = try original("IMG_0002", sidecar: nil)
        let a = try await opened(sessions, saved, bridge)
        let b = try await opened(sessions, memoryOnly, bridge)
        a.edit { $0.set(exposure, to: 2) }
        b.edit { $0.set(exposure, to: 3) }
        XCTAssertEqual(sessions.unsaved, 2)
        // First sidecar: no sidecar is saved now, so the one that can't be is an original that went away.
        try fm.moveItem(at: memoryOnly, to: folder.appending(path: "away.CR3"))
        await sessions.flushAll()
        XCTAssertEqual(sessions.unsaved, 1)
        XCTAssertNil(sessions.session(for: saved))
        XCTAssertNotNil(sessions.session(for: memoryOnly))
        XCTAssertEqual(SidecarReader.read(sidecar("IMG_0001"))?.lcSettings, FakeEditBridge.json(["light.exposure": 2]))
    }

    func testTheControlListIsAskedOfTheCLIOnce() async throws {
        let sessions = EditSessions()
        var loads = 0
        for _ in 0..<3 { _ = try await sessions.catalogue(cli: "/fake/cli") { loads += 1; return catalogue } }
        XCTAssertEqual(loads, 1)
    }

    // MARK: The panel

    func testCropOpensExpandedEachTimeTheEditorOpens() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge()
        let one = try original("IMG_0001", sidecar: nil)
        let editor = editor(sessions, bridge)
        await editor.open(one)
        XCTAssertTrue(editor.expanded.contains("crop"))
        editor.expanded.remove("crop")
        editor.expanded.remove("basic")
        await editor.close()
        await editor.open(one)
        XCTAssertTrue(editor.expanded.contains("crop"), "collapsed last time, open again")
        XCTAssertFalse(editor.expanded.contains("basic"), "only Crop is forced open")
    }

    func testResetInThePanelGoesToTheDefaultAndUndoBringsTheOldValueBack() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge()
        let one = try original("IMG_0001", sidecar: nil)
        let editor = editor(sessions, bridge)
        await editor.open(one)
        let session = try XCTUnwrap(editor.session)
        session.edit { $0.set(exposure, to: 1) }
        session.edit { $0.resetToDefault(exposure) }
        XCTAssertEqual(session.edits.value(exposure), exposure.defaultValue)
        session.undo()
        XCTAssertEqual(session.edits.value(exposure), 1)
    }

    func testThePanelOpensOnTheOriginalAndFollowsTheLoupe() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge(), loads = Counter()
        let one = try original("IMG_0001", sidecar: nil), two = try original("IMG_0002")
        let editor = editor(sessions, bridge, catalogueLoads: loads)
        XCTAssertFalse(editor.isOpen)
        await editor.open(one)
        XCTAssertEqual(editor.phase, .editing)
        XCTAssertEqual(editor.expanded, ["basic", "crop", LightroomLayout.favouritesID],
                       "Basic open, as in Lightroom, and Crop (layout slice); Favourites open for when it first appears")
        XCTAssertTrue(editor.showsEdits, "no edits yet: still the engine's picture, so the first touch never changes the look")
        editor.session?.edit { $0.set(exposure, to: 1) }
        XCTAssertTrue(editor.showsEdits)
        // First sidecar: no sidecar is saved now, so these edits stay in memory because the engine fails.
        bridge.failure = "boom"
        let first = editor.session
        let free = await editor.step(from: one)
        XCTAssertTrue(free)
        await editor.follow(two)
        XCTAssertEqual(editor.original, two)
        XCTAssertFalse(editor.session === first)
        XCTAssertEqual(editor.session?.edits.isEmpty, true)
        await editor.follow(one)
        XCTAssertTrue(editor.session === first, "the memory-only edits came back with the photo")
        XCTAssertEqual(loads.count, 1)
    }

    func testOpeningTheEditorOnAnUneditedOriginalWritesNothingAndShowsTheEnginePicture() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge()
        let one = try original("IMG_0001", sidecar: nil)
        let editor = editor(sessions, bridge)
        XCTAssertFalse(editor.showsEdits, "panel closed: today's picture")
        await editor.open(one)
        XCTAssertTrue(editor.showsEdits)
        XCTAssertEqual(editor.session?.renderArguments, [], "the engine's own default settings")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sidecar("IMG_0001").path), "opened only: no sidecar")
        editor.session?.edit { $0.set(exposure, to: 0.07) }
        XCTAssertTrue(editor.showsEdits, "a first edit changes nothing about which picture is shown")
        await editor.close()
        XCTAssertFalse(editor.showsEdits, "panel closed again: today's picture")
    }

    func testFollowingToAnotherUneditedOriginalKeepsTheEnginePictureOnceItsSessionIsOpen() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge()
        let one = try original("IMG_0001", sidecar: nil), two = try original("IMG_0002", sidecar: nil)
        let editor = editor(sessions, bridge)
        await editor.open(one)
        await editor.follow(two)
        XCTAssertTrue(editor.showsEdits)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sidecar("IMG_0002").path))
    }

    func testAHeldStepOpensThePanelOnTheBanner() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge()
        let raw = try original("IMG_0001")
        let editor = editor(sessions, bridge)
        await editor.open(raw)
        try Data((LightCraftSidecarFixture.edited + "\n<!-- theirs -->").utf8).write(to: sidecar("IMG_0001"))
        editor.session?.edit { $0.set(exposure, to: 1) }
        await editor.close()
        XCTAssertFalse(editor.isOpen)
        XCTAssertNotNil(sessions.session(for: raw), "closing the panel keeps the edits in memory")
        let free = await editor.step(from: raw)
        XCTAssertFalse(free)
        XCTAssertTrue(editor.isOpen, "the banner is shown")
        XCTAssertEqual(editor.original, raw)
        XCTAssertEqual(editor.session?.stepHeld, true)
    }

    func testDecliningLightroomAndAnUnreachableOriginalOpenNothing() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge()
        let lightroom = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/">
        <crs:ProcessVersion>15.4</crs:ProcessVersion><crs:Exposure2012>+0.50</crs:Exposure2012></rdf:Description></rdf:RDF></x:xmpmeta>
        """
        let raw = try original("IMG_0001", sidecar: lightroom)
        let declining = editor(sessions, bridge, lightroomOK: false)
        await declining.open(raw)
        XCTAssertEqual(declining.phase, .declined)
        XCTAssertNil(declining.session)
        XCTAssertTrue(sessions.sessions.isEmpty)
        let gone = folder.appending(path: "IMG_9999.CR3")
        await declining.follow(gone)
        XCTAssertEqual(declining.phase, .failed(PreviewCache.offlineLine), "the existing offline wording")
    }

    func testClosingThePanelSavesFirst() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge()
        let raw = try original("IMG_0001")
        let editor = editor(sessions, bridge)
        await editor.open(raw)
        editor.session?.edit { $0.set(exposure, to: 0.7) }
        await editor.close()
        XCTAssertEqual(SidecarReader.read(sidecar("IMG_0001"))?.lcSettings, FakeEditBridge.json(["light.exposure": 0.7]))
        XCTAssertTrue(sessions.sessions.isEmpty)
        XCTAssertNil(editor.session)
    }

    // MARK: Shown or hidden, kept

    func testThePreferenceReadsWritesAndAFailingStoreMeansNotShown() {
        let store = Store()
        XCTAssertFalse(store.preference.shown, "nothing kept yet: not shown")
        store.preference.set(true)
        XCTAssertTrue(store.preference.shown)
        XCTAssertEqual(store.value as? Bool, true)
        store.preference.set(false)
        XCTAssertFalse(store.preference.shown)
        XCTAssertFalse(Store("yes").preference.shown, "a value of another type: not shown")
        let failing = Store(true)
        failing.failing = true
        XCTAssertFalse(failing.preference.shown, "a read that fails: not shown")
        failing.preference.set(false)
        XCTAssertEqual(failing.value as? Bool, true, "a write that fails changes nothing and does not throw")
        XCTAssertEqual(EditPanelPreference.key, "LightTable.editPanelShown")
    }

    func testTheButtonKeepsThePanelShownAcrossPhotosAndLoupesUntilItHidesIt() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge(), store = Store()
        let one = try original("IMG_0001"), two = try original("IMG_0002")
        let first = editor(sessions, bridge, store: store)
        await first.appear(one)
        XCTAssertFalse(first.isOpen, "not shown until asked")
        await first.toggle(one)
        XCTAssertTrue(first.isOpen)
        XCTAssertTrue(store.preference.shown)
        await first.follow(two)
        XCTAssertEqual(first.original, two, "it follows the loupe")
        // The loupe closes (Esc): the panel goes with it, the preference stays.
        await first.close()
        XCTAssertTrue(store.preference.shown)
        // The loupe opens again, on any photo: the panel comes with it straight away.
        let second = editor(sessions, bridge, store: store)
        await second.appear(one)
        XCTAssertTrue(second.isOpen)
        XCTAssertEqual(second.original, one)
        XCTAssertEqual(second.phase, .editing)
        await second.toggle(one)
        XCTAssertFalse(second.isOpen)
        XCTAssertFalse(store.preference.shown, "only the button or E hides it")
        let third = editor(sessions, bridge, store: store)
        await third.appear(two)
        XCTAssertFalse(third.isOpen)
    }

    func testAHeldStepShowsThePanelWithoutChangingThePreference() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge(), store = Store()
        let raw = try original("IMG_0001")
        let editor = editor(sessions, bridge, store: store)
        await editor.open(raw)
        try Data((LightCraftSidecarFixture.edited + "\n<!-- theirs -->").utf8).write(to: sidecar("IMG_0001"))
        editor.session?.edit { $0.set(exposure, to: 1) }
        await editor.close()
        _ = await editor.step(from: raw)
        XCTAssertTrue(editor.isOpen, "the banner is shown")
        XCTAssertFalse(store.preference.shown, "a conflict is not the button")
    }

    // MARK: Lines and banner

    func testTheSavingLine() {
        XCTAssertEqual(EditPanel.line(.saved), .init(text: "Saved", tone: .quiet))
        XCTAssertEqual(EditPanel.line(.pending).text, "Saving")
        XCTAssertEqual(EditPanel.line(.saving).text, "Saving")
        XCTAssertEqual(EditPanel.line(.notSaved(.originalUnreachable)).text, "Not saved: RAW Workbench is not connected")
        XCTAssertEqual(EditPanel.line(.notSaved(.engineFailed("boom"))).text, "Not saved: boom")
        XCTAssertEqual(EditPanel.line(.conflict(.changedElsewhere)).tone, .warning)
    }

    func testTheSavingLineSaysWhatKeepMineDidWithTheirMasks() {
        func text(_ kept: Int, _ replaced: Int, _ saving: EditSession.Saving = .saved, deleted: Int = 0) -> String {
            EditPanel.line(saving, masks: MaskMerge(kept: kept, replaced: replaced, deleted: deleted)).text
        }
        XCTAssertEqual(text(0, 0), "Saved")
        XCTAssertEqual(text(1, 0), "Saved. Their new mask was kept.")
        XCTAssertEqual(text(2, 0), "Saved. Their 2 new masks were kept.")
        XCTAssertEqual(text(0, 1), "Saved. Your mask replaced theirs.")
        XCTAssertEqual(text(0, 2), "Saved. Your 2 masks replaced theirs.")
        XCTAssertEqual(text(2, 1), "Saved. Their masks: 2 kept, 1 replaced.")
        XCTAssertEqual(text(0, 0, deleted: 1), "Saved. Your deleted mask stays deleted.", "nothing of mine replaced it")
        XCTAssertEqual(text(0, 0, deleted: 2), "Saved. The 2 you deleted stay deleted.")
        XCTAssertEqual(text(2, 0, deleted: 1), "Saved. Masks: 2 kept, 1 deleted.")
        XCTAssertEqual(text(0, 1, deleted: 1), "Saved. Masks: 1 replaced, 1 deleted.")
        XCTAssertEqual(text(2, 1, deleted: 1), "Saved. 2 kept, 1 replaced, 1 deleted.")
        XCTAssertEqual(text(2, 1, .saving), "Saving", "only once it is saved")
        XCTAssertEqual(text(2, 1, .notSaved(.originalUnreachable)), EditWords.notSavedUnreachable)
        for (kept, replaced, deleted) in [(12, 0, 0), (0, 12, 0), (12, 12, 0), (0, 0, 1), (0, 0, 12), (12, 0, 12), (0, 12, 12), (12, 12, 12)] {
            let line = text(kept, replaced, deleted: deleted)
            let width = (line as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width
            XCTAssertLessThan(width, 220, "fits the line beside its icon: \(line)")
        }
    }

    func testOnlyAConflictShowsTheBannerAndItSaysKeepMineWritesOverLightroom() {
        for state: EditSession.Saving in [.saved, .pending, .saving, .notSaved(.originalUnreachable)] {
            XCTAssertNil(EditPanel.banner(state), "\(state)")
        }
        for conflict: EditSession.Conflict in [.changedElsewhere, .unreadable, .notXMP, .other("x")] {
            let banner = EditPanel.banner(.conflict(conflict))
            XCTAssertNotNil(banner)
            XCTAssertTrue(banner?.note.contains("Lightroom") == true)
            XCTAssertTrue(banner?.note.contains(EditWords.keepMine) == true)
        }
    }

    // MARK: Sections and wording

    func testThePanelsOpenToBeginWithAreLightroomPanels() {
        XCTAssertTrue(EditPanel.openByDefault.isSubset(of: Set(LightroomLayout.table.map(\.id))))
    }

    func testThePresetsBoxHasOneFixedHeightWithRoomForItsList() {
        XCTAssertEqual(EditPanel.presetsHeight(panel: 1000), EditPanel.presetsBoxHeight)
        XCTAssertEqual(EditPanel.presetsHeight(panel: 200), EditPanel.presetsBoxHeight)
        XCTAssertGreaterThanOrEqual(EditPanel.presetsBoxHeight, 16 + 6 + EditPanel.presetListHeight + 40 + 22 + 16 + 16, "title, list, Amount row, folder link, note, padding: all in view without scrolling")
    }

    func testTheWordsKeepTheVocabulary() {
        let words = EditWords.all + LightroomLayout.words + [OriginalLoupeModel.help]
        for text in words {
            for banned in ["project", "shoot", "session", "import", "catalog", "draft", "—"] { XCTAssertFalse(text.lowercased().contains(banned), "\(text): \(banned)") }
        }
    }

    func testARenderBecomesAnImageOfItsSize() throws {
        let pixels = Data([255, 0, 0, 255, 0, 255, 0, 255])
        let image = try XCTUnwrap(EditPanel.image(RenderedImage(width: 2, height: 1, stride: 8, rgba: pixels, requestID: 1)))
        XCTAssertEqual(image.width, 2)
        XCTAssertEqual(image.height, 1)
        XCTAssertNil(EditPanel.image(RenderedImage(width: 2, height: 2, stride: 8, rgba: pixels, requestID: 1)), "short data")
    }

    func testTheControlListComesFromTheCLI() async throws {
        let json = #"[{"id":"light.exposure","label":"Exposure","section":"light","min":-5,"max":5,"default":0,"step":0.01,"decimals":2,"track":{"kind":"centered"},"value":0}]"#
        let bridge = EditCLIBridge(cli: "/fake/lightcraft-cli") { _, arguments in
            arguments == ["controls", "--json"] ? ConnectionTest.Output(status: 0, stdout: json) : ConnectionTest.Output(status: 2)
        }
        let list = try await bridge.catalogue()
        XCTAssertEqual(list.controls.map(\.id), ["light.exposure"])
        let failing = EditCLIBridge(cli: "/fake") { _, _ in ConnectionTest.Output(status: 1, stderr: "no such command") }
        do { _ = try await failing.catalogue(); XCTFail("failed") } catch let error as RenderEngineError {
            XCTAssertEqual(error, .other("no such command"))
        }
    }

    // MARK: The action bar's words

    func testTheActionBarSaysWhatItsButtonsActOn() {
        XCTAssertEqual(CheckedSet.summary(count: 0, hidden: 0), "No photo highlighted")
        XCTAssertEqual(CheckedSet.summary(count: 0, hidden: 0, highlighted: true), "The highlighted photo")
        XCTAssertEqual(CheckedSet.summary(count: 2, hidden: 0, highlighted: true), "2 checked")
        XCTAssertEqual(CheckedAction.pick.help(count: 1, side: .originals, checked: false), "Select the highlighted original for editing (P), raising any under 3 stars to 3 stars")
        XCTAssertEqual(CheckedAction.unpick.help(count: 1, side: .finals, checked: false), "Take the highlighted final out of the selection as final (U)")
        XCTAssertTrue(CheckedAction.pick.help(count: 3, side: .originals, checked: true).contains("3 checked originals"))
    }
}
