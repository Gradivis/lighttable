//
//  RafOneTests.swift
//  LightTableTests
//
//  RAF1: Fujifilm RAF gaps. Camera RAW in galleries and Open With, the film simulation in the photo's info, and the
//  X-T2 camera profile LightTable ships into the engine's own (here temporary) config folder.
//

import ImageIO
import LightTableKit
import XCTest

final class RafOneTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: LightTestRunRoot.path).appending(path: "lt-raf1-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func raf() throws -> URL {
        let path = ProcessInfo.processInfo.environment["LT_RAF_SAMPLE"] ?? TestSamples.folder + "/lt-raf-sample/DSCF6996.RAF"
        try XCTSkipUnless(fm.fileExists(atPath: path), "no sample at \(path)")
        return URL(fileURLWithPath: path)
    }

    private func touch(_ path: String) throws {
        let url = root.appending(path: path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0xFF, 0xD8, 0xFF]).write(to: url)
    }

    // MARK: Galleries and Open With

    func testAGalleryListsRawsOnceAndNeverASuperDenoiseResult() throws {
        for name in ["a.RAF", "b.raf", "b.jpg", "Set/c.CR2", "Set/c.JPG", "Set/d.nef", "e.dng", "e.superdenoise.dng", "f.arw"] {
            try touch(name)
        }
        XCTAssertEqual(Set(FolderScan.photos(in: root).map(\.id)), ["a.RAF", "b.jpg", "Set/c.JPG", "Set/d.nef", "e.dng", "f.arw"])
    }

    func testPublishSkipsLoneRawsAndSaysHowMany() throws {
        for name in ["a.RAF", "b.raf", "b.jpg", "c.jpg", "d.nef", "e.arw"] { try touch(name) }
        let gallery = Gallery(folder: root)
        gallery.setFlag(.reject, for: ["e.arw"])
        XCTAssertEqual(Set(gallery.photos.map(\.id)), ["a.RAF", "b.jpg", "c.jpg", "d.nef", "e.arw"], "lone RAWs still show locally")
        XCTAssertEqual(PublishPlan.items(of: gallery).map(\.photo.id), ["b.jpg", "c.jpg"])
        XCTAssertEqual(PublishPlan.skippedRaws(of: gallery), 2, "the rejected RAW is a reject, not a skip")
        XCTAssertEqual(PublishPlan.rawSkipNote(gallery), "2 RAW photos without a JPEG were not published.")
        gallery.setFlag(.reject, for: ["d.nef"])
        XCTAssertEqual(PublishPlan.rawSkipNote(gallery), "1 RAW photo without a JPEG was not published.")
        gallery.setFlag(.reject, for: ["a.RAF"])
        XCTAssertNil(PublishPlan.rawSkipNote(gallery))
    }

    func testOpenWithFindsARawInItsGallery() throws {
        try touch("Set/DSCF0001.RAF")
        let gallery = Gallery(folder: root)
        let found = OpenInLightTable.locate(root.appending(path: "Set/DSCF0001.RAF"), in: [gallery])
        XCTAssertEqual(found?.photo, "Set/DSCF0001.RAF")
        XCTAssertTrue(OpenInLightTable.types.contains(.rawImage))
    }

    func testTheAppOffersToOpenCameraRaw() throws {
        let plist = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "LightTable/Info.plist")
        let types = try XCTUnwrap(NSDictionary(contentsOf: plist)?["CFBundleDocumentTypes"] as? [[String: Any]])
        XCTAssertTrue(types.contains { ($0["LSItemContentTypes"] as? [String])?.contains("public.camera-raw-image") == true })
        // QUICK-RAW: the default editor for camera RAW only; every other photo type stays Alternate.
        XCTAssertTrue(types.allSatisfy { type in
            (type["LSItemContentTypes"] as? [String]) == ["public.camera-raw-image"] ? type["LSHandlerRank"] as? String == "Default"
                : type["LSHandlerRank"] as? String == "Alternate"
        })
    }

    // MARK: Film simulation

    func testTheRealRAFNamesItsFilmSimulation() throws {
        let url = try raf()
        XCTAssertEqual(FujiFilmSimulation.name(url), "Pro Neg. Std")
        XCTAssertEqual(PhotoDetails.read(url).rows.last, PhotoDetails.Row(key: "Film simulation", value: "Pro Neg. Std"))
        XCTAssertEqual(PhotoInfo.read(url).filmSimulation, "Pro Neg. Std")
        XCTAssertTrue(PhotoInfo.read(url).line.hasSuffix(" · Pro Neg. Std"), PhotoInfo.read(url).line)
    }

    func testOnlyTheHeadOfTheJPEGIsReadForIt() throws {
        let url = try raf()
        let head = try XCTUnwrap(RafPreview.jpeg(url, head: 4096))
        XCTAssertEqual(head.count, 4096)
        XCTAssertEqual(head, try XCTUnwrap(RafPreview.jpeg(url)).prefix(4096))
    }

    func testNoFilmSimulationRowForOtherPhotos() throws {
        try touch("x.jpg")
        XCTAssertNil(FujiFilmSimulation.name(root.appending(path: "x.jpg")))
        XCTAssertFalse(PhotoDetails.read(root.appending(path: "x.jpg")).rows.contains { $0.key == "Film simulation" })
        XCTAssertNil(FujiFilmSimulation.name(inJPEG: Data([0xFF, 0xD8, 0xFF, 0xE1, 0x00, 0x02])))
    }

    func testFilmAndFilterNamesMatchCraftMetadata() {
        XCTAssertEqual(FujiFilmSimulation.filmMode(0x600), "Classic Chrome")
        XCTAssertEqual(FujiFilmSimulation.filmMode(0x1234), "Unknown (4660)")
        XCTAssertEqual(FujiFilmSimulation.bwFilter(0x501), "Acros Red Filter")
        XCTAssertNil(FujiFilmSimulation.bwFilter(0))
    }

    // MARK: X-T2 camera profile

    func testTheX_T2ProfileIsShippedIntoTheEnginesConfigFolderAndNeverOverAnotherOne() throws {
        let config = root.appending(path: "Engine")
        XCTAssertEqual(BundledCameraProfiles.install(into: config), ["Canon_EOS_5D_Mark_III.json", "X-T2.json"])
        let installed = BundledCameraProfiles.folder(in: config).appending(path: "X-T2.json")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: installed)) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "X-T2")
        XCTAssertEqual(json["version"] as? Int, 1)
        XCTAssertEqual((json["matrix"] as? [[Double]])?.flatMap { $0 }.count, 9)
        let table = try XCTUnwrap(json["hue_sat"] as? [String: Any])
        let cells = ["hue_divisions", "sat_divisions", "val_divisions"].compactMap { table[$0] as? Int }.reduce(1, *)
        XCTAssertEqual((table["data"] as? [Any])?.count, cells)

        try Data("mine".utf8).write(to: installed)
        XCTAssertEqual(BundledCameraProfiles.install(into: config), [])
        XCTAssertEqual(try Data(contentsOf: installed), Data("mine".utf8), "a profile already there is his own")
    }

    func testTheEmbeddedEngineStartsWithTheProfileInItsOwnConfigFolder() throws {
        let config = root.appending(path: "EngineConfig")
        _ = try EmbeddedRenderEngine(configFolder: config)
        XCTAssertTrue(fm.fileExists(atPath: config.appending(path: "camera-profiles/X-T2.json").path))
    }
}
