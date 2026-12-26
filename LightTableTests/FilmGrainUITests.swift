//
//  FilmGrainUITests.swift
//  LightTableTests
//
//  GRAIN1 G1d: the Film Grain row's model (FilmGrain.swift), the Classic Grain retitle, and a preset's Film Grain at
//  its Amount. The row writing lt:grain through EditSession is in EditHistorySessionTests (Film Grain section).
//

import LightTableKit
import XCTest

final class FilmGrainUITests: XCTestCase {
    func testClassicGrainIsRetitledAndKeepsItsKey() throws {
        let detail = try XCTUnwrap(LightroomLayout.table.first { $0.id == "detail" })
        let classic = try XCTUnwrap(detail.groups.last)
        XCTAssertEqual(classic.title, "Classic Grain")
        XCTAssertEqual(classic.key, "detail/grain", "a starred or moved Grain group is kept")
        XCTAssertEqual(LightroomLayout.classicGrainKey, classic.key)
        XCTAssertEqual(classic.ids, ["grain.amount", "grain.size", "grain.roughness"], "the engine's own grain, unchanged")
    }

    func testTheRowShowsDefaultsWhileOffAndItsOwnValuesWhenOn() {
        XCTAssertEqual(FilmGrainControls.all.map(\.label), ["Amount", "Size", "Roughness", "Colour", "Tone"])
        for control in FilmGrainControls.all {
            XCTAssertEqual(FilmGrainControls.value(control.id, of: nil), control.defaultValue)
        }
        let grain = GrainSettings(amount: 20, size: 30, roughness: 40, colour: 50, tone: -60, iso: 800, seed: 5)
        XCTAssertEqual(FilmGrainControls.all.map { FilmGrainControls.value($0.id, of: grain) }, [20, 30, 40, 50, -60])
        XCTAssertFalse(FilmGrainControls.all.contains { $0.id.hasPrefix("grain.") }, "never the engine's Classic Grain ids")
    }

    func testSwitchingOnMakesAFreshSeedAndChangesKeepIt() throws {
        XCTAssertNil(FilmGrainControls.set(FilmGrainControls.tone.id, to: 50, in: nil))
        XCTAssertNil(FilmGrainControls.setISO(3200, in: nil))
        XCTAssertNil(FilmGrainControls.set(FilmGrainControls.amount.id, to: 0, in: nil))
        let on = try XCTUnwrap(FilmGrainControls.set(FilmGrainControls.amount.id, to: 12.4, in: nil))
        XCTAssertEqual(on.amount, 12)
        XCTAssertNotEqual(on.seed, 0)
        let other = try XCTUnwrap(FilmGrainControls.set(FilmGrainControls.amount.id, to: 12, in: nil))
        XCTAssertNotEqual(on.seed, other.seed, "each photo its own pattern")
        let off = try XCTUnwrap(FilmGrainControls.set(FilmGrainControls.amount.id, to: 0, in: on))
        XCTAssertEqual(off.seed, on.seed, "Amount 0 once on keeps the settings and seed")
        XCTAssertEqual(FilmGrainControls.setISO(100, in: on)?.iso, 100)
    }

    func testAPresetsFilmGrainFollowsItsAmountAndNeverItsSeed() throws {
        let preset = try XCTUnwrap(GrainSettings.preset(["v": 1, "amount": 60, "size": 45, "roughness": 70, "colour": 40, "tone": 20, "iso": 3200]))
        let photo = GrainSettings(amount: 20, size: 25, roughness: 50, colour: 0, tone: 0, iso: 400, seed: 99)

        let full = try XCTUnwrap(preset.presetApplied(over: photo, amount: 100))
        XCTAssertEqual([full.amount, full.size, full.roughness, full.colour, full.tone], [60, 45, 70, 40, 20])
        XCTAssertEqual(full.iso, 3200)
        XCTAssertEqual(full.seed, 99, "the photo's own seed")

        let half = try XCTUnwrap(preset.presetApplied(over: photo, amount: 50))
        XCTAssertEqual([half.amount, half.size, half.roughness, half.colour, half.tone], [40, 35, 60, 20, 10])
        XCTAssertEqual(half.iso, 3200, "a choice is the preset's from half Amount up")
        XCTAssertEqual(try XCTUnwrap(preset.presetApplied(over: photo, amount: 40)).iso, 400)
        XCTAssertEqual(preset.presetApplied(over: photo, amount: 0), photo)

        XCTAssertNil(preset.presetApplied(over: nil, amount: 0), "at 0 a photo with none keeps none")
        let fresh = try XCTUnwrap(preset.presetApplied(over: nil, amount: 50))
        XCTAssertEqual(fresh.amount, 30, "from no grain (Amount 0) halfway to 60")
        XCTAssertNotEqual(fresh.seed, 0, "a fresh seed, never the preset's")
        XCTAssertEqual(try XCTUnwrap(preset.presetApplied(over: photo, amount: 200)).amount, 100, "past 100 % clamps")
    }
}
