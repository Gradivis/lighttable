//
//  FavouriteToolsTests.swift
//  LightTableTests
//
//  Favourite tools: stable keys for every group and panel, the list kept in the app's own settings
//  (stale keys ignored on read and kept on write), star toggles, reorder, and the Favourites panel built from the same
//  groups as the home panels, so its sliders, Reset and undo are the home ones.
//

import Foundation
import LightTableKit
import XCTest

@MainActor
final class FavouriteToolsTests: XCTestCase {
    private func fixture() throws -> ControlCatalogue {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "LightTableKit/Tests/LightTableKitTests/Fixtures/controls-0.22.0.json")
        return try ControlCatalogue.decode(Data(contentsOf: url))
    }

    private func panels() throws -> [LightroomLayout.Panel] { LightroomLayout.panels(for: try fixture()) }

    final class Memory {
        var value: Any?
        var backup: Any?
        var failing = false
        struct Failure: Error {}
        init(_ value: Any? = nil) { self.value = value }
        var store: FavouritesStore {
            FavouritesStore(load: { [self] in if failing { throw Failure() }; return value },
                            save: { [self] in if failing { throw Failure() }; value = $0 },
                            keepUnreadable: { [self] in if backup == nil { backup = $0 } })
        }
    }

    private func makeEditor(_ memory: Memory) -> LoupeEditor {
        LoupeEditor(sessions: EditSessions(), context: LoupeEditor.Context(
            catalogue: { throw CancellationError() }, environment: { _ in fatalError("not opened") }, confirmLightroom: { true }),
                    preference: EditPanelPreference(load: { false }, save: { _ in }), favouritesStore: memory.store)
    }

    // MARK: Keys

    func testEveryGroupHasAStableUniqueKeyPinnedHere() {
        let keys = LightroomLayout.table.flatMap { $0.groups.map(\.key) }
        XCTAssertEqual(keys.count, Set(keys).count, "no two groups share a key")
        XCTAssertEqual(keys, [
            "crop/straighten",
            "basic/tone", "basic/white-balance", "basic/presence", "basic/denoise",
            "detail/sharpening", "detail/noise-reduction", "detail/grain",
            "toneCurve/region", "toneCurve/split-points", "toneCurve/group2-curve.refineSaturation",
            "colorMixer/hue", "colorMixer/saturation", "colorMixer/luminance", "colorMixer/b-w-mix",
            "colorGrading/shadows", "colorGrading/midtones", "colorGrading/highlights", "colorGrading/global",
            "colorGrading/group4-grading.blending",
            "lensCorrections/profile", "lensCorrections/chromatic-aberration", "lensCorrections/distortion", "lensCorrections/ai-defringe",
            "lensCorrections/defringe", "lensCorrections/lens-vignetting",
            "lensBlur/group0-lensBlur.amount",
            "transform/group0-geometry.vertical",
            "effects/post-crop-vignetting",
            "calibration/shadows", "calibration/red-primary", "calibration/green-primary", "calibration/blue-primary",
        ], "reordering or renaming the table changes a key, on purpose noticed here")
    }

    func testKeysSurviveFilteringAndOtherHasOne() throws {
        let small = ControlCatalogue([Control(id: "wb.tint", label: "Tint", section: "color", min: 0, max: 1, defaultValue: 0, step: 0.1, decimals: 1, track: "plain"),
                                      Control(id: "mystery", label: "m", section: "x", min: 0, max: 1, defaultValue: 0, step: 0.1, decimals: 1, track: "plain")])
        let panels = LightroomLayout.panels(for: small)
        XCTAssertEqual(panels.flatMap { $0.groups.map(\.key) }, ["basic/white-balance", "other/all"])
    }

    // MARK: Storage

    func testTheListRoundTripsAndStaleKeysAreKeptOnWrite() throws {
        let memory = Memory()
        XCTAssertEqual(memory.store.favourites.keys, [], "nothing stored: no favourites")
        var favourites = Favourites(keys: ["basic/tone", "gone/old-group"])
        favourites.toggle("detail/grain")
        memory.store.write(favourites)
        XCTAssertEqual(memory.value as? String, #"["basic/tone","gone/old-group","detail/grain"]"#)
        let again = memory.store.favourites
        XCTAssertEqual(again.keys, ["basic/tone", "gone/old-group", "detail/grain"], "the unknown key stays")
        let shown = try XCTUnwrap(LightroomLayout.favouritesPanel(keys: again.keys, in: try panels()))
        XCTAssertEqual(shown.groups.map(\.key), ["basic/tone", "detail/grain"], "and is ignored when drawing")
        var taken = again
        taken.toggle("basic/tone")
        XCTAssertEqual(taken.keys, ["gone/old-group", "detail/grain"], "removing one leaves the stale key alone")
    }

    func testUnreadableStoresMeanNoFavouritesAndNeverThrow() {
        XCTAssertEqual(Memory("not json").store.favourites.keys, [])
        XCTAssertEqual(Memory(42).store.favourites.keys, [])
        let failing = Memory()
        failing.failing = true
        XCTAssertEqual(failing.store.favourites.keys, [])
        failing.store.write(Favourites(keys: ["basic/tone"]))
        XCTAssertEqual(FavouritesStore.key, "LightTable.favouriteTools")
    }

    func testAnUnreadableStoredValueIsKeptInABackupBeforeTheFirstStarReplacesIt() {
        let newer = Memory(#"{"version":2,"keys":["basic/tone"]}"#)
        XCTAssertEqual(newer.store.favourites.keys, [], "read as none")
        newer.store.write(Favourites(keys: ["detail/grain"]))
        XCTAssertEqual(newer.backup as? String, #"{"version":2,"keys":["basic/tone"]}"#, "the other shape is kept")
        XCTAssertEqual(newer.store.favourites.keys, ["detail/grain"])
        newer.value = "also not a list"
        newer.store.write(Favourites(keys: []))
        XCTAssertEqual(newer.backup as? String, #"{"version":2,"keys":["basic/tone"]}"#, "an earlier backup is never overwritten")
        let fine = Memory(#"["basic/tone"]"#)
        fine.store.write(Favourites(keys: ["hdr/hdr"]))
        XCTAssertNil(fine.backup, "a readable list needs no backup")
    }

    func testTheFavouritesCopyOfASliderHasItsOwnTypingID() {
        XCTAssertNil(LightroomLayout.typingID("light.exposure", panel: "basic", inFavourites: false))
        XCTAssertEqual(LightroomLayout.typingID("light.exposure", panel: LightroomLayout.favouritesID, inFavourites: true), "favourites/light.exposure")
    }

    // MARK: Stars, whole panels, order

    func testStarringAGroupAddsAndRemovesIt() {
        var favourites = Favourites()
        favourites.toggle("basic/tone")
        XCTAssertTrue(favourites.isStarred("basic/tone"))
        favourites.toggle("basic/tone")
        XCTAssertEqual(favourites.keys, [])
    }

    func testStarringAWholePanelAddsItsGroupsInOrderAndAgainRemovesThem() throws {
        let basic = try XCTUnwrap(try panels().first { $0.id == "basic" })
        var favourites = Favourites(keys: ["detail/grain", "basic/presence"])
        XCTAssertFalse(favourites.isStarred(basic), "only part of it is starred")
        favourites.toggle(basic)
        XCTAssertEqual(favourites.keys, ["detail/grain", "basic/presence", "basic/tone", "basic/white-balance",
                                         "basic/denoise"], "the missing groups follow, in the panel's order")
        XCTAssertTrue(favourites.isStarred(basic))
        favourites.toggle(basic)
        XCTAssertEqual(favourites.keys, ["detail/grain"])
    }

    func testReorderByStepAndByDrop() {
        var favourites = Favourites(keys: ["a", "stale", "b", "c"])
        favourites.move("c", by: -1, visible: ["a", "b", "c"])
        XCTAssertEqual(favourites.keys, ["a", "stale", "c", "b"])
        favourites.move("a", by: -1, visible: ["a", "c", "b"])
        XCTAssertEqual(favourites.keys, ["a", "stale", "c", "b"], "off the top: nothing")
        favourites.move("a", onto: "b")
        XCTAssertEqual(favourites.keys, ["stale", "c", "b", "a"], "a takes b's place")
        favourites.move("a", onto: "stale")
        XCTAssertEqual(favourites.keys, ["a", "stale", "c", "b"])
        favourites.move("a", onto: "missing")
        XCTAssertEqual(favourites.keys, ["a", "stale", "c", "b"])
    }

    // MARK: The Favourites panel

    func testHiddenWhenEmptyAndShownWhenNot() throws {
        let panels = try panels()
        XCTAssertNil(LightroomLayout.favouritesPanel(keys: [], in: panels))
        XCTAssertNil(LightroomLayout.favouritesPanel(keys: ["gone/old-group"], in: panels), "only stale keys: still hidden")
        let shown = try XCTUnwrap(LightroomLayout.favouritesPanel(keys: ["basic/denoise", "transform/group0-geometry.vertical"], in: panels))
        XCTAssertEqual(shown.id, LightroomLayout.favouritesID)
        XCTAssertEqual(shown.title, "Favourites")
        XCTAssertEqual(shown.groups.map(\.title), ["Basic: Denoise", "Transform"], "a headingless group is named by its panel; DN2: the old basic/denoise key finds the Denoise group")
    }

    func testAStarredGroupShowsInBothPlacesAndNothingMovesOut() throws {
        let panels = try panels()
        let shown = try XCTUnwrap(LightroomLayout.favouritesPanel(keys: ["basic/tone"], in: panels))
        let home = try XCTUnwrap(panels.first { $0.id == "basic" }?.groups.first { $0.key == "basic/tone" })
        XCTAssertEqual(shown.groups[0].ids, home.ids, "the same controls")
        let basic = try XCTUnwrap(panels.first { $0.id == "basic" })
        XCTAssertEqual(basic.groups.map(\.key), ["basic/tone", "basic/white-balance", "basic/presence",
                                                 "basic/denoise"], "Basic keeps all its groups, starred one included")
        XCTAssertEqual(panels.flatMap(\.ids).count,
                       try fixture().controls.filter { !LightroomLayout.shownElsewhere.contains($0.id) && !LightroomLayout.isHidden($0.id) }.count,
                       "starring adds no control to the home panels")
    }

    func testResetInsideFavouritesIsTheHomeReset() throws {
        let catalogue = try fixture()
        let shown = try XCTUnwrap(LightroomLayout.favouritesPanel(keys: ["basic/white-balance"], in: LightroomLayout.panels(for: catalogue)))
        var edits = EditSettings()
        for id in ["wb.temp", "light.exposure"] { edits.set(try XCTUnwrap(catalogue[id]), to: 10) }
        XCTAssertTrue(edits.reset(ids: shown.ids), "Reset section on the Favourites section")
        XCTAssertEqual(Array(edits.overrides.keys), ["light.exposure"], "only the starred group's controls")
    }

    // MARK: The editor

    func testTheEditorKeepsStarsInItsStoreAndOpensFavouritesExpanded() throws {
        let memory = Memory()
        let editor = makeEditor(memory)
        XCTAssertTrue(editor.expanded.contains(LightroomLayout.favouritesID))
        XCTAssertNil(editor.favouritesPanel, "nothing starred, no catalogue: no section")
        editor.toggleFavourite(group: "basic/tone")
        editor.toggleFavourite(panel: try XCTUnwrap(try panels().first { $0.id == "detail" }))
        XCTAssertEqual(memory.store.favourites.keys, ["basic/tone", "detail/sharpening", "detail/noise-reduction", "detail/grain"])
        editor.moveFavourite("detail/grain", onto: "basic/tone")
        XCTAssertEqual(memory.store.favourites.keys, ["detail/grain", "basic/tone", "detail/sharpening", "detail/noise-reduction"])
        XCTAssertEqual(makeEditor(memory).favourites.keys, memory.store.favourites.keys, "a new editor reads the list back")
    }
}
