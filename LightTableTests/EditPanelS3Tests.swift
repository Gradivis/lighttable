import AppKit
import XCTest

final class EditPanelS3Tests: XCTestCase {
    func testS3DetailGoesDirectlyUnderBasicInTheDefaultTable() {
        let ids = LightroomLayout.table.map(\.id)
        XCTAssertEqual(Array(ids.prefix(4)), ["crop", "basic", "detail", "toneCurve"])
        XCTAssertEqual(LightroomLayout.table.first { $0.id == "detail" }?.groups.last?.title, "Classic Grain")
        XCTAssertFalse(LightroomLayout.table.first { $0.id == "basic" }?.groups.map(\.title).contains("HDR") ?? true)
    }

    func testS3AnOlderSavedOrderGetsDetailMovedUnderBasic() {
        XCTAssertEqual(PanelOrder.detailUnderBasic(["crop", "basic", "toneCurve", "detail", "effects"]),
                       ["crop", "basic", "detail", "toneCurve", "effects"])
        XCTAssertEqual(PanelOrder.detailUnderBasic(["a", "b"]), ["a", "b"], "nothing to move without both")
        XCTAssertEqual(PanelOrder.detailUnderBasic(["basic", "detail", "x"]), ["basic", "detail", "x"], "already there")
    }

    func testS3OnlyAVersionlessSavedOrderIsMovedAndASavedOneCarriesTheVersion() throws {
        let folder = FileManager.default.testTemporaryDirectory.appending(path: "panelorder-s3-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: PreferencesStore.fileName)
        try Data(#"{"panelOrder":{"panels":["basic","toneCurve","detail"],"items":{}}}"#.utf8).write(to: file)
        let store = PreferencesStore(folder: folder)
        XCTAssertEqual(PanelOrder.load(from: store).panels, ["basic", "detail", "toneCurve"])
        var kept = PanelOrder.Saved()
        kept.panels = ["basic", "toneCurve", "detail"]
        PanelOrder.save(kept, to: store)
        XCTAssertEqual(PanelOrder.load(from: PreferencesStore(folder: folder)).panels, ["basic", "toneCurve", "detail"],
                       "his later choice is left alone")
    }

    func testS3AStoredOrderLackingPanelsStillShowsEveryPanelOnce() {
        var saved = PanelOrder.Saved()
        saved.panels = ["basic", "gone", "basic", "crop"]
        let shown = PanelOrder.apply(saved, to: LightroomLayout.table).map(\.id)
        XCTAssertEqual(shown.count, Set(shown).count)
        XCTAssertEqual(Set(shown), Set(LightroomLayout.table.map(\.id)))
    }

    func testS3VibranceAndSaturationTracksGoFromGreyToColourNotARainbow() {
        XCTAssertEqual(BasicSliderStyle.track(forControl: "color.vibrance"), .greyToColour)
        XCTAssertEqual(BasicSliderStyle.track(forControl: "color.saturation"), .greyToColour)
        XCTAssertEqual(BasicSliderStyle.track(forControl: "wb.temp"), .temperature, "Temp and Tint keep their colours")
        XCTAssertEqual(BasicSliderStyle.track(forControl: "mixer.red.hue"), .hue("red"))
    }

    /// THUMB1: the handle is a real SF Symbol name (never the private-use character), wide enough that the track is inset.
    func testTheThumbIsTheTimelineSelectionSymbol() {
        XCTAssertEqual(BasicSliderStyle.thumbSymbol, "timeline.selection")
        XCTAssertNotNil(NSImage(systemSymbolName: BasicSliderStyle.thumbSymbol, accessibilityDescription: nil))
        XCTAssertEqual(BasicSliderStyle.thumbSize, 17)
        XCTAssertGreaterThanOrEqual(BasicSliderStyle.thumbInset, 18, "half the 33 pt wide symbol and the highlight")
        XCTAssertEqual(BasicSliderStyle.thumbOpacity, 0.55)
        XCTAssertEqual(BasicSliderStyle.thumbChangedOpacity, 0.82)
        XCTAssertLessThanOrEqual(BasicSliderStyle.thumbCorner, 4, "small radius, not a teardrop")
        XCTAssertLessThan(BasicSliderStyle.trackHeight, 3, "thin track")
    }

    func testS3TheResetHintIsOnePermanentLineAboutNames() {
        XCTAssertEqual(EditWords.resetHint, "Double-click a name to reset")
        XCTAssertTrue(EditWords.all.contains(EditWords.resetHint))
        XCTAssertTrue(BasicSliderStyle.doubleClickResets(controlID: "light.exposure").label)
        XCTAssertFalse(EditWords.resetHint.contains("\u{2014}"))
    }
}
