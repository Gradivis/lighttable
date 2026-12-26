//
//  LastExportSettingsTests.swift
//  LightTableTests
//
//  208-E6: the Export sheet keeps its settings per photoshoot, in the photoshoot's own photoshoot.json, and opens with them.
//

import LightTableKit
import XCTest

@MainActor
final class LastExportSettingsTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTable208E6-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func record(_ extra: [String: Any] = [:], in folder: URL) throws {
        var json: [String: Any] = ["version": 1, "id": "shoot-x", "name": "X", "someoneElsesKey": ["a": 1]]
        json.merge(extra) { _, new in new }
        try JSONSerialization.data(withJSONObject: json).write(to: folder.appending(path: PhotoshootRecord.fileName))
    }

    private func model(_ files: [URL], remembersIn: URL?, forPrint: Bool = false) -> ExportSheetModel {
        ExportSheetModel(request: ExportAsk(files: files, persona: "dinidh", forPrint: forPrint),
                         preferences: PreferencesStore(folder: nil), year: 2031,
                         runner: { original, folder, settings, metadata, _ in
                             let target = folder.appending(path: original.deletingPathExtension().lastPathComponent + "." + settings.format.fileExtension)
                             return await FakeFinalExporter().export(original, to: target, expecting: nil, metadata: metadata)
                         }, calibrator: { _, _ in nil }, planDelay: .zero, remembersIn: remembersIn)
    }

    func testTheNextExportInThePhotoshootOpensWithTheLastSettings() async throws {
        let shoot = try folder("Shoot"), out = try folder("Out")
        try record(in: shoot)
        let photo = shoot.appending(path: "a.jpg")
        try Data([1, 2, 3]).write(to: photo)

        let first = model([photo], remembersIn: shoot)
        XCTAssertEqual(first.bitDepth, 8)
        XCTAssertTrue(first.fullSize, "nothing kept yet: the decided defaults")
        first.fullSize = false
        first.longEdgeText = "3000"
        first.quality = 90
        first.colourSpace = .displayP3
        first.chooseDestination(out)
        await first.run()

        let second = model([photo], remembersIn: shoot)
        XCTAssertEqual(second.format, .jpeg)
        XCTAssertEqual(second.bitDepth, 8)
        XCTAssertFalse(second.fullSize)
        XCTAssertEqual(second.longEdge, 3000)
        XCTAssertEqual(second.quality, 90)
        XCTAssertEqual(second.colourSpace, .displayP3)

        second.format = .tiff
        second.bitDepth = 16
        second.chooseDestination(out)
        await second.run()
        let third = model([photo], remembersIn: shoot)
        XCTAssertEqual(third.format, .tiff)
        XCTAssertEqual(third.bitDepth, 16)
        XCTAssertEqual(third.longEdge, 3000, "what was not changed stays")
    }

    func testAnotherPhotoshootAndANonPhotoshootExportKeepTheirOwn() async throws {
        let shoot = try folder("Shoot"), other = try folder("Other"), out = try folder("Out")
        try record(in: shoot)
        try record(in: other)
        let photo = shoot.appending(path: "a.jpg")
        try Data([1, 2, 3]).write(to: photo)
        let m = model([photo], remembersIn: shoot)
        m.format = .png
        m.chooseDestination(out)
        await m.run()

        XCTAssertEqual(model([photo], remembersIn: other).format, .jpeg, "another photoshoot starts from the defaults")
        XCTAssertEqual(model([photo], remembersIn: nil).format, .jpeg, "no photoshoot (a gallery's photos, the assistant): nothing read")
        XCTAssertEqual(model([photo], remembersIn: shoot, forPrint: true).format, .tiff, "Export for Print is fixed and reads nothing")
        XCTAssertNil(LastExportSettings.read(in: other))
    }

    func testWritingKeepsEveryOtherKeyAndAnUnreadableRecordIsNotUsed() throws {
        let shoot = try folder("Shoot")
        try record(["featured": "x.jpg", "lastExport": ["format": "png", "someFutureKey": 7]], in: shoot)
        XCTAssertNil(LastExportSettings.read(in: shoot), "a half-readable record is not half applied")

        let settings = LastExportSettings(format: .tiff, quality: 98, fullSize: false, longEdge: 3000, colourSpace: .adobeRGB, bitDepth: 16,
                                          compression: .lzw, addCredit: false, alsoLowRes: true)
        XCTAssertNil(LastExportSettings.write(settings, in: shoot))
        XCTAssertEqual(LastExportSettings.read(in: shoot), settings)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: shoot.appending(path: PhotoshootRecord.fileName))) as? [String: Any])
        XCTAssertEqual(json["featured"] as? String, "x.jpg")
        XCTAssertEqual((json["someoneElsesKey"] as? [String: Any])?["a"] as? Int, 1)
        XCTAssertEqual((json["lastExport"] as? [String: Any])?["someFutureKey"] as? Int, 7, "a key inside it this version does not know is kept")
        XCTAssertEqual(json["id"] as? String, "shoot-x")
    }

    func testAMissingRecordIsNotCreatedAndNothingBreaks() throws {
        let shoot = try folder("Bare")
        XCTAssertNil(LastExportSettings.read(in: shoot))
    }
}
