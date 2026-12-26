//
//  ControlDensityTests.swift
//  LightTableTests
//
//  UI1: Settings › Appearance › Roomier controls. Off (the default) must keep today's metrics exactly; on is larger,
//  rounder and a little more spaced, never smaller.
//

import SwiftUI
import XCTest

final class ControlDensityTests: XCTestCase {
    func testRoomyIsOffByDefault() {
        XCTAssertFalse(AppearanceSettings().roomyControls)
        XCTAssertEqual(AppearanceSettings().controlDensity, .standard)
        XCTAssertEqual(EnvironmentValues().controlDensity, .standard)
    }

    func testStandardKeepsTodaysMetrics() {
        let d = ControlDensity.standard
        for size in [ControlSize.mini, .small, .regular, .large] { XCTAssertEqual(d.size(size), size) }
        XCTAssertEqual(d.borderShape, .automatic)
        XCTAssertEqual(d.corner, ChromeStyle.corner)
        XCTAssertEqual(d.controlHeight, ChromeStyle.controlHeight)
        XCTAssertEqual(d.buttonPadding, 12)
        XCTAssertEqual(d.toolHeight, ChromeStyle.controlHeight - 4)
        XCTAssertEqual(d.toolPadding, 8)
        XCTAssertEqual(d.filterSpacing, 10)
        XCTAssertEqual(d.chipSpacing, 6)
        XCTAssertEqual(d.chipHeight, 24)
        XCTAssertEqual(d.chipPadding, 10)
        XCTAssertEqual(d.tagChipCorner, ChromeStyle.corner)
        XCTAssertEqual(d.barButtonSide, 28)
        XCTAssertEqual(d.fieldHeight, 30)
        for width in [84.0, 92, 150, 170, 440] { XCTAssertEqual(d.width(width), width) }
    }

    func testRoomyIsLargerAndRounder() {
        let s = ControlDensity.standard, r = ControlDensity.roomy
        XCTAssertEqual(r.size(.mini), .small)
        XCTAssertEqual(r.size(.small), .regular)
        XCTAssertEqual(r.size(.regular), .large)
        XCTAssertEqual(r.borderShape, .capsule)
        XCTAssertGreaterThanOrEqual(r.corner, 8)
        XCTAssertLessThanOrEqual(r.corner, 10)
        XCTAssertEqual(r.tagChipCorner, r.chipHeight / 2, "chips are capsules")
        let taller = r.controlHeight / s.controlHeight
        XCTAssertGreaterThanOrEqual(taller, 1.2)
        XCTAssertLessThanOrEqual(taller, 1.25)
        XCTAssertGreaterThanOrEqual(r.chipHeight / s.chipHeight, 1.2)
        XCTAssertGreaterThan(r.toolHeight, s.toolHeight)
        XCTAssertGreaterThan(r.buttonPadding, s.buttonPadding)
        XCTAssertGreaterThan(r.toolPadding, s.toolPadding)
        XCTAssertGreaterThan(r.chipPadding, s.chipPadding)
        XCTAssertGreaterThan(r.filterSpacing, s.filterSpacing)
        XCTAssertGreaterThan(r.chipSpacing, s.chipSpacing)
        XCTAssertGreaterThan(r.barButtonSide, s.barButtonSide)
        XCTAssertGreaterThan(r.fieldHeight, s.fieldHeight)
        XCTAssertLessThanOrEqual(r.fieldHeight, 52 - 8, "fits the top bar")
        XCTAssertEqual(r.width(440), 528)
        XCTAssertEqual(r.width(150), 180)
    }

    func testSettingRoundTripsAndOldFilesReadAsOff() throws {
        var on = AppearanceSettings()
        on.roomyControls = true
        let decoded = try JSONDecoder().decode(AppearanceSettings.self, from: JSONEncoder().encode(on))
        XCTAssertTrue(decoded.roomyControls)
        XCTAssertEqual(decoded.controlDensity, .roomy)
        let old = try JSONDecoder().decode(AppearanceSettings.self, from: Data(#"{"glitchEnabled":false}"#.utf8))
        XCTAssertFalse(old.roomyControls)
        XCTAssertFalse(old.glitchEnabled)
    }

    func testTurningItOnCountsAsAChangedLook() {
        var on = AppearanceSettings()
        on.roomyControls = true
        XCTAssertNotEqual(on, AppearanceSettings(), "Reset appearance is enabled while it is on")
    }
}
