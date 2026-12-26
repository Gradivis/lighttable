//
//  BasicSliderStyleTests.swift
//  LightTableTests
//
//  The Basic panel's Lightroom-style restyle: which rows get which track, which show a centre mark, the tick scale, and
//  where the faint rules and centred titles go.
//

import XCTest

final class BasicSliderStyleTests: XCTestCase {
    func testTemperatureAndTintHaveTheirOwnTracks() {
        XCTAssertEqual(BasicSliderStyle.track(forControl: "wb.temp"), .temperature)
        XCTAssertEqual(BasicSliderStyle.track(forControl: "wb.tint"), .tint)
    }

    func testVibranceAndSaturationHaveTheSpectrumTrack() {
        XCTAssertEqual(BasicSliderStyle.track(forControl: "color.vibrance"), .greyToColour, "grey to full saturation, not a rainbow")
        XCTAssertEqual(BasicSliderStyle.track(forControl: "color.saturation"), .greyToColour)
    }

    func testToneAndPresenceTracksAreNeutral() {
        for id in ["light.exposure", "light.contrast", "light.highlights", "light.shadows", "light.whites", "light.blacks",
                   "effects.texture", "effects.clarity", "effects.dehaze"] {
            XCTAssertEqual(BasicSliderStyle.track(forControl: id), .neutral, id)
        }
    }

    func testThirteenControlsAreRestyledAndAllAreBipolar() {
        XCTAssertEqual(BasicSliderStyle.restyled.count, 13)
        for id in BasicSliderStyle.restyled {
            XCTAssertTrue(BasicSliderStyle.isRestyled(id), id)
            XCTAssertTrue(BasicSliderStyle.isBipolar(id, min: 0, max: 100, defaultValue: 0), id)
        }
    }

    func testColourPanelsCentreTitlesAndRuleGroups() {
        for panel in ["colorMixer", "colorGrading"] {
            XCTAssertTrue(BasicSliderStyle.centresTitles(panelID: panel), panel)
            XCTAssertFalse(BasicSliderStyle.rulesAboveGroup(panelID: panel, index: 0), panel)
            XCTAssertTrue(BasicSliderStyle.rulesAboveGroup(panelID: panel, index: 1), panel)
        }
    }

    func testMixerAndGradingRowsAreRestyled() {
        for id in ["mixer.red.hue", "mixer.magenta.lum", "bw.aqua", "grading.shadows.sat", "grading.blending", "grading.balance"] {
            XCTAssertTrue(BasicSliderStyle.isRestyled(id), id)
        }
    }

    func testMixerTracksFollowTheColourAndKind() {
        XCTAssertEqual(BasicSliderStyle.track(forControl: "mixer.orange.hue"), .hue("orange"))
        XCTAssertEqual(BasicSliderStyle.track(forControl: "mixer.blue.sat"), .saturation("blue"))
        XCTAssertEqual(BasicSliderStyle.track(forControl: "mixer.green.lum"), .luminance("green"))
        XCTAssertEqual(BasicSliderStyle.hueDegrees(colour: "red"), 0)
        XCTAssertEqual(BasicSliderStyle.hueDegrees(colour: "blue"), 240)
        XCTAssertNil(BasicSliderStyle.hueDegrees(colour: ""))
    }

    func testGradingTracksUseNoSpecificColour() {
        XCTAssertEqual(BasicSliderStyle.track(forControl: "grading.shadows.hue"), .hue(""))
        XCTAssertEqual(BasicSliderStyle.track(forControl: "grading.global.sat"), .saturation(""))
        XCTAssertEqual(BasicSliderStyle.track(forControl: "grading.highlights.lum"), .luminance(""))
    }

    func testBlackAndWhiteBlendingAndBalanceStayNeutral() {
        for id in ["bw.red", "grading.blending", "grading.balance"] {
            XCTAssertEqual(BasicSliderStyle.track(forControl: id), .neutral, id)
        }
    }

    func testColourRowsShowACentreMarkOnlyWhenTheRangeSpansZeroOrDefaultIsMid() {
        XCTAssertTrue(BasicSliderStyle.isBipolar("mixer.red.hue", min: -100, max: 100, defaultValue: 0))
        XCTAssertTrue(BasicSliderStyle.isBipolar("grading.balance", min: -100, max: 100, defaultValue: 0))
        XCTAssertTrue(BasicSliderStyle.isBipolar("grading.blending", min: 0, max: 100, defaultValue: 50))
        XCTAssertFalse(BasicSliderStyle.isBipolar("grading.shadows.hue", min: 0, max: 360, defaultValue: 0))
        XCTAssertFalse(BasicSliderStyle.isBipolar("grading.shadows.sat", min: 0, max: 100, defaultValue: 0))
        XCTAssertFalse(BasicSliderStyle.isBipolar("detail.sharpenAmount", min: 0, max: 150, defaultValue: 0))
    }

