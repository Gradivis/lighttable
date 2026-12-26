import XCTest
@testable import LightTableKit

/// LRPRESET-REMOVE: the file side of deleting presets. "The Trash" is a folder in this run's temporary folder.
final class EditPresetRemoveTests: XCTestCase {
    private var folder: URL!
    private var trash: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let run = fm.testTemporaryDirectory.appending(path: "EditPresetRemoveTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        folder = run.appending(path: "Presets", directoryHint: .isDirectory)
        trash = run.appending(path: "Trash", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
    }

    private func write(_ text: String, _ name: String) throws { try Data(text.utf8).write(to: folder.appending(path: name)) }
    private func listing() -> EditPresetListing { EditPresetLibrary.read(folder: folder) }
    private func toTrash(_ url: URL) throws { try fm.moveItem(at: url, to: trash.appending(path: url.lastPathComponent)) }

    private let pack = #"{"format":"lightcraft.preset","version":1,"presets":[{"id":"m-cool","name":"Meadow - Cool","group":"Meadow","settings":{},"extra":"kept"},{"id":"m-warm","name":"Meadow - Warm","group":"Meadow/Warm","settings":{}}]}"#

    func testAPresetOutOfAPackKeepsTheRestOfTheFileAndTrashesTheWholeFileAsItWas() throws {
        try write(pack, "Meadow.lcpreset")
        let plan = try XCTUnwrap(EditPresetRemove.plan([.preset("m-warm")], listing: listing(), builtIn: []))
        let outcome = try EditPresetRemove.remove(plan) { try toTrash($0) }
        XCTAssertEqual(outcome.removed, 1)
        XCTAssertEqual(outcome.rewritten.map(\.lastPathComponent), ["Meadow.lcpreset"])
        XCTAssertEqual(listing().presets.map(\.id), ["m-cool"])
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: "Meadow.lcpreset"))) as! [String: Any]
        XCTAssertEqual(json["format"] as? String, "lightcraft.preset")
        XCTAssertEqual((json["presets"] as! [[String: Any]])[0]["extra"] as? String, "kept", "every other key stays")
        let before = trash.appending(path: "Meadow\(EditPresetRemove.backupSuffix).lcpreset")
        XCTAssertEqual(try String(contentsOf: before, encoding: .utf8), pack, "the file as it was, in the Trash")
    }

    func testAFamilyTakesItsNestedFamiliesAndABarePresetFileGoesWhole() throws {
        try write(pack, "Meadow.lcpreset")
        try write(#"{"id":"solo","name":"Solo","group":"Meadow/Solo","settings":{}}"#, "solo.lcpreset")
        try write(#"[{"id":"other","name":"Other","group":"Meadows","settings":{}}]"#, "other.lcpreset")
        let plan = try XCTUnwrap(EditPresetRemove.plan([.family("Meadow")], listing: listing(), builtIn: []))
        XCTAssertEqual(Set(plan.presets.map(\.id)), ["m-cool", "m-warm", "solo"], "\"Meadows\" is another family")
        let outcome = try EditPresetRemove.remove(plan) { try toTrash($0) }
        XCTAssertEqual(Set(outcome.trashed.map(\.lastPathComponent)), ["Meadow.lcpreset", "solo.lcpreset"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), ["other.lcpreset"])
    }

    func testBuiltInPresetsAreNeverPlanned() throws {
        try write(pack, "Example.lcpreset")
        XCTAssertNil(EditPresetRemove.plan([.family("Meadow")], listing: listing(), builtIn: ["Example.lcpreset"]))
    }

    func testAFileChangedSinceItWasListedStopsEverything() throws {
        try write(pack, "Meadow.lcpreset")
        try write(#"{"id":"solo","name":"Solo","group":"Meadow","settings":{}}"#, "solo.lcpreset")
        let plan = try XCTUnwrap(EditPresetRemove.plan([.family("Meadow")], listing: listing(), builtIn: []))
        try write(#"{"id":"solo-2","name":"Solo","group":"Meadow","settings":{}}"#, "solo.lcpreset")
        XCTAssertThrowsError(try EditPresetRemove.remove(plan) { try toTrash($0) }) {
            XCTAssertEqual($0 as? EditPresetRemove.Failure, .changedSince("solo.lcpreset"))
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: trash.path), [])
        XCTAssertEqual(listing().presets.count, 3)
    }
}
