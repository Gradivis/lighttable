import XCTest

/// FB1: the three greys, the preset tiles' size rule, and the sidebar overlay.
final class FeedbackOneTests: XCTestCase {
    func testDefaultsRenderAsBefore() {
        let d = AppearanceSettings()
        XCTAssertEqual(d.sidebarLightness, 0)
        for base in [0.0, 0.055, 0.105, 0.125, 0.985, 1] {
            XCTAssertEqual(d.sidebar(base), base, accuracy: 1e-12, "the menu keeps the bar's grey")
            XCTAssertEqual(d.background(base), base, accuracy: 1e-12)
            XCTAssertEqual(d.panel(base), base, accuracy: 1e-12)
        }
        XCTAssertEqual(d.sidebarOverlay.opacity, 0, "no tint over the loupe's glass at the default")
        for base in [0.05, 0.08, 0.12, 0.28] { XCTAssertEqual(d.panelRule(base), base); XCTAssertEqual(d.backgroundRule(base), base) }
    }

    func testRangeRunsFromLightGreyToNearBlack() {
        var s = AppearanceSettings()
        s.sidebarLightness = 1
        s.backgroundLightness = 0
        XCTAssertGreaterThan(s.sidebar(0.125), 0.75, "light grey at the top")
        XCTAssertLessThan(s.sidebar(0.125), 0.9)
        s.sidebarLightness = -1
        XCTAssertLessThan(s.sidebar(0.125), 0.03, "near black at the bottom")
        s.panelLightness = 1
        XCTAssertGreaterThan(s.panel(AppearanceSettings.editPanelGrey), 0.75)
        s.panelLightness = -1
        XCTAssertLessThan(s.panel(AppearanceSettings.editPanelGrey), 0.03)
        s.backgroundLightness = -1
        XCTAssertLessThan(s.background(0.105), 0.03)
        s.backgroundLightness = 1
        XCTAssertGreaterThan(s.background(0.105), 0.75)
    }

    func testTheThreeGreysAreIndependent() {
        var s = AppearanceSettings()
        s.sidebarLightness = -1
        XCTAssertEqual(s.panel(0.1), 0.1)
        XCTAssertEqual(s.background(0.1), 0.1)
        XCTAssertEqual(s.panelRule(0.12), 0.12)
        s = AppearanceSettings()
        s.panelLightness = 1
        s.backgroundLightness = -1
        XCTAssertEqual(s.sidebar(0.125), s.background(0.125), accuracy: 1e-12, "the menu follows the background until the Sidebars slider moves")
        s.sidebarLightness = 0.5
        XCTAssertEqual(s.panel(0.1), AppearanceSettings.adjustedGrey(0.1, lightness: 1))
    }

    func testSidebarOverlayIsSolidFromAHalfPushAndDarkerBelowZero() {
        var s = AppearanceSettings()
        s.sidebarLightness = -0.5
        XCTAssertEqual(s.sidebarOverlay.opacity, 1)
        let dark = s.sidebarOverlay.grey
        s.sidebarLightness = 0.5
        XCTAssertGreaterThan(s.sidebarOverlay.grey, dark)
        s.sidebarLightness = 0.1
        XCTAssertEqual(s.sidebarOverlay.opacity, 0.2, accuracy: 1e-12)
    }

    func testOlderPreferencesLoadAndTheNewKeyIsClamped() throws {
        let old = ##"{"accentHex": "#3B82F6", "backgroundLightness": 0.3, "panelLightness": -0.2}"##
        var s = try JSONDecoder().decode(AppearanceSettings.self, from: Data(old.utf8))
        XCTAssertEqual(s.sidebarLightness, 0)
        XCTAssertEqual(s.backgroundLightness, 0.3)
        s = try JSONDecoder().decode(AppearanceSettings.self, from: Data(#"{"sidebarLightness": 9}"#.utf8))
        XCTAssertEqual(s.sidebarLightness, 1)
        s = try JSONDecoder().decode(AppearanceSettings.self, from: Data(#"{"sidebarLightness": -0.4}"#.utf8))
        XCTAssertEqual(s.sidebarLightness, -0.4)
        let round = try JSONDecoder().decode(AppearanceSettings.self, from: try JSONEncoder().encode(s))
        XCTAssertEqual(round, s)
    }

    @MainActor func testPresetTilesAreTwoAcrossInAnyWidth() {
        XCTAssertEqual(EditPresetPanel.tileColumns, 2)
        for width in [120.0, 220, 300, 420] {
            let tile = EditPresetPanel.tileWidth(in: width)
            XCTAssertEqual(tile * 2 + EditPresetPanel.tileSpacing, width, accuracy: 1e-9)
        }
        XCTAssertGreaterThan(EditPresetPanel.tileWidth(in: 300), EditPresetPanel.tileWidth(in: 220), "tiles scale with the sidebar")
    }
}
