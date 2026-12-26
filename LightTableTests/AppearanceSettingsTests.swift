import XCTest

final class AppearanceSettingsTests: XCTestCase {
    func testDefaultsAreTodaysLook() {
        let d = AppearanceSettings()
        XCTAssertNil(d.accentHex)
        XCTAssertTrue(d.glitchEnabled)
        XCTAssertEqual(d.glitchIntensity, 1)
        XCTAssertFalse(d.glitchyButtons)
        XCTAssertEqual(d.backgroundLightness, 0)
        XCTAssertEqual(d.panelLightness, 0)
        XCTAssertEqual(d.ghostOpacity, GlitchStarStyle.ghostOpacity, accuracy: 1e-12)
        XCTAssertEqual(d.ghostScale, 1)
        XCTAssertEqual(GlitchStarStyle.ghosts(filled: true, size: 10), GlitchStarStyle.ghosts(filled: true, size: 10, intensity: 1))
    }

    func testAdjustedGreyIsIdentityAtZero() {
        for base in stride(from: 0.0, through: 1.0, by: 0.05) {
            XCTAssertEqual(AppearanceSettings.adjustedGrey(base, lightness: 0), base, accuracy: 1e-12)
        }
    }

    func testAdjustedGreyStaysInRange() {
        for base in [-0.5, 0, 0.3, 1, 1.7] {
            for l in [-5, -1, -0.4, 0, 0.4, 1, 5] {
                let out = AppearanceSettings.adjustedGrey(base, lightness: l)
                XCTAssertTrue((0.0...1.0).contains(out))
            }
        }
    }

    func testAdjustedGreyIsMonotone() {
        var last = -1.0
        for l in stride(from: -1.0, through: 1.0, by: 0.1) {
            let out = AppearanceSettings.adjustedGrey(0.4, lightness: l)
            XCTAssertGreaterThanOrEqual(out, last)
            last = out
        }
        var lastBase = -1.0
        for base in stride(from: 0.0, through: 1.0, by: 0.05) {
            let out = AppearanceSettings.adjustedGrey(base, lightness: -0.7)
            XCTAssertGreaterThanOrEqual(out, lastBase)
            lastBase = out
        }
    }

    func testRoutedGreysAndRulesAtDefaultAreTheOldLiterals() {
        let d = AppearanceSettings()
        XCTAssertEqual(d.background(AppearanceSettings.loupeGrey), 0.055)
        XCTAssertEqual(d.panel(AppearanceSettings.editPanelGrey), 0.1)
        XCTAssertEqual(d.panel(AppearanceSettings.wheelGrey), 0.2)
        XCTAssertEqual(d.background(0), 0)
        for base in [0.05, 0.07, 0.08, 0.12, 0.15, 0.18, 0.28, 0.72] {
            XCTAssertEqual(d.backgroundRule(base), base)
            XCTAssertEqual(d.panelRule(base), base)
        }
    }

    func testRoutedTokensMoveTheRightWay() {
        var s = AppearanceSettings()
        s.backgroundLightness = 0.5
        XCTAssertGreaterThan(s.background(AppearanceSettings.loupeGrey), AppearanceSettings.loupeGrey)
        XCTAssertGreaterThan(s.background(0), 0)
        XCTAssertGreaterThan(s.backgroundRule(0.08), 0.08)
        XCTAssertEqual(s.panel(AppearanceSettings.editPanelGrey), AppearanceSettings.editPanelGrey)
        XCTAssertEqual(s.panelRule(0.12), 0.12)
        s = AppearanceSettings()
        s.panelLightness = -0.5
        XCTAssertLessThan(s.panel(AppearanceSettings.editPanelGrey), AppearanceSettings.editPanelGrey)
        XCTAssertLessThan(s.panel(AppearanceSettings.wheelGrey), AppearanceSettings.wheelGrey)
        XCTAssertLessThan(s.panelRule(0.12), 0.12)
        XCTAssertEqual(s.backgroundRule(0.12), 0.12)
        XCTAssertEqual(AppearanceSettings.ruleOpacity(0.9, lightness: 1), 1)
        XCTAssertGreaterThanOrEqual(AppearanceSettings.ruleOpacity(0.5, lightness: -1), 0)
    }

    func testLighterAndDarkerMoveTheRightWay() {
        XCTAssertGreaterThan(AppearanceSettings.adjustedGrey(0.2, lightness: 0.5), 0.2)
        XCTAssertLessThan(AppearanceSettings.adjustedGrey(0.2, lightness: -0.5), 0.2)
    }

