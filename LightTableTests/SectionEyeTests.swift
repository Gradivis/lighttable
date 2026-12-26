//
//  SectionEyeTests.swift
//  LightTableTests
//
//  EYE1: which panels carry an eye, which controls switch a hidden section back on, and the `develop.merge` it sends.
//

import XCTest

final class SectionEyeTests: XCTestCase {
    func testOnlyTheFourPanelsThatAreEngineSectionsHaveAnEye() {
        let eyed = LightroomLayout.table.map(\.id).filter { SectionEye.section(forPanel: $0) != nil }
        XCTAssertEqual(Set(eyed), ["lensCorrections", "lensBlur", "transform", "calibration"])
    }

    func testEveryControlInAnEyedPanelBelongsToItsSection() {
        for panel in LightroomLayout.table {
            guard let section = SectionEye.section(forPanel: panel.id) else { continue }
            for id in panel.ids { XCTAssertEqual(SectionEye.section(forControl: id), section, id) }
        }
        XCTAssertNil(SectionEye.section(forControl: "light.exposure"))
        XCTAssertNil(SectionEye.section(forControl: "vignette.amount"))
    }

    func testTheSwitchReadsAndChangesOnlyItsOwnSection() throws {
        let document = #"{"light":{"exposure":0.5},"disabled_sections":["detail"]}"#
        XCTAssertEqual(SectionEye.isOn("optics", document: document), true)
        XCTAssertEqual(SectionEye.isOn("detail", document: document), false)
        XCTAssertNil(SectionEye.isOn("optics", document: nil), "no document, no eye")
        XCTAssertNil(SectionEye.mergeParams("optics", on: true, document: document), "already on: nothing to send")

        let off = try XCTUnwrap(SectionEye.mergeParams("optics", on: false, document: document))
        let params = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(off.utf8)) as? [String: Any])
        let settings = try XCTUnwrap(params["settings"] as? [String: Any])
        XCTAssertEqual(settings["disabled_sections"] as? [String], ["detail", "optics"])
        XCTAssertEqual(settings.count, 1, "nothing but the switch: every value stays")

        let on = try XCTUnwrap(SectionEye.mergeParams("detail", on: true, document: document))
        let back = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(on.utf8)) as? [String: Any])
        XCTAssertEqual((back["settings"] as? [String: Any])?["disabled_sections"] as? [String], [])
    }
}
