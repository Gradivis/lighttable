//
//  PhotoshootSortSliceSixTests.swift
//  LightTableTests
//
//  Slice S6: the photoshoot pages' sort (latest update by default, name, date of shoot), the date of shoot a record keeps,
//  and the words that moved (Import from SD/folder…, the tag hint as a tooltip, the settings page order).
//

import XCTest

@MainActor
final class PhotoshootSortSliceSixTests: XCTestCase {
    private func sixShoot(_ name: String, day: String? = nil) -> Photoshoot {
        var json: [String: Any] = ["id": name, "name": name]
        if let day { json["shootDay"] = day }
        return Photoshoot(folder: URL(fileURLWithPath: "/tmp/\(name)"), record: PhotoshootRecord(json: json))
    }

    private func sixSource(_ file: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appending(path: file), encoding: .utf8)
    }

    func testSixDefaultSortIsLatestUpdate() {
        XCTAssertEqual(PhotoshootSort.initial, .latest)
        XCTAssertEqual(PhotoshootSort.allCases.map(\.label), ["Latest update", "Name", "Photoshoot date"])
    }

    func testSixLatestUpdateNewestFirstThenName() {
        let a = sixShoot("A"), b = sixShoot("B"), c = sixShoot("C")
        let when: [String: TimeInterval] = ["A": 100, "B": 300, "C": 100]
        let out = PhotoshootSort.latest.sorted([a, b, c]) { Date(timeIntervalSince1970: when[$0.record.name]!) }
        XCTAssertEqual(out.map(\.record.name), ["B", "A", "C"])
    }

    func testSixNameSortIsNaturalOrder() {
        let out = PhotoshootSort.name.sorted([sixShoot("Shoot 10"), sixShoot("Shoot 2")]) { _ in .now }
        XCTAssertEqual(out.map(\.record.name), ["Shoot 2", "Shoot 10"])
    }

    func testSixShootDateNewestFirstUndatedFallBackToLatestUpdate() {
        let old = sixShoot("Old", day: "2026-01-05"), recent = sixShoot("Recent", day: "2026-11-01"), undated = sixShoot("Undated")
        let updated = ShootDay.date("2026-06-01")!
        let out = PhotoshootSort.shootDate.sorted([old, undated, recent]) { _ in updated }
        XCTAssertEqual(out.map(\.record.name), ["Recent", "Undated", "Old"])
    }

    func testSixShootDayParsingRejectsNonsense() {
        XCTAssertNil(PhotoshootRecord(json: ["id": "x", "name": "x"]).shootDay)
        XCTAssertEqual(PhotoshootRecord(json: ["id": "x", "name": "x", "shootDay": "2026-11-15"]).shootDay, "2026-11-15")
        XCTAssertNil(PhotoshootRecord(json: ["id": "x", "name": "x", "shootDay": "2026-13-45"]).shootDay)
        XCTAssertNil(ShootDay.date("yesterday"))
        XCTAssertEqual(ShootDay.string(ShootDay.date("2026-02-28")!), "2026-02-28")
    }

    func testSixMostCommonCaptureDayTiesGoToEarliest() {
        XCTAssertEqual(ShootDay.mostCommon(of: ["2026-11-02", "2026-11-01", "2026-11-02", "bad"]), "2026-11-02")
        XCTAssertEqual(ShootDay.mostCommon(of: ["2026-11-02", "2026-11-01"]), "2026-11-01")
        XCTAssertNil(ShootDay.mostCommon(of: []))
    }

    func testSixSetShootDayKeepsOtherKeys() throws {
        let folder = FileManager.default.testTemporaryDirectory.appending(path: "six-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: PhotoshootRecord.fileName)
        try JSONSerialization.data(withJSONObject: ["version": 1, "id": "s", "name": "S", "keepMe": "yes"]).write(to: url)
        XCTAssertNil(PhotoshootRecord.setShootDay("2026-11-15", in: folder))
        let back = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        XCTAssertEqual(back?["shootDay"] as? String, "2026-11-15")
        XCTAssertEqual(back?["keepMe"] as? String, "yes")
        XCTAssertEqual(PhotoshootRecord.read(url)?.shootDay, "2026-11-15")
    }

    func testSixImportWordsAndSettingsOrder() throws {
        XCTAssertEqual(PhotoshootIngestWords.ingestAnotherCard, "Import from SD/folder…")
        let settings = try sixSource("LightTable/Views/PhotoshootSettingsPanel.swift")
        XCTAssertFalse(settings.lowercased().contains("only the buttons here"))
        let backup = settings.range(of: "                backup\n"), folders = settings.range(of: "                folders\n")
        XCTAssertNotNil(backup)
        XCTAssertNotNil(folders)
        if let backup, let folders { XCTAssertLessThan(backup.lowerBound, folders.lowerBound) }
    }

    func testSixTagHintIsATooltipNotHeaderText() throws {
        let home = try sixSource("LightTable/Views/HomeView.swift")
        XCTAssertFalse(home.contains("Text(\"Add tags in a gallery's Settings"))
        XCTAssertTrue(home.contains("Add tags in a gallery's Settings to filter by kind of photoshoot."))
    }
}
