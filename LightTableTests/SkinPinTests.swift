//
//  SkinPinTests.swift
//  LightTableTests
//
//  SK1: the standard skin is today's look, token for token. Every value below is the literal the code held before the
//  theme sprint (ChromeStyle, Theme, GlitchStarStyle, Motion, AppearanceSettings); a token added to `Skin` without a
//  line here fails the count check, so nothing can drift unseen.
//

import LightTableKit
import XCTest

final class SkinPinTests: XCTestCase {
    private let metrics: [Skin.Metric: Double] = [
        .corner: 5, .tileCorner: 4, .chipCorner: 3, .avatarCornerFraction: 0.14,
        .hoverShadowRadius: 5, .restShadowRadius: 2,
        .hairlineOpacity: 0.12, .barHairlineOpacity: 0.08, .panelOpacity: 0.72, .dividerOpacity: 0.225, .dividerWidth: 1,
        .insertionLineHeight: 2, .scrollerOpacity: 0.45, .subheadingOpacity: 0.5, .groupHeadingOpacity: 0.75, .resetOpacity: 0.55,
        .cardPadding: 14, .controlHeight: 28, .pageInset: 44, .sectionGap: 40, .pageMaxWidth: 1400, .pageTop: 48, .barGap: 26,
        .tilePictureRatio: 1.1, .tilePictureInset: 12, .tileNameRow: 26, .cardColumnMin: 240, .cardColumnMax: 340, .cardColumnSpacing: 28,
        .groupHeadingHeight: 20, .sectionHeaderHeight: 20, .sectionSpacing: 8, .dividerSpaceAbove: 15, .dividerSpaceBelow: 9,
        .rowRuleSpace: 5, .scrollerGutter: 6,
        .panelTitleSize: 12, .sectionTitleSize: 12, .subheadingSize: 11, .groupHeadingSize: 13, .resetSize: 11, .expandedSectionTitleSize: 14,
        .glitchOffsetFraction: 0.08, .ghostOpacity: 0.6, .glassEdgeLineWidth: 0.75, .glassEdgeNudge: 1,
        .duration: 0.22, .drift: 12, .quickDuration: 0.16,
    ]

    private let greys: [Skin.ColourRole: (light: Double, dark: Double)] = [
        .well: (0.965, 0.105), .card: (1, 0.15), .bar: (0.985, 0.125), .sidebar: (0.985, 0.125), .tile: (0.995, 0.145),
        .tileHover: (0.93, 0.18), .raised: (0.915, 0.2), .pressed: (0.86, 0.25),
        .loupe: (0.055, 0.055), .loupeBar: (0, 0), .editPanel: (0.1, 0.1), .panelShade: (0, 0), .wheel: (0.2, 0.2), .warning: (1, 1),
    ]

    private let fonts: [Skin.TextStyle: (Double, SkinFontWeight)] = [
        .pageTitle: (24, .semibold), .sheetTitle: (17, .semibold), .headline: (14, .semibold), .body: (13, .regular),
        .caption: (12, .regular), .small: (11, .regular),
    ]

    override func tearDown() {
        ActiveSkin.shared.skin = .standard
        super.tearDown()
    }

    func testEveryStandardMetricIsTodaysConstant() {
        XCTAssertEqual(metrics.count, Skin.Metric.allCases.count, "every metric is pinned")
        for metric in Skin.Metric.allCases {
            XCTAssertEqual(Skin.standard[metric], metrics[metric], "\(metric)")
        }
    }

    func testEveryStandardColourIsTodaysConstant() {
        XCTAssertEqual(greys.count + 2, Skin.ColourRole.allCases.count, "every colour is pinned")
        for (role, grey) in greys {
            XCTAssertEqual(Skin.standard[role], .grey(light: grey.light, dark: grey.dark), "\(role)")
        }
        XCTAssertEqual(Skin.standard[.glitchMagenta], SkinColourPair(SkinColour(red: 1, green: 0.165, blue: 0.427)))
        XCTAssertEqual(Skin.standard[.glitchCyan], SkinColourPair(SkinColour(red: 0.02, green: 0.851, blue: 0.91)))
        for tint in Skin.Tint.allCases {
            XCTAssertNil(Skin.standard[tint], "\(tint) stays the platform's own (asset catalogue, system colours)")
        }
    }

    func testEveryStandardFontIsTodaysTypeScale() {
        XCTAssertEqual(fonts.count, Skin.TextStyle.allCases.count)
        for (style, font) in fonts {
            XCTAssertEqual(Skin.standard[style], SkinFont(size: font.0, weight: font.1), "\(style)")
        }
    }

