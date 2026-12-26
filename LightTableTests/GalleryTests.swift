//
//  GalleryTests.swift
//  LightTableTests
//
//  The sidecar round trip, subfolder-to-tab discovery and the cull's persistence, all against throwaway folders in
//  the temporary directory.
//

import XCTest

final class GalleryTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.testTemporaryDirectory.appending(path: "LightTableTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func touch(_ path: String) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0xFF, 0xD8, 0xFF]).write(to: url)
    }

    private func sidecar() throws -> [String: Any] {
        let data = try Data(contentsOf: root.appending(path: Gallery.sidecarName))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func listing() throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted()
    }

    // MARK: Folder reading

    func testSubfoldersBecomeTabsAfterAllWhenSomePhotosAreLoose() throws {
        for path in ["cover.jpg", "Ceremony/b.jpg", "Ceremony/a10.jpg", "Ceremony/a2.jpg", "Portraits/Family/f.png",
                     "Getting Ready/g.heic", ".hidden.jpg", "notes.txt", "clip.mov", "Ceremony/.DS_Store", ".git/x.jpg"] {
            try touch(path)
        }
        let photos = FolderScan.photos(in: root)
        XCTAssertEqual(photos.map(\.id), ["cover.jpg", "Ceremony/a2.jpg", "Ceremony/a10.jpg", "Ceremony/b.jpg",
                                          "Getting Ready/g.heic", "Portraits/Family/f.png"])
        let sets = FolderScan.sets(of: photos)
        XCTAssertEqual(sets.map(\.label), ["All", "Ceremony", "Getting Ready", "Portraits / Family"])
        XCTAssertNil(sets[0].key)
        XCTAssertEqual(photos.filter(sets[1].contains).count, 3)
        XCTAssertEqual(photos.filter(sets[0].contains).count, 6)
    }

    func testNoAllTabWithoutLoosePhotosAndNoTabsForAFlatFolder() throws {
        try touch("Morning/a.jpg")
        try touch("Evening/b.jpg")
        XCTAssertEqual(FolderScan.sets(of: FolderScan.photos(in: root)).map(\.label), ["Evening", "Morning"])

        let flat = root.appending(path: "Morning")
        XCTAssertEqual(FolderScan.sets(of: FolderScan.photos(in: flat)), [.all])
    }

    func testReadsEveryPhotoTypeAndSkipsTheRest() throws {
        for name in ["a.jpg", "b.jpeg", "c.png", "d.heic", "e.tif", "f.tiff", "g.webp", "h.HEIC", "i.gif", "j.cr3", "k.pdf", "gallery.json"] {
            try touch(name)
        }
        XCTAssertEqual(Set(FolderScan.photos(in: root).map(\.id)), ["a.jpg", "b.jpeg", "c.png", "d.heic", "e.tif", "f.tiff", "g.webp", "h.HEIC", "j.cr3"])
    }

    func testScanningAThousandPhotosIsQuick() throws {
        for set in 0..<4 {
            for index in 0..<400 { try touch("Set \(set)/IMG_\(index).jpg") }
        }
        let start = Date()
        let photos = FolderScan.photos(in: root)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(photos.count, 1600)
        XCTAssertLessThan(elapsed, 2, "scanning 1600 photos took \(elapsed)s")
    }

    // MARK: Sidecar

    func testOpeningAFolderWritesNothing() throws {
        try touch("a.jpg")
        let before = try listing()
        _ = Gallery(folder: root)
        XCTAssertEqual(try listing(), before)
    }

    func testRoundTripKeepsUnknownFields() throws {
        try touch("a.jpg")
        try touch("Set/b.jpg")
        let original: [String: Any] = [
            "name": "Test",
            "persona": "someone",
            "pool": ["x", "y"],
            "notes": ["a": "keep this"],
            "publish": ["state": "dev", "last_run": "2026-11-01"],
            "photos": ["a.jpg": ["rating": 2, "caption": "kept"], "gone.jpg": ["caption": "also kept"]],
        ]
        try JSONSerialization.data(withJSONObject: original).write(to: root.appending(path: Gallery.sidecarName))

        let gallery = Gallery(folder: root)
        XCTAssertEqual(gallery.name, "Test")
        XCTAssertEqual(gallery.state, .dev)
        XCTAssertEqual(gallery.mark("a.jpg").rating, 2)
        gallery.name = "Renamed"
        gallery.setRating(0, for: ["a.jpg"])
        gallery.save()

        let saved = try sidecar()
        XCTAssertEqual(saved["name"] as? String, "Renamed")
        XCTAssertEqual(saved["persona"] as? String, "someone")
        XCTAssertEqual(saved["pool"] as? [String], ["x", "y"])
        XCTAssertEqual((saved["notes"] as? [String: String])?["a"], "keep this")
        XCTAssertEqual((saved["publish"] as? [String: Any])?["last_run"] as? String, "2026-11-01")
        let photos = try XCTUnwrap(saved["photos"] as? [String: [String: Any]])
        XCTAssertEqual(photos["a.jpg"]?["caption"] as? String, "kept")
        XCTAssertNil(photos["a.jpg"]?["rating"])
        XCTAssertEqual(photos["gone.jpg"]?["caption"] as? String, "also kept")
        XCTAssertNil(saved["order"], "no automatic writes: the order is written only after the user reorders")
        XCTAssertEqual(saved["contract_version"] as? Int, 1)
    }

    func testSaveKeepsFieldsAnotherToolWroteMeanwhile() throws {
        try touch("a.jpg")
        let gallery = Gallery(folder: root)
        gallery.save()
        var onDisk = try sidecar()
        onDisk["delivery"] = "proton"
        try JSONSerialization.data(withJSONObject: onDisk).write(to: root.appending(path: Gallery.sidecarName))

        gallery.setRating(4, for: ["a.jpg"])
        gallery.save()
        XCTAssertEqual(try sidecar()["delivery"] as? String, "proton")
    }

    func testSavingTouchesOnlyTheSidecar() throws {
        try touch("a.jpg")
        try touch("Set/b.jpg")
        let before = try listing()
        let gallery = Gallery(folder: root)
        gallery.setRating(3, for: ["a.jpg"])
        gallery.save()
        XCTAssertEqual(try listing(), (before + [Gallery.sidecarName]).sorted())
    }

    // MARK: Cull

    func testRatingsAndFlagsPersist() throws {
        for name in ["a.jpg", "b.jpg", "Set/c.jpg"] { try touch(name) }
        let gallery = Gallery(folder: root)
        gallery.setRating(5, for: ["a.jpg", "Set/c.jpg"])
        gallery.toggleFlag(.pick, for: ["a.jpg"])
        gallery.toggleFlag(.reject, for: ["b.jpg"])
        gallery.photos = gallery.photos.reversed()
        gallery.save()

        let saved = try XCTUnwrap(try sidecar()["photos"] as? [String: [String: Any]])
        XCTAssertEqual(saved["a.jpg"]?["rating"] as? Int, 5)
        XCTAssertEqual(saved["a.jpg"]?["flag"] as? String, "pick")
        XCTAssertEqual(saved["b.jpg"]?["flag"] as? String, "reject")
        XCTAssertNil(saved["b.jpg"]?["rating"])

        let reopened = Gallery(folder: root)
        XCTAssertEqual(reopened.mark("a.jpg"), PhotoMark(rating: 5, flag: .pick))
        XCTAssertEqual(reopened.mark("b.jpg"), PhotoMark(rating: 0, flag: .reject))
        XCTAssertEqual(reopened.mark("Set/c.jpg"), PhotoMark(rating: 5, flag: nil))
        XCTAssertEqual(reopened.photos.map(\.id), ["Set/c.jpg", "b.jpg", "a.jpg"])

        reopened.setRating(0, for: ["a.jpg", "Set/c.jpg"])
        reopened.clearFlag(for: ["a.jpg", "b.jpg"])
        reopened.save()
        XCTAssertNil(try sidecar()["photos"])
    }

    func testFlagTogglesOffWhenEveryTargetHasIt() throws {
        for name in ["a.jpg", "b.jpg"] { try touch(name) }
        let gallery = Gallery(folder: root)
        gallery.toggleFlag(.pick, for: ["a.jpg"])
        gallery.toggleFlag(.pick, for: ["a.jpg", "b.jpg"])
        XCTAssertEqual(gallery.mark("b.jpg").flag, .pick)
        gallery.toggleFlag(.pick, for: ["a.jpg", "b.jpg"])
        XCTAssertNil(gallery.mark("a.jpg").flag)
        gallery.toggleFlag(.reject, for: ["a.jpg"])
        XCTAssertEqual(gallery.mark("a.jpg").flag, .reject)
    }
}
