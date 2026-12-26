import XCTest
@testable import LightTableKit

final class EditPresetRenameTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "EditPresetRenameTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func write(_ text: String, _ name: String) throws { try Data(text.utf8).write(to: folder.appending(path: name)) }
    private func text(_ name: String) throws -> String { try String(contentsOf: folder.appending(path: name), encoding: .utf8) }
    private func listing() -> EditPresetListing { EditPresetLibrary.read(folder: folder) }
    private func preset(_ id: String) -> EditPreset { listing().presets.first { $0.id == id }! }

    private let pack = #"{"format":"lightcraft.preset","version":1,"presets":[{"id":"m-cool","name":"Meadow - Cool","group":"Meadow","settings":{"light":{"exposure":0.25}},"favorite":true,"builtin":false,"extra":"kept"},{"id":"m-warm","name":"Meadow - Warm","group":"Meadow","settings":{}}]}"#

    func testRenamingAPresetChangesOnlyItsNameAndKeepsIdFileAndEverythingElse() throws {
        try write(pack, "Meadow.lcpreset")
        try EditPresetRename.renamePreset(preset("m-cool"), to: "  Meadow - Ice  ", listing: listing())
        let after = listing()
        XCTAssertEqual(Set(after.presets.map(\.id)), ["m-cool", "m-warm"])
        XCTAssertEqual(preset("m-cool").name, "Meadow - Ice", "trimmed")
        XCTAssertEqual(preset("m-warm").name, "Meadow - Warm", "the other preset in the file is left alone")
        XCTAssertEqual(preset("m-cool").file.lastPathComponent, "Meadow.lcpreset", "the file keeps its name")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), ["Meadow.lcpreset"], "no copy, no temporary file")
        let json = try JSONSerialization.jsonObject(with: Data(try text("Meadow.lcpreset").utf8)) as! [String: Any]
        let first = (json["presets"] as! [[String: Any]])[0]
        XCTAssertEqual(first["extra"] as? String, "kept")
        XCTAssertEqual(first["favorite"] as? Bool, true)
        XCTAssertEqual(((first["settings"] as? [String: Any])?["light"] as? [String: Any])?["exposure"] as? Double, 0.25)
        XCTAssertEqual(json["format"] as? String, "lightcraft.preset")
    }

    func testANameAnotherPresetHasIsRefusedInAnyCaseAndNothingIsWritten() throws {
        try write(pack, "Meadow.lcpreset")
        try write(#"{"id":"solo","name":"Solo","settings":{}}"#, "solo.lcpreset")
        XCTAssertThrowsError(try EditPresetRename.renamePreset(preset("m-cool"), to: "solo", listing: listing())) {
            XCTAssertEqual($0 as? EditPresetRename.Failure, .nameTaken("solo"))
        }
        XCTAssertEqual(try text("Meadow.lcpreset"), pack)
    }

    func testAnEmptyNameIsRefusedAndTheSameNameWritesNothing() throws {
        try write(pack, "Meadow.lcpreset")
        XCTAssertThrowsError(try EditPresetRename.renamePreset(preset("m-cool"), to: "   ", listing: listing())) {
            XCTAssertEqual($0 as? EditPresetRename.Failure, .badName)
        }
        try EditPresetRename.renamePreset(preset("m-cool"), to: "Meadow - Cool", listing: listing())
        XCTAssertEqual(try text("Meadow.lcpreset"), pack, "byte for byte")
    }

    func testAChangeCaseOfItsOwnNameIsAllowed() throws {
        try write(pack, "Meadow.lcpreset")
        try EditPresetRename.renamePreset(preset("m-cool"), to: "meadow - cool", listing: listing())
        XCTAssertEqual(preset("m-cool").name, "meadow - cool")
    }

    func testAPresetChangedSinceItWasListedIsNotWrittenOver() throws {
        try write(pack, "Meadow.lcpreset")
        let stale = listing()
        let edited = pack.replacingOccurrences(of: "Meadow - Cool", with: "Renamed on the other Mac")
        try write(edited, "Meadow.lcpreset")
        XCTAssertThrowsError(try EditPresetRename.renamePreset(stale.presets.first { $0.id == "m-cool" }!, to: "Ice", listing: stale)) {
            XCTAssertEqual($0 as? EditPresetRename.Failure, .changedSince("Meadow.lcpreset"))
        }
        XCTAssertEqual(try text("Meadow.lcpreset"), edited)
    }

    func testAMissingFileIsReportedNotRecreated() throws {
        try write(pack, "Meadow.lcpreset")
        let stale = listing()
        try fm.removeItem(at: folder.appending(path: "Meadow.lcpreset"))
        XCTAssertThrowsError(try EditPresetRename.renamePreset(stale.presets[0], to: "Ice", listing: stale))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), [])
    }

    func testABareAndAListFileKeepTheirShape() throws {
        try write(#"{"id":"solo","name":"Solo","settings":{}}"#, "solo.lcpreset")
        try write(#"[{"id":"a","name":"A","settings":{}},{"id":"b","name":"B","settings":{}}]"#, "list.lcpreset")
        try EditPresetRename.renamePreset(preset("solo"), to: "Alone", listing: listing())
        try EditPresetRename.renamePreset(preset("b"), to: "Bee", listing: listing())
        XCTAssertTrue(try JSONSerialization.jsonObject(with: Data(try text("solo.lcpreset").utf8)) is [String: Any])
        XCTAssertTrue(try JSONSerialization.jsonObject(with: Data(try text("list.lcpreset").utf8)) is [Any])
        XCTAssertEqual(listing().presets.map(\.name).sorted(), ["A", "Alone", "Bee"])
    }

    // MARK: Families

    func testRenamingAFamilyWritesOnlyTheFilesThatHoldIt() throws {
        try write(pack, "Meadow.lcpreset")
        try write(#"{"id":"m-extra","name":"Extra","group":"Meadow","settings":{}}"#, "extra.lcpreset")
        let other = #"{"id":"f1","name":"Film","group":"Fernhill","settings":{}}"#
        try write(other, "film.lcpreset")
        let written = try EditPresetRename.renameFamily("Meadow", to: "Mead", listing: listing())
        XCTAssertEqual(Set(written.map(\.lastPathComponent)), ["Meadow.lcpreset", "extra.lcpreset"])
        XCTAssertEqual(try text("film.lcpreset"), other, "another family's file is not touched")
        let after = listing()
        XCTAssertEqual(Set(after.presets.filter { $0.group == "Mead" }.map(\.id)), ["m-cool", "m-warm", "m-extra"])
        XCTAssertEqual(after.presets.count, 4)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: folder.path)), ["Meadow.lcpreset", "extra.lcpreset", "film.lcpreset"])
    }

    func testTheDefaultFamilyGetsItsNameWrittenIn() throws {
        try write(#"{"id":"solo","name":"Solo","settings":{}}"#, "solo.lcpreset")
        try EditPresetRename.renameFamily(EditPresetLibrary.defaultGroup, to: "Mine", listing: listing())
        XCTAssertEqual(preset("solo").group, "Mine")
    }

    func testAFamilyCannotTakeAnotherFamilysNameButMayChangeItsCase() throws {
        try write(pack, "Meadow.lcpreset")
        try write(#"{"id":"f1","name":"Film","group":"Fernhill","settings":{}}"#, "film.lcpreset")
        XCTAssertThrowsError(try EditPresetRename.renameFamily("Meadow", to: "FERNHILL", listing: listing())) {
            XCTAssertEqual($0 as? EditPresetRename.Failure, .nameTaken("FERNHILL"))
        }
        XCTAssertEqual(try text("Meadow.lcpreset"), pack)
        try EditPresetRename.renameFamily("Meadow", to: "MEADOW", listing: listing())
        XCTAssertEqual(preset("m-cool").group, "MEADOW")
    }

    func testOneUnreadableFileStopsTheWholeFamilyBeforeAnythingIsWritten() throws {
        try write(pack, "Meadow.lcpreset")
        try write(#"{"id":"m-extra","name":"Extra","group":"Meadow","settings":{}}"#, "z.lcpreset")
        let stale = listing()
        try write("{ broken", "z.lcpreset")
        XCTAssertThrowsError(try EditPresetRename.renameFamily("Meadow", to: "Mead", listing: stale))
        XCTAssertEqual(try text("Meadow.lcpreset"), pack, "the readable file was not written either")
    }
}
