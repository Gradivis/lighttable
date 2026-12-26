import XCTest

final class PanelOrderTests: XCTestCase {
    private func panel(_ id: String, _ groups: [[String]]) -> LightroomLayout.Panel {
        LightroomLayout.Panel(id: id, title: id, groups: groups.enumerated().map { index, ids in
            LightroomLayout.Group(title: "", ids: ids, key: "\(id)/g\(index)")
        })
    }

    private var panels: [LightroomLayout.Panel] {
        [panel("a", [["a1", "a2", "a3"], ["a4"]]), panel("b", [["b1", "b2"]]), panel("c", [["c1"]])]
    }

    func testEmptyOrderIsTheDefault() {
        XCTAssertEqual(PanelOrder.apply(PanelOrder.Saved(), to: panels), panels)
    }

    func testSavedOrderOfSectionsAndControls() {
        var saved = PanelOrder.Saved()
        saved.panels = ["c", "a", "b"]
        saved.items["a/g0"] = ["a3", "a1", "a2"]
        let shown = PanelOrder.apply(saved, to: panels)
        XCTAssertEqual(shown.map(\.id), ["c", "a", "b"])
        XCTAssertEqual(shown[1].groups[0].ids, ["a3", "a1", "a2"])
        XCTAssertEqual(shown[1].groups[1].ids, ["a4"], "a group with nothing saved keeps its order")
    }

    func testNewSectionAndControlLandBesideTheirDefaultNeighbours() {
        var saved = PanelOrder.Saved()
        saved.panels = ["c", "a"]
        saved.items["a/g0"] = ["a3", "a1"]
        let shown = PanelOrder.apply(saved, to: panels)
        XCTAssertEqual(shown.map(\.id), ["c", "a", "b"], "b follows a, its default predecessor")
        XCTAssertEqual(shown[1].groups[0].ids, ["a3", "a1", "a2"], "a2 follows a1")
        XCTAssertEqual(PanelOrder.merged(saved: ["b", "c"], defaults: ["a", "b", "c"]), ["a", "b", "c"], "first of the defaults goes before its next neighbour")
        XCTAssertEqual(PanelOrder.merged(saved: ["x"], defaults: ["a", "b"]), ["a", "b"], "nothing in common: the default order")
    }

    func testIdsNoLongerInTheCatalogueAreDropped() {
        var saved = PanelOrder.Saved()
        saved.panels = ["gone", "b", "a", "c"]
        saved.items["a/g0"] = ["old", "a2", "a1", "a3"]
        saved.items["missing/g0"] = ["zz"]
        let shown = PanelOrder.apply(saved, to: panels)
        XCTAssertEqual(shown.map(\.id), ["b", "a", "c"])
        XCTAssertEqual(shown[1].groups[0].ids, ["a2", "a1", "a3"])
    }

    func testDuplicateIdsFirstWins() {
        XCTAssertEqual(PanelOrder.merged(saved: ["b", "a", "b", "a", "c"], defaults: ["a", "b", "c"]), ["b", "a", "c"])
    }

    func testControlsDoNotLeaveTheirGroup() {
        var saved = PanelOrder.Saved()
        saved.items["a/g1"] = ["a1", "a4"]
        XCTAssertEqual(PanelOrder.apply(saved, to: panels)[0].groups[1].ids, ["a4"])
    }

    func testCorruptOrMissingValueIsTheDefault() {
        XCTAssertNil(PanelOrder.Saved(json: nil))
        XCTAssertNil(PanelOrder.Saved(json: "text"))
        XCTAssertNil(PanelOrder.Saved(json: [1, 2]))
        let odd = PanelOrder.Saved(json: ["panels": ["b", 4, "a"], "items": ["a/g0": ["a2", false], "x": "no"]] as [String: Any])
        XCTAssertEqual(odd?.panels, ["b", "a"])
        XCTAssertEqual(odd?.items, ["a/g0": ["a2"]])
        XCTAssertEqual(PanelOrder.Saved(json: [String: Any]()), PanelOrder.Saved())
    }

