//
//  ExportCreditsTests.swift
//  LightTableTests
//
//  E1m: each persona's credit record, kept under one preferences.json key (SET1) in an in-memory store,
//  and the resolver that turns a persona and a year into the ExportMetadata an export writes.
//

import LightTableKit
import XCTest

/// Two personas' credits for the tests, the same in every build.
enum ExampleCredits {
    static let records = [
        "dinidh": PersonaCredit(artistName: "Dinidh O'Brien", copyrightTemplate: "© {year} Dinidh O'Brien. All rights reserved. dinidh.com",
                                website: "dinidh.com"),
        "intrepid-libertine": PersonaCredit(artistName: "Intrepid Libertine",
                                            copyrightTemplate: "© {year} Intrepid Libertine. All rights reserved. https://intrepidlibertine.com",
                                            website: "https://intrepidlibertine.com"),
    ]
}

final class ExportCreditsTests: XCTestCase {
    private var defaults: PreferencesStore!

    override func setUp() {
        defaults = PreferencesStore(folder: nil)
    }

    /// The public build has no credit of its own, and writes none into a new preferences.json.
    func testANewFileHoldsNoCredit() throws {
        XCTAssertEqual(ExportCredits.records(in: defaults), [:])
        XCTAssertNil(defaults.object(forKey: ExportCredits.key))

        let folder = FileManager.default.testTemporaryDirectory.appending(path: "LightTableExportCredits/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = PreferencesStore(folder: folder)
        XCTAssertEqual(ExportCredits.records(in: store), [:])
        store.setUI(220, forKey: UISettings.tileSizeKey)
        let file = folder.appending(path: PreferencesStore.fileName)
        let json = try XCTUnwrap(JSONFile.read(file))
        XCTAssertNotNil(json[UISettings.preferencesKey], "the file is written")
        XCTAssertNil(json[ExportCredits.key])
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("All rights reserved"))
    }

    func testAStoredValueIsNeverReseededEvenWhenEmpty() {
        ExportCredits.save([:], in: defaults)
        XCTAssertEqual(ExportCredits.records(in: defaults), [:])
        let mine = ["dinidh": PersonaCredit(artistName: "Someone", copyrightTemplate: "{year} Someone", website: "")]
        ExportCredits.save(mine, in: defaults)
        XCTAssertEqual(ExportCredits.records(in: defaults), mine)
    }

    func testAnUnreadableValueGivesNoRecordsAndIsLeftAsItIs() {
        defaults.set("not a record", forKey: ExportCredits.key)
        XCTAssertEqual(ExportCredits.records(in: defaults), [:])
        XCTAssertEqual(defaults.string(ExportCredits.key), "not a record")
    }

    /// SET1: a credits value of another shape in preferences.json reads as none, is never seeded over, and stays.
    func testAnUnreadableValueInTheFileIsNeverSeededOver() throws {
        let folder = FileManager.default.testTemporaryDirectory.appending(path: "LightTableExportCredits/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: PreferencesStore.fileName)
        try Data(#"{"version": 1, "migratedFromDefaults": true, "migratedSettingsFromDefaults": true, "exportCredits": ["odd"]}"#.utf8).write(to: file)
        let before = try Data(contentsOf: file)
        let store = PreferencesStore(folder: folder)
        XCTAssertTrue(store.holdsUnreadable(ExportCredits.key))
        XCTAssertEqual(ExportCredits.records(in: store), [:])
        XCTAssertEqual(try Data(contentsOf: file), before, "left byte for byte")
    }

    func testTheResolverExpandsTheYearAndKeepsTheRestAsWritten() {
        let records = ExampleCredits.records
        XCTAssertEqual(ExportCredits.metadata(for: "dinidh", year: 2027, in: records),
                       ExportMetadata(artist: "Dinidh O'Brien", copyright: "© 2027 Dinidh O'Brien. All rights reserved. dinidh.com", website: "dinidh.com"))
        XCTAssertEqual(ExportCredits.metadata(for: "intrepid-libertine", year: 2026, in: records)?.copyright,
                       "© 2026 Intrepid Libertine. All rights reserved. https://intrepidlibertine.com")
        let twice = ["x": PersonaCredit(artistName: "A", copyrightTemplate: "{year}-{year}", website: "")]
        XCTAssertEqual(ExportCredits.metadata(for: "x", year: 2030, in: twice), ExportMetadata(artist: "A", copyright: "2030-2030", website: nil))
    }

    func testTheRealPersonaIdsResolveAndOthersDoNot() {
        ExportCredits.save(ExampleCredits.records, in: defaults)
        let records = ExportCredits.records(in: defaults)
        XCTAssertEqual(ExportCredits.metadata(for: "dinidh", year: 2026, in: records)?.artist, "Dinidh O'Brien")
        XCTAssertEqual(ExportCredits.metadata(for: "intrepid-libertine", year: 2026, in: records)?.website, "https://intrepidlibertine.com")
        for other in ["il", "other", "oth-er", "other-studio"] {
            XCTAssertNil(ExportCredits.metadata(for: other, year: 2026, in: records), other)
        }
    }

    func testNoRecordOrAnEmptyOneResolvesToNothing() {
        let records = ExampleCredits.records.merging(["blank": PersonaCredit(artistName: " ", copyrightTemplate: "", website: "\n")]) { $1 }
        XCTAssertNil(ExportCredits.metadata(for: "other", year: 2026, in: records))
        XCTAssertNil(ExportCredits.metadata(for: "someone-new", year: 2026, in: records))
        XCTAssertNil(ExportCredits.metadata(for: nil, year: 2026, in: records))
        XCTAssertNil(ExportCredits.metadata(for: "blank", year: 2026, in: records))
    }

    func testARecordRoundTripsThroughItsStoredForm() throws {
        let records = ["dinidh": PersonaCredit(artistName: "D", copyrightTemplate: "(c) {year} D", website: "d.example")]
        ExportCredits.save(records, in: defaults)
        let json = try XCTUnwrap(defaults.object(forKey: ExportCredits.key))
        let object = try XCTUnwrap(json as? [String: [String: String]])
        XCTAssertEqual(object["dinidh"], ["artistName": "D", "copyrightTemplate": "(c) {year} D", "website": "d.example"])
        XCTAssertEqual(ExportCredits.records(in: defaults), records)
    }
}
