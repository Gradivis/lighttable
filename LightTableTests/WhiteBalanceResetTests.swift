//
//  WhiteBalanceResetTests.swift
//  LightTableTests
//
//  Reset on Temp and Tint goes to the photo's as-shot values; every other control still goes to its default.
//

import LightTableKit
import XCTest

final class WhiteBalanceResetTests: XCTestCase {
    private let temp = Control(id: "wb.temp", label: "Temp", section: "basic", min: 2000, max: 50000, defaultValue: 6500, step: 1, decimals: 0, track: "temperature")
    private let tint = Control(id: "wb.tint", label: "Tint", section: "basic", min: -150, max: 150, defaultValue: 0, step: 1, decimals: 0, track: "centered")
    private let exposure = Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered")

    func testResetGoesToTheAsShotWhiteBalance() {
        var edits = EditSettings(base: ["wb.temp": 6730, "wb.tint": -22])
        edits.set(temp, to: 5000)
        edits.set(tint, to: 10)
        edits.resetToDefault(temp)
        edits.resetToDefault(tint)
        XCTAssertEqual(edits.value(temp), 6730)
        XCTAssertEqual(edits.value(tint), -22)
        XCTAssertTrue(edits.isEmpty, "back at the photo's own value, so no edit is held")
    }

    func testWithoutAsShotValuesResetGoesToTheDefaults() {
        var edits = EditSettings()
        edits.set(temp, to: 5000)
        edits.set(tint, to: 10)
        edits.resetToDefault(temp)
        edits.resetToDefault(tint)
        XCTAssertEqual(edits.value(temp), 6500)
        XCTAssertEqual(edits.value(tint), 0)
    }

    func testIsAtDefaultAtTheAsShotValue() {
        var edits = EditSettings(base: ["wb.temp": 6730, "wb.tint": -22])
        XCTAssertTrue(edits.isAtDefault(temp))
        XCTAssertTrue(edits.isAtDefault(tint))
        edits.set(temp, to: 6500)
        XCTAssertFalse(edits.isAtDefault(temp), "the generic default is no longer where Reset goes")
    }

    func testOtherControlsStillResetToTheirDefault() {
        var edits = EditSettings(base: ["light.exposure": 0.7])
        edits.resetToDefault(exposure)
        XCTAssertEqual(edits.value(exposure), 0)
        XCTAssertEqual(edits.resetTarget(exposure), 0, "not white balance: the base value does not matter")
    }

    func testSectionResetCoversWhiteBalanceAndOthers() {
        let catalogue = ControlCatalogue([temp, tint, exposure])
        var edits = EditSettings(base: ["wb.temp": 6730, "wb.tint": -22, "light.exposure": 0.7])
        edits.set(temp, to: 5000)
        edits.resetToDefault(ids: ["wb.temp", "wb.tint", "light.exposure"], in: catalogue)
        XCTAssertEqual(edits.value(temp), 6730)
        XCTAssertEqual(edits.value(tint), -22)
        XCTAssertEqual(edits.value(exposure), 0)
    }
}
