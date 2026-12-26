//
//  LightroomLayoutTests.swift
//  LightTableTests
//
//  Dock slice: the editing panel's controls in Lightroom Classic's Develop panels (LightroomLayout), against the
//  LightCraft 0.22.0 control list: every control shown exactly once (AI Defringe never), Lightroom's order and names, the rest in Other.
//

import Foundation
import LightTableKit
import XCTest

final class LightroomLayoutTests: XCTestCase {
    private func fixture() throws -> ControlCatalogue {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "LightTableKit/Tests/LightTableKitTests/Fixtures/controls-0.22.0.json")
        return try ControlCatalogue.decode(Data(contentsOf: url))
    }

    private func control(_ id: String, _ section: String = "light") -> Control {
        Control(id: id, label: id, section: section, min: 0, max: 1, defaultValue: 0, step: 0.1, decimals: 1, track: "plain")
    }

    func testEveryControlOfTheCatalogueIsShownExactlyOnce() throws {
        let catalogue = try fixture()
        XCTAssertEqual(catalogue.controls.count, 126)
        let shown = LightroomLayout.panels(for: catalogue).flatMap(\.ids)
        XCTAssertEqual(shown.count, 118, "none lost, none twice; Profile's amount is shown on the Presets row instead, and HDR's seven nowhere")
        let hidden = catalogue.controls.map(\.id).filter(LightroomLayout.isHidden)
        XCTAssertEqual(hidden.count, 7)
        XCTAssertEqual(Set(shown).union(LightroomLayout.shownElsewhere).union(hidden), Set(catalogue.controls.map(\.id)))
    }

    func testTheTablePlacesEachIdOnceAndNothingItPlacesIsInvented() throws {
        let placed = LightroomLayout.table.flatMap(\.ids)
        XCTAssertEqual(placed.count, Set(placed).count, "no id in two places")
        let known = Set(try fixture().controls.map(\.id))
        XCTAssertEqual(placed.filter { !known.contains($0) }, [], "every id the table names is a real control")
    }

    func testThePanelsAreLightroomsInItsOrder() throws {
        let titles = LightroomLayout.panels(for: try fixture()).map(\.title)
        XCTAssertEqual(titles, ["Crop", "Basic", "Detail", "Tone Curve", "Color Mixer", "Color Grading", "Lens Corrections", "Lens Blur",
                                "Transform", "Effects", "Calibration"], "Crop and Straighten at the very top (Dinidh); nothing left over for Other")
        XCTAssertEqual(Set(LightroomLayout.table.map(\.id)).count, LightroomLayout.table.count)
    }

    func testBasicIsLaidOutAsInLightroom() throws {
        let catalogue = try fixture()
        let basic = try XCTUnwrap(LightroomLayout.panels(for: catalogue).first { $0.id == "basic" })
        XCTAssertEqual(basic.groups.map(\.title), ["Tone", "White Balance", "Presence", "Denoise"],
                       "Tone first; Profile only in Presets (2026-11-29); Denoise directly below the normal tools")
        XCTAssertEqual(basic.groups[3].ids, ["enhance.denoise"])
        XCTAssertEqual(basic.groups[3].key, "basic/denoise", "DN2: renamed, its favourite key kept")
        XCTAssertFalse(LightroomLayout.panels(for: catalogue).flatMap(\.ids).contains("profile.amount"),
                       "Profile's amount is on the Presets box's Profile row, neither in Basic nor in Other")
        XCTAssertNotNil(catalogue["profile.amount"], "the control stays registered for the Presets row")
        let crop = try XCTUnwrap(LightroomLayout.panels(for: catalogue).first)
        XCTAssertEqual(crop.id, "crop")
        XCTAssertEqual(crop.groups.map(\.title), ["Straighten"])
        XCTAssertEqual(crop.ids, ["crop.angle"])
        XCTAssertEqual(basic.groups[1].ids.compactMap { catalogue[$0]?.label }, ["Temp", "Tint"])
        XCTAssertEqual(basic.groups[0].ids.compactMap { catalogue[$0]?.label }, ["Exposure", "Contrast", "Highlights", "Shadows", "Whites", "Blacks"])
        XCTAssertEqual(basic.groups[2].ids.compactMap { catalogue[$0]?.label }, ["Texture", "Clarity", "Dehaze", "Vibrance", "Saturation"])
    }

    func testTheOtherPanelsSubHeadingsFollowLightroom() throws {
        let panels = Dictionary(uniqueKeysWithValues: LightroomLayout.panels(for: try fixture()).map { ($0.id, $0) })
        XCTAssertEqual(panels["colorMixer"]?.groups.map(\.title), ["Hue", "Saturation", "Luminance", "B&W Mix"])
        XCTAssertEqual(panels["colorGrading"]?.groups.map(\.title), ["Shadows", "Midtones", "Highlights", "Global", ""])
        XCTAssertEqual(panels["detail"]?.groups.map(\.title), ["Sharpening", "Noise Reduction", "Classic Grain"], "Classic Grain at the bottom of Detail")
        XCTAssertEqual(panels["effects"]?.groups.map(\.title), ["Post-Crop Vignetting"])
        XCTAssertEqual(panels["detail"]?.groups[0].ids, ["detail.sharpenAmount", "detail.sharpenRadius", "detail.sharpenDetail", "detail.sharpenMasking"])
    }

    /// HDR-HIDE: its sliders did nothing, so they are drawn nowhere: not in Other, and not from an order or a star kept earlier.
    func testHDRIsShownNowhereWhateverWasKept() throws {
        let catalogue = try fixture()
        let newer = ControlCatalogue(catalogue.controls + [control("hdr.future", "hdr")])
        let panels = LightroomLayout.panels(for: newer)
        XCTAssertFalse(panels.flatMap(\.ids).contains { $0.hasPrefix("hdr") })
        XCTAssertNotEqual(panels.last?.id, LightroomLayout.otherID)
        let saved = try XCTUnwrap(PanelOrder.Saved(json: ["panels": ["hdr", "detail", "basic"], "items": ["hdr/hdr": ["hdr.maxEv"]]]))
        let ordered = PanelOrder.apply(saved, to: panels)
        XCTAssertEqual(ordered.map(\.id).filter { ["hdr", "detail", "basic"].contains($0) }, ["detail", "basic"])
        XCTAssertEqual(Set(ordered.map(\.id)), Set(panels.map(\.id)))
        XCTAssertNil(LightroomLayout.favouritesPanel(keys: ["hdr/hdr"], in: ordered))
        XCTAssertNotNil(catalogue["hdr.sdrContrast"], "still a control, so a photo's or preset's value is read and named")
        let tone = try XCTUnwrap(EditCopyGroups.groups(for: catalogue).first { $0.id == "light" })
        XCTAssertTrue(tone.documentKeys.contains("hdr"), "copied with Basic tone, as before")
    }

    func testAControlTheTableDoesNotPlaceLandsInOther() throws {
        let catalogue = try fixture()
        XCTAssertNotEqual(LightroomLayout.panels(for: catalogue).last?.id, LightroomLayout.otherID, "every 0.22.0 control is placed")
        let newer = ControlCatalogue(catalogue.controls + [control("light.future"), control("brandNew.thing", "brandNew")])
        let other = try XCTUnwrap(LightroomLayout.panels(for: newer).last)
        XCTAssertEqual(other.id, LightroomLayout.otherID)
        XCTAssertEqual(other.ids, ["light.future", "brandNew.thing"], "in the catalogue's order")
    }

    func testIdsTheCatalogueDoesNotListAreSkippedAndEmptyPanelsGo() {
        let small = ControlCatalogue([control("light.exposure"), control("wb.tint", "color"), control("mystery")])
        let panels = LightroomLayout.panels(for: small)
        XCTAssertEqual(panels.map(\.id), ["basic", LightroomLayout.otherID])
        XCTAssertEqual(panels[0].groups.map(\.title), ["Tone", "White Balance"])
        XCTAssertEqual(panels[0].ids, ["light.exposure", "wb.tint"])
        XCTAssertEqual(panels[1].ids, ["mystery"])
        XCTAssertEqual(LightroomLayout.panels(for: ControlCatalogue([control("light.exposure")])).map(\.id), ["basic"], "no Other when all are placed")
    }

    func testResettingAPanelResetsItsControlsOnly() throws {
        let catalogue = try fixture()
        let basic = try XCTUnwrap(LightroomLayout.panels(for: catalogue).first { $0.id == "basic" })
        var edits = EditSettings()
        for id in ["wb.temp", "effects.clarity", "grain.amount"] { edits.set(try XCTUnwrap(catalogue[id]), to: 10) }
        XCTAssertTrue(edits.reset(ids: basic.ids), "Basic spans the catalogue's color, light and effects sections")
        XCTAssertEqual(Array(edits.overrides.keys), ["grain.amount"])
    }
}