    /// The constants the views read now come from the active skin, and under the standard one are what they were.
    func testTheReadersGiveTodaysValuesUnderTheStandardSkin() {
        ActiveSkin.shared.skin = .standard
        XCTAssertEqual(ChromeStyle.corner, 5)
        XCTAssertEqual(ChromeStyle.tileCorner, 4)
        XCTAssertEqual(ChromeStyle.chipCorner, 3)
        XCTAssertEqual(ChromeStyle.avatarCornerFraction, 0.14)
        XCTAssertEqual(ChromeStyle.hairlineOpacity, 0.12)
        XCTAssertEqual(ChromeStyle.controlHeight, 28)
        XCTAssertEqual(ChromeStyle.panelOpacity, 0.72)
        XCTAssertEqual(ChromeStyle.hoverShadowRadius, 5)
        XCTAssertEqual(ChromeStyle.restShadowRadius, 2)
        XCTAssertEqual(ChromeStyle.cardPadding, 14)
        XCTAssertEqual(ChromeStyle.insertionLineHeight, 2)
        XCTAssertEqual(ChromeStyle.glassEdgeLineWidth, 0.75)
        XCTAssertEqual(ChromeStyle.glassEdgeNudge, 1)
        XCTAssertEqual(ChromeStyle.panelTitleSize, 12)
        XCTAssertEqual(ChromeStyle.sectionTitleSize, 12)
        XCTAssertEqual(ChromeStyle.subheadingSize, 11)
        XCTAssertEqual(ChromeStyle.subheadingOpacity, 0.5)
        XCTAssertEqual(ChromeStyle.groupHeadingSize, 13)
        XCTAssertEqual(ChromeStyle.groupHeadingOpacity, 0.75)
        XCTAssertEqual(ChromeStyle.groupHeadingHeight, 20)
        XCTAssertEqual(ChromeStyle.resetSize, 11)
        XCTAssertEqual(ChromeStyle.resetOpacity, 0.55)
        XCTAssertEqual(ChromeStyle.expandedSectionTitleSize, 14)
        XCTAssertEqual(ChromeStyle.sectionHeaderHeight, 20)
        XCTAssertEqual(ChromeStyle.sectionSpacing, 8)
        XCTAssertEqual(ChromeStyle.dividerWidth, 1)
        XCTAssertEqual(ChromeStyle.dividerOpacity, 0.225)
        XCTAssertEqual(ChromeStyle.dividerSpaceAbove, 15)
        XCTAssertEqual(ChromeStyle.dividerSpaceBelow, 9)
        XCTAssertEqual(ChromeStyle.rowRuleSpace, 5)
        XCTAssertEqual(ChromeStyle.scrollerOpacity, 0.45)
        XCTAssertEqual(ChromeStyle.scrollerGutter, 6)
        XCTAssertEqual(GlitchStarStyle.offsetFraction, 0.08)
        XCTAssertEqual(GlitchStarStyle.ghostOpacity, 0.6)
        XCTAssertTrue(GlitchStarStyle.magentaRGB == (1, 0.165, 0.427))
        XCTAssertTrue(GlitchStarStyle.cyanRGB == (0.02, 0.851, 0.91))
        XCTAssertEqual(Motion.duration, 0.22)
        XCTAssertEqual(Motion.drift, 12)
        XCTAssertEqual(AppearanceSettings.loupeGrey, 0.055)
        XCTAssertEqual(AppearanceSettings.editPanelGrey, 0.1)
        XCTAssertEqual(AppearanceSettings.wheelGrey, 0.2)
    }

    func testAnotherSkinReachesTheReaders() {
        var skin = Skin.standard
        skin[.corner] = 9
        skin[.ghostOpacity] = 0.3
        skin[.duration] = 0.4
        skin[.editPanel] = SkinColourPair(SkinColour(white: 0.02))
        ActiveSkin.shared.skin = skin
        XCTAssertEqual(ChromeStyle.corner, 9)
        XCTAssertEqual(GlitchStarStyle.ghostOpacity, 0.3)
        XCTAssertEqual(AppearanceSettings().ghostOpacity, 0.3, accuracy: 1e-12)
        XCTAssertEqual(Motion.duration, 0.4)
        XCTAssertEqual(AppearanceSettings.editPanelGrey, 0.02)
    }

    /// The Appearance sliders apply on top of the chosen skin: per channel, the identity at 0.
    func testTheSlidersMoveASkinsColoursAsTheyMoveGreys() {
        let tinted = SkinColour(red: 0.2, green: 0.1, blue: 0.05)
        XCTAssertEqual(AppearanceSettings().background(tinted), tinted)
        var lighter = AppearanceSettings()
        lighter.backgroundLightness = 0.5
        let moved = lighter.background(tinted)
        XCTAssertEqual(moved.red, AppearanceSettings.adjustedGrey(0.2, lightness: 0.5), accuracy: 1e-12)
        XCTAssertEqual(moved.blue, AppearanceSettings.adjustedGrey(0.05, lightness: 0.5), accuracy: 1e-12)
        XCTAssertEqual(lighter.background(SkinColour(white: 0.3)), SkinColour(white: lighter.background(0.3)))
    }
}
