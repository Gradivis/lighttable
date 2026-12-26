//
//  CollageTrayTests.swift
//  LightTableTests
//
//  COL-M3: the collage tray. Finals added from any photoshoot's Finals grid, each once, kept in preferences.json across
//  launches with keys this version does not know, never written over a newer tray; a final whose file has gone is kept
//  but not used; a collage started from the tray. Temporary folders only; nothing is deleted.
//

import CollageKit
import XCTest

@MainActor
final class CollageTrayTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/compat", directoryHint: .isDirectory)

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableCollageTrayTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func settings() throws -> URL {
        let folder = root.appending(path: "Settings-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func shoot(_ name: String, finals files: [String]) throws -> Photoshoot {
        let folder = root.appending(path: "Studio/\(name)", directoryHint: .isDirectory)
        let finals = folder.appending(path: "Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
        for file in files {
            let url = finals.appending(path: file)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([0xFF, 0xD8]).write(to: url)
        }
        let record = PhotoshootRecord(id: "id-\(name)", name: name, kind: .portfolio, persona: "fx", client: nil, created: .now,
                                      finalsPath: finals.path, photoDumpPath: root.appending(path: "Bench/\(name)").path,
                                      backups: [], galleries: [])
        try record.write(in: folder)
        return Photoshoot(folder: folder, record: record)
    }

    private func source(_ shoot: String, _ final: String) -> CollageSource { CollageSource(photoshoot: "id-\(shoot)", final: final) }

    // MARK: Adding, removing, clearing

    func testAddingKeepsTheOrderAndEachFinalOnce() throws {
        let tray = CollageTray(store: PreferencesStore(folder: nil))
        tray.add([source("A", "1.jpg"), source("A", "2.jpg"), source("A", "1.jpg")])
        tray.add([source("B", "1.jpg"), source("A", "2.jpg")])
        XCTAssertEqual(tray.items, [source("A", "1.jpg"), source("A", "2.jpg"), source("B", "1.jpg")])
        tray.remove(source("A", "2.jpg"))
        XCTAssertEqual(tray.items, [source("A", "1.jpg"), source("B", "1.jpg")])
        tray.clear()
        XCTAssertEqual(tray.items, [])
    }

    func testTheTrayLastsAcrossLaunchesAndSoDoRemoveAndClear() throws {
        let folder = try settings()
        CollageTray(store: PreferencesStore(folder: folder)).add([source("A", "1.jpg"), source("B", "Sub/2.jpg")])
        let again = CollageTray(store: PreferencesStore(folder: folder))
        XCTAssertEqual(again.items, [source("A", "1.jpg"), source("B", "Sub/2.jpg")])

        again.remove(source("A", "1.jpg"))
        XCTAssertEqual(CollageTray(store: PreferencesStore(folder: folder)).items, [source("B", "Sub/2.jpg")])

        again.clear()
        XCTAssertEqual(CollageTray(store: PreferencesStore(folder: folder)).items, [])
        let file = try XCTUnwrap(JSONFile.read(folder.appending(path: PreferencesStore.fileName)))
        let stored = try XCTUnwrap(file[CollageTray.preferencesKey] as? [String: Any])
        XCTAssertEqual(stored["version"] as? Int, 1)
        XCTAssertEqual((stored["items"] as? [Any])?.count, 0)
    }

    func testOnlyJPEGFinalsAreAddedByTheirPathInTheFinalsFolder() {
        let finals = URL(fileURLWithPath: "/Studio/A/Finals", isDirectory: true)
        let files = ["1.jpg", "Sub/2.JPEG", "3.png", "4.mov"].map { finals.appending(path: $0) }
        XCTAssertEqual(CollageTray.sources(files, photoshoot: "id-A", finalsFolder: finals), [source("A", "1.jpg"), source("A", "Sub/2.JPEG")])
    }

    // MARK: What the Collages view can use

    func testAFinalWhoseFileHasGoneIsKeptButNotUsed() throws {
        let a = try shoot("A", finals: ["1.jpg", "Sub/2.jpg"])
        XCTAssertEqual(CollageTray.availability(of: source("A", "1.jpg"), in: [a]), .ready(URL(fileURLWithPath: a.record.finalsPath).appending(path: "1.jpg")))
        XCTAssertEqual(CollageTray.availability(of: source("A", "Gone.jpg"), in: [a]), .gone)
        XCTAssertEqual(CollageTray.availability(of: source("Other", "1.jpg"), in: [a]), .notOffered)

        let tray = CollageTray(store: PreferencesStore(folder: nil))
        tray.add([source("A", "Gone.jpg"), source("A", "1.jpg"), source("Other", "1.jpg"), source("A", "Sub/2.jpg")])
        XCTAssertEqual(tray.items.count, 4, "nothing leaves the tray by itself")
        XCTAssertEqual(CollageTray.usable(tray.items, in: [a]), [source("A", "1.jpg"), source("A", "Sub/2.jpg")])
    }

    func testACollageStartsFromTheTrayInTheFirstLayoutWithRoomForItsFinals() throws {
        let a = try shoot("A", finals: ["1.jpg", "2.jpg"]), b = try shoot("B", finals: ["1.jpg"])
        let three = [source("A", "1.jpg"), source("A", "Gone.jpg"), source("B", "1.jpg"), source("A", "2.jpg")]
        let doc = try XCTUnwrap(CollageTray.document(from: three, in: [a, b]))
        XCTAssertEqual(doc.recipe.layoutID, "triptych-portrait")
        XCTAssertEqual(doc.sources, [source("A", "1.jpg"), source("B", "1.jpg"), source("A", "2.jpg")])
        XCTAssertEqual(doc.photoshoots, ["id-A", "id-B"])

        XCTAssertEqual(CollageTray.document(from: [source("A", "1.jpg")], in: [a])?.recipe.layoutID, "diptych-portrait")
        XCTAssertNil(CollageTray.document(from: [source("A", "Gone.jpg")], in: [a]), "nothing usable starts nothing")

        let many = try shoot("Many", finals: (1...14).map { "\($0).jpg" })
        let fourteen = (1...14).map { source("Many", "\($0).jpg") }
        let big = try XCTUnwrap(CollageTray.document(from: fourteen, in: [many]))
        XCTAssertEqual(big.recipe.layoutID, "grid12-portrait")
        XCTAssertEqual(big.sources, fourteen.prefix(12).map(Optional.some), "the largest layout, filled in the tray's order")
    }

    // MARK: Stored data

    func testTheFixtureReadsEachFinalOnceAndARewriteKeepsWhatThisVersionDoesNotKnow() throws {
        let folder = try settings()
        try fm.copyItem(at: fixtures.appending(path: "alpha-col-m3/preferences.json"), to: folder.appending(path: PreferencesStore.fileName))
        let tray = CollageTray(store: PreferencesStore(folder: folder))
        XCTAssertEqual(tray.items, [source("Lisbon", "Lisbon 1.jpg"), source("Porto", "Sub/Porto 2.jpg")])

        tray.add([source("Faro", "Faro 1.jpg")])
        let file = try XCTUnwrap(JSONFile.read(folder.appending(path: PreferencesStore.fileName)))
        let stored = try XCTUnwrap(file[CollageTray.preferencesKey] as? [String: Any])
        XCTAssertEqual(stored["futureTrayKey"] as? String, "kept")
        let items = try XCTUnwrap(stored["items"] as? [[String: Any]])
        XCTAssertEqual(items.map { $0["final"] as? String }, ["Lisbon 1.jpg", "Sub/Porto 2.jpg", "Faro 1.jpg"])
        XCTAssertEqual(items[0]["addedBy"] as? String, "a newer LightTable")
        XCTAssertEqual(CollageTray(store: PreferencesStore(folder: folder)).items.count, 3)
    }

    func testATrayFromANewerLightTableReadsEmptyAndIsNeverWrittenOver() throws {
        let folder = try settings()
        let newer: [String: Any] = ["version": 1, CollageTray.preferencesKey: ["version": 2, "items": [["photoshoot": "id-A", "final": "1.jpg"]]]]
        try JSONSerialization.data(withJSONObject: newer).write(to: folder.appending(path: PreferencesStore.fileName))
        let tray = CollageTray(store: PreferencesStore(folder: folder))
        XCTAssertFalse(tray.writable)
        XCTAssertEqual(tray.items, [])
        tray.add([source("B", "1.jpg")])
        XCTAssertEqual(tray.items, [source("B", "1.jpg")], "kept until LightTable quits")
        let stored = try XCTUnwrap(JSONFile.read(folder.appending(path: PreferencesStore.fileName))?[CollageTray.preferencesKey] as? [String: Any])
        XCTAssertEqual(stored["version"] as? Int, 2)
        XCTAssertEqual((stored["items"] as? [[String: Any]])?.first?["final"] as? String, "1.jpg")
    }
}