    func testMoveOntoTargetGoesAfterWhenMovingDownAndBeforeWhenMovingUp() {
        XCTAssertEqual(PanelOrder.moved("a", onto: "c", in: ["a", "b", "c"]), ["b", "c", "a"])
        XCTAssertEqual(PanelOrder.moved("c", onto: "a", in: ["a", "b", "c"]), ["c", "a", "b"])
        XCTAssertEqual(PanelOrder.moved("a", onto: "zz", in: ["a", "b"]), ["a", "b"])
        XCTAssertEqual(PanelOrder.moved("a", onto: "a", in: ["a", "b"]), ["a", "b"])
    }

    func testMovedSectionAndControl() {
        let saved = PanelOrder.movedPanel("a", onto: "c", in: PanelOrder.Saved(), panels: panels)
        XCTAssertEqual(saved.panels, ["b", "c", "a"])
        let items = PanelOrder.movedItem("a3", onto: "a1", group: "a/g0", in: saved, panels: panels)
        XCTAssertEqual(PanelOrder.apply(items, to: panels)[2].groups[0].ids, ["a3", "a1", "a2"])
        XCTAssertEqual(PanelOrder.movedItem("a3", onto: "a4", group: "a/g0", in: saved, panels: panels), saved, "another group's control: no change")
        XCTAssertEqual(PanelOrder.movedItem("a3", onto: "a1", group: "nope", in: saved, panels: panels), saved)
    }

    func testResetPerSectionAndFavouritesSeeEveryControlInAnyOrder() {
        var saved = PanelOrder.Saved()
        saved.panels = ["c", "b", "a"]
        saved.items["a/g0"] = ["a3", "a2", "a1"]
        let shown = PanelOrder.apply(saved, to: panels)
        XCTAssertEqual(Set(shown.flatMap(\.ids)), Set(panels.flatMap(\.ids)))
        XCTAssertEqual(shown.map(\.groupKeys), [["c/g0"], ["b/g0"], ["a/g0", "a/g1"]], "group keys, which favourites use, are untouched")
        let favourites = LightroomLayout.favouritesPanel(keys: ["a/g0"], in: shown)
        XCTAssertEqual(favourites?.groups.first?.ids, ["a3", "a2", "a1"])
    }

    func testDragPayloadRoundTrips() {
        for drag in [PanelOrder.Drag.item(group: "basic/tone", id: "light.exposure"), .panel(id: "basic")] {
            XCTAssertEqual(PanelOrder.Drag(payload: drag.payload), drag)
        }
        XCTAssertNil(PanelOrder.Drag(payload: "basic/tone"), "a Favourites drag is not ours")
        XCTAssertNil(PanelOrder.Drag(payload: "item|only"))
    }

    func testStoredInPreferencesAndOtherKeysKept() throws {
        let folder = FileManager.default.testTemporaryDirectory.appending(path: "panelorder-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: PreferencesStore.fileName)
        try Data(#"{"showDemo":true,"someFutureKey":{"x":1},"panelOrder":"damaged"}"#.utf8).write(to: file)
        let store = PreferencesStore(folder: folder)
        XCTAssertEqual(PanelOrder.load(from: store), PanelOrder.Saved(), "a damaged value is the default order")
        var saved = PanelOrder.Saved()
        saved.panels = ["b", "a"]
        saved.items["a/g0"] = ["a2", "a1"]
        PanelOrder.save(saved, to: store)
        XCTAssertEqual(PanelOrder.load(from: PreferencesStore(folder: folder)), saved)
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains("someFutureKey"), "unknown keys stay")
        XCTAssertEqual(PanelOrder.load(from: PreferencesStore(folder: nil)), PanelOrder.Saved(), "in memory: nothing saved")
    }

    func testWordsAreInTheVocabularyCheck() {
        for words in [EditWords.reorderHelp, EditWords.reorderDoneHelp, EditWords.reorderItemHelp, EditWords.reorderPanelHelp] {
            XCTAssertTrue(EditWords.all.contains(words))
            XCTAssertFalse(words.contains("\u{2014}"))
        }
    }
}
