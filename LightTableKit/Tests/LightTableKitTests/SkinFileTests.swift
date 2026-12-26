//
//  SkinFileTests.swift
//  LightTableKitTests
//
//  SK2: the skin file format v1, read as the Mac's picker and import read it. Data only: a bad value falls back to the
//  default skin's, unknown keys survive a write, and a file that is not a skin is refused.
//

import Foundation
import XCTest
@testable import LightTableKit

final class SkinFileTests: XCTestCase {
    private func file(_ json: [String: Any]) throws -> SkinFile {
        try SkinFile(data: JSONSerialization.data(withJSONObject: json))
    }

    func testTheStandardSkinRoundTripsThroughItsOwnFile() throws {
        let written = SkinFile(manifest: SkinManifest(name: "Template", author: "LightTable", version: "1.0", licence: "CC0-1.0"), skin: .standard)
        let read = try SkinFile(data: written.data())
        XCTAssertEqual(read.skin, .standard)
        XCTAssertEqual(read.manifest, written.manifest)
        XCTAssertTrue(read.problems.isEmpty, "\(read.problems)")
    }

    func testAMinimalFileIsTheStandardSkinWithItsManifest() throws {
        let read = try file(["format": "lighttable-skin", "version": 1, "manifest": ["name": "Plain", "author": "Me", "version": "2", "licence": "MIT"]])
        XCTAssertEqual(read.skin, .standard)
        XCTAssertEqual(read.manifest, SkinManifest(name: "Plain", author: "Me", version: "2", licence: "MIT"))
        XCTAssertNil(read.panelLayout)
    }

    func testTokensAreReadFromTheirGroups() throws {
        let read = try file([
            "format": "lighttable-skin",
            "manifest": ["name": "Tuned"],
            "radii": ["corner": 8],
            "spacing": ["pageInset": 30],
            "motion": ["duration": 0.3],
            "type": ["body": ["size": 14, "weight": "medium"], "panelTitleSize": 13],
            "colours": ["well": ["light": "#F0F0F0", "dark": 0.08], "loupe": 0.02, "accent": "#FF8800"],
        ])
        XCTAssertEqual(read.skin[.corner], 8)
        XCTAssertEqual(read.skin[.pageInset], 30)
        XCTAssertEqual(read.skin[.duration], 0.3)
        XCTAssertEqual(read.skin[.panelTitleSize], 13)
        XCTAssertEqual(read.skin[.body], SkinFont(size: 14, weight: .medium))
        XCTAssertEqual(read.skin[.well].light, SkinColour(hex: "#F0F0F0"))
        XCTAssertEqual(read.skin[.well].dark, SkinColour(white: 0.08))
        XCTAssertEqual(read.skin[.loupe], SkinColourPair(SkinColour(white: 0.02)))
        XCTAssertEqual(read.skin[.accent], SkinColourPair(SkinColour(hex: "#FF8800")!))
        XCTAssertEqual(read.skin[.tileCorner], Skin.standard[.tileCorner], "untouched tokens keep the default")
        XCTAssertTrue(read.problems.isEmpty, "\(read.problems)")
    }

    func testBadValuesFallBackToTheDefaultAndAreReported() throws {
        let read = try file([
            "format": "lighttable-skin",
            "manifest": ["name": 7],
            "radii": ["corner": 400, "tileCorner": "big"],
            "type": ["body": ["size": -2, "weight": "wobbly"]],
            "colours": ["well": "#12", "card": ["light": 2, "dark": 0.1]],
            "motion": "fast",
        ])
        XCTAssertEqual(read.skin[.corner], Skin.standard[.corner])
        XCTAssertEqual(read.skin[.tileCorner], Skin.standard[.tileCorner])
        XCTAssertEqual(read.skin[.body], Skin.standard[.body])
        XCTAssertEqual(read.skin[.well], Skin.standard[.well])
        XCTAssertEqual(read.skin[.card], Skin.standard[.card], "a pair with one bad side falls back whole")
        XCTAssertEqual(read.manifest.name, "", "a name that is not text is left for the caller (the file name)")
        for key in ["radii.corner", "radii.tileCorner", "type.body", "colours.well", "colours.card", "motion"] {
            XCTAssertTrue(read.problems.contains { $0.hasPrefix(key) }, "\(key) in \(read.problems)")
        }
    }

