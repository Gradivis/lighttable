import XCTest

final class MixerColourPickerTests: XCTestCase {
    func testEightColoursInOrderAndRedFirst() {
        XCTAssertEqual(MixerColourPicker.colours, ["red", "orange", "yellow", "green", "aqua", "blue", "purple", "magenta"])
        XCTAssertEqual(MixerColourPicker.defaultColour, "red")
    }

    func testControlIDsAreHueSatLum() {
        XCTAssertEqual(MixerColourPicker.controlIDs(for: "aqua"), ["mixer.aqua.hue", "mixer.aqua.sat", "mixer.aqua.lum"])
    }

    func testEveryPickerIDIsPlacedInTheMixerPanel() {
        let placed = Set(LightroomLayout.table.first { $0.id == "colorMixer" }?.ids ?? [])
        for colour in MixerColourPicker.colours {
            for id in MixerColourPicker.controlIDs(for: colour) { XCTAssertTrue(placed.contains(id), id) }
        }
    }

    func testHasEditsOnlyForTheColourWithANonDefaultControl() {
        let moved: Set<String> = ["mixer.blue.sat"]
        let isDefault: (String) -> Bool = { !moved.contains($0) }
        XCTAssertTrue(MixerColourPicker.hasEdits("blue", isDefault: isDefault))
        XCTAssertFalse(MixerColourPicker.hasEdits("red", isDefault: isDefault))
    }

    func testShownIDsKeepOnlyTheSelectedColourInMixerGroups() {
        let hue = MixerColourPicker.colours.map { "mixer.\($0).hue" }
        XCTAssertEqual(MixerColourPicker.shownIDs(hue, selected: "green"), ["mixer.green.hue"])
        let other = ["bw.red", "bw.green"]
        XCTAssertEqual(MixerColourPicker.shownIDs(other, selected: "green"), other)
    }

    func testUnknownColourFallsBackToDefault() {
        XCTAssertEqual(MixerColourPicker.valid("teal"), "red")
        XCTAssertEqual(MixerColourPicker.valid("blue"), "blue")
    }
}