    func testClampingAndBadValues() {
        var s = AppearanceSettings()
        s.glitchIntensity = 9
        s.backgroundLightness = -9
        s.panelLightness = .nan
        s.accentHex = "nonsense"
        let c = s.clamped()
        XCTAssertEqual(c.glitchIntensity, 1.5)
        XCTAssertEqual(c.backgroundLightness, -1)
        XCTAssertEqual(c.panelLightness, 0)
        XCTAssertNil(c.accentHex)
    }

    func testGlitchOffOrZeroRemovesTheGhostButNotTheAccent() {
        var s = AppearanceSettings()
        s.accentHex = "#3B82F6"
        s.glitchEnabled = false
        XCTAssertFalse(s.showsGlitch)
        XCTAssertEqual(s.ghostOpacity, 0)
        XCTAssertNotNil(s.accentRGB)
        s.glitchEnabled = true
        s.glitchIntensity = 0
        XCTAssertFalse(s.showsGlitch)
        XCTAssertTrue(GlitchStarStyle.ghosts(filled: true, size: 10, intensity: s.effectiveGlitchIntensity).isEmpty)
    }

    func testIntensityScalesOffsetAndOpacityFromTheConstants() {
        let base = GlitchStarStyle.ghosts(filled: true, size: 20)[1]
        let strong = GlitchStarStyle.ghosts(filled: true, size: 20, intensity: 1.5)[1]
        XCTAssertEqual(strong.dx, base.dx * 1.5, accuracy: 1e-9)
        XCTAssertEqual(strong.opacity, min(1, base.opacity * 1.5), accuracy: 1e-9)
        var s = AppearanceSettings()
        s.glitchIntensity = 0.5
        XCTAssertEqual(s.ghostOpacity, GlitchStarStyle.ghostOpacity * 0.5, accuracy: 1e-12)
    }

    func testCodableRoundTripAndMissingKeys() throws {
        var s = AppearanceSettings()
        s.accentHex = "#8B5CF6"
        s.glitchEnabled = false
        s.glitchIntensity = 0.7
        s.backgroundLightness = -0.3
        s.panelLightness = 0.25
        let back = try JSONDecoder().decode(AppearanceSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
        XCTAssertEqual(try JSONDecoder().decode(AppearanceSettings.self, from: Data("{}".utf8)), AppearanceSettings())
    }

    func testWarningColourDefaultsPersistsAndSurvivesOlderFiles() throws {
        XCTAssertEqual(AppearanceSettings().warningHex, "#FFFFFF")
        let old = try JSONDecoder().decode(AppearanceSettings.self, from: Data(#"{"glitchEnabled":false}"#.utf8))
        XCTAssertEqual(old.warningHex, "#FFFFFF")
        var s = AppearanceSettings()
        s.warningHex = "#F97316"
        XCTAssertEqual(try JSONDecoder().decode(AppearanceSettings.self, from: JSONEncoder().encode(s)).warningHex, "#F97316")
        let bad = try JSONDecoder().decode(AppearanceSettings.self, from: Data(#"{"warningHex":"nope"}"#.utf8))
        XCTAssertEqual(bad.warningHex, "#FFFFFF")
    }

    func testHexRoundTrip() {
        let rgb = AppearanceSettings.rgb(hex: "#2F7D78")!
        XCTAssertEqual(AppearanceSettings.hex(r: rgb.r, g: rgb.g, b: rgb.b), "#2F7D78")
        XCTAssertNil(AppearanceSettings.rgb(hex: "#12"))
    }

    func testPresetsStartWithTheBuiltInAccent() {
        XCTAssertEqual(AppearanceSettings.accentPresets.count, 8)
        XCTAssertNil(AppearanceSettings.accentPresets[0].hex)
    }

    func testStoreSavesAndResets() throws {
        let folder = FileManager.default.testTemporaryDirectory.appending(path: "appearance-\(UUID().uuidString)")
        defer { try? FileManager.default.trashItem(at: folder, resultingItemURL: nil) }
        let prefs = PreferencesStore(folder: folder)
        let store = AppearanceStore(store: prefs)
        store.settings.backgroundLightness = 0.4
        store.settings.glitchIntensity = 7
        XCTAssertEqual(store.settings.glitchIntensity, 1.5)
        XCTAssertEqual(AppearanceStore(store: prefs).settings.backgroundLightness, 0.4)
        store.reset()
        XCTAssertEqual(store.settings, AppearanceSettings())
        XCTAssertEqual(AppearanceStore(store: prefs).settings, AppearanceSettings())
    }
}