    func testUnknownKeysSurviveAWrite() throws {
        var read = try file([
            "format": "lighttable-skin",
            "manifest": ["name": "Future", "homepage": "https://example.org"],
            "radii": ["corner": 6, "bubble": 30],
            "sounds": ["click": "tick.aiff"],
        ])
        read.skin[.corner] = 4
        let again = try XCTUnwrap(JSONSerialization.jsonObject(with: read.data()) as? [String: Any])
        XCTAssertEqual((again["sounds"] as? [String: Any])?["click"] as? String, "tick.aiff")
        XCTAssertEqual((again["radii"] as? [String: Any])?["bubble"] as? Int, 30)
        XCTAssertEqual((again["radii"] as? [String: Any])?["corner"] as? Double, 4)
        XCTAssertEqual((again["manifest"] as? [String: Any])?["homepage"] as? String, "https://example.org")
    }

    func testAPanelLayoutIsKeptAsGivenForTheAppToRead() throws {
        let layout: [String: Any] = ["version": 1, "left": ["photo"], "right": ["edit"]]
        let read = try file(["format": "lighttable-skin", "manifest": ["name": "Docked"], "panelLayout": layout])
        XCTAssertEqual(read.panelLayout?["left"] as? [String], ["photo"])
        XCTAssertNil(try file(["format": "lighttable-skin", "panelLayout": "left"]).panelLayout)
    }

    func testAFileThatIsNotASkinIsRefused() {
        XCTAssertThrowsError(try SkinFile(data: Data("not json".utf8)))
        XCTAssertThrowsError(try SkinFile(data: Data("[1, 2]".utf8)))
        XCTAssertThrowsError(try file(["name": "a preset, say"]))
    }

    func testANewerFormatIsReadAsFarAsItGoesAndSaysSo() throws {
        let read = try file(["format": "lighttable-skin", "version": 9, "radii": ["corner": 6]])
        XCTAssertEqual(read.skin[.corner], 6)
        XCTAssertTrue(read.problems.contains { $0.contains("newer") }, "\(read.problems)")
    }

    func testColoursAcceptGreysHexAndPairs() {
        XCTAssertEqual(SkinColour(json: 0.5), SkinColour(white: 0.5))
        XCTAssertEqual(SkinColour(json: "#FF0000"), SkinColour(red: 1, green: 0, blue: 0))
        XCTAssertNil(SkinColour(json: 1.5))
        XCTAssertNil(SkinColour(json: true))
        XCTAssertEqual(SkinColour(json: [1, 0.165, 0.427]), SkinColour(red: 1, green: 0.165, blue: 0.427))
        XCTAssertNil(SkinColour(json: [1, 0.5]))
        XCTAssertEqual(SkinColourPair(json: ["light": 1, "dark": 0]), SkinColourPair(light: SkinColour(white: 1), dark: SkinColour(white: 0)))
        XCTAssertNil(SkinColourPair(json: ["light": 1]))
        XCTAssertEqual(SkinColourPair(SkinColour(white: 0.3)).json as? Double, 0.3, "one value for both modes is written once")
    }

    // MARK: Contrast

    func testTheStandardSkinHasNoContrastWarnings() {
        XCTAssertEqual(Skin.standard.contrastWarnings(), [])
    }

    func testUnreadablePairsAreWarnedAbout() {
        var skin = Skin.standard
        skin[.card] = SkinColourPair(light: SkinColour(white: 0.2), dark: SkinColour(white: 0.15))
        skin[.accent] = SkinColourPair(SkinColour(white: 0.9))
        let warnings = skin.contrastWarnings()
        XCTAssertTrue(warnings.contains { $0.background == "card" && $0.mode == .light }, "\(warnings)")
        XCTAssertTrue(warnings.contains { $0.background == "accent" }, "\(warnings)")
        XCTAssertFalse(warnings.contains { $0.background == "card" && $0.mode == .dark })
    }

    func testContrastRatioMatchesWCAG() {
        XCTAssertEqual(SkinColour(white: 0).contrast(with: SkinColour(white: 1)), 21, accuracy: 0.01)
        XCTAssertEqual(SkinColour(white: 0.5).contrast(with: SkinColour(white: 0.5)), 1, accuracy: 1e-9)
    }
}