    func testOtherControlsKeepTheirOwnRow() {
        for id in ["profile.amount", "enhance.denoise", "hdr.maxEv", "crop.angle"] {
            XCTAssertFalse(BasicSliderStyle.isRestyled(id), id)
            XCTAssertFalse(BasicSliderStyle.isBipolar(id, min: -100, max: 100, defaultValue: 0), id)
            XCTAssertEqual(BasicSliderStyle.track(forControl: id), .neutral, id)
        }
    }

    func testDoubleClickResetsOnTheLabelAndTheTrackOfEverySlider() {
        for id in ["crop.angle", "presets.amount", "light.exposure", "wb.temp", "mixer.red.hue", "detail.sharpenAmount"] {
            let resets = BasicSliderStyle.doubleClickResets(controlID: id)
            XCTAssertTrue(resets.label, id)
            XCTAssertTrue(resets.track, id)
        }
    }

    func testTickScaleIsNineEvenlySpacedMarksFromEndToEnd() {
        let ticks = BasicSliderStyle.tickFractions
        XCTAssertEqual(ticks.count, BasicSliderStyle.tickCount)
        XCTAssertEqual(ticks.first, 0)
        XCTAssertEqual(ticks.last, 1)
        XCTAssertEqual(ticks[4], 0.5, accuracy: 0.000_001)
    }

    func testRestyledPanelsCentreTheirSubGroupTitles() {
        for panel in ["basic", "detail", "lensCorrections"] {
            XCTAssertTrue(BasicSliderStyle.centresTitles(panelID: panel), panel)
        }
        XCTAssertFalse(BasicSliderStyle.centresTitles(panelID: "favourites"))
    }

    func testDetailAndLensRowsAreRestyledWithCentreMarkOnlyByRange() {
        let ids = ["detail.sharpenAmount", "detail.nrColor", "optics.distortion", "optics.caRed", "optics.defringePurpleHueLo", "optics.vignetting"]
        for id in ids { XCTAssertTrue(BasicSliderStyle.isRestyled(id), id) }
        XCTAssertTrue(BasicSliderStyle.isBipolar("optics.distortion", min: -100, max: 100, defaultValue: 0))
        XCTAssertTrue(BasicSliderStyle.isBipolar("detail.nrDetail", min: 0, max: 100, defaultValue: 50))
        XCTAssertFalse(BasicSliderStyle.isBipolar("detail.sharpenMasking", min: 0, max: 100, defaultValue: 0))
    }

    func testDetailAndLensTracksAreNeutralExceptMeaningfulColour() {
        XCTAssertEqual(BasicSliderStyle.track(forControl: "optics.caRed"), .aberrationRed)
        XCTAssertEqual(BasicSliderStyle.track(forControl: "optics.caBlue"), .aberrationBlue)
        XCTAssertEqual(BasicSliderStyle.track(forControl: "optics.defringePurple"), .defringePurple)
        XCTAssertEqual(BasicSliderStyle.track(forControl: "optics.defringeGreen"), .defringeGreen)
        XCTAssertEqual(BasicSliderStyle.track(forControl: "detail.sharpenAmount"), .blurToSharp)
        for id in ["detail.nrLuminance", "optics.distortion", "optics.vignetting",
                   "optics.defringePurpleHueLo", "optics.defringePurpleHueHi", "optics.defringeGreenHueLo", "optics.defringeGreenHueHi"] {
            XCTAssertEqual(BasicSliderStyle.track(forControl: id), .neutral, id)
        }
    }

    func testRulesSeparateGroupsAfterTheFirstAndSplitToneAndPresence() {
        XCTAssertFalse(BasicSliderStyle.rulesAboveGroup(panelID: "basic", index: 0))
        XCTAssertTrue(BasicSliderStyle.rulesAboveGroup(panelID: "basic", index: 1))
        XCTAssertTrue(BasicSliderStyle.rulesAboveGroup(panelID: "detail", index: 1))
        XCTAssertFalse(BasicSliderStyle.rulesAboveGroup(panelID: "favourites", index: 1))
        XCTAssertTrue(BasicSliderStyle.rulesAboveRow("light.highlights"))
        XCTAssertTrue(BasicSliderStyle.rulesAboveRow("color.vibrance"))
        XCTAssertFalse(BasicSliderStyle.rulesAboveRow("light.exposure"))
    }
}
