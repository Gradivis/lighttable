//
//  HiddenAuditTests.swift
//  LightTableTests
//
//  HIDDEN-AUDIT: every walk over photos, finals, originals and their backup copies takes a file carrying the Finder
//  hidden flag (UF_HIDDEN) like any other, and still leaves out dot-named ones (`.DS_Store`, `._x`, partial files). Each
//  test in its own unique temporary folder; flags are set only on fixture files there, and nothing is deleted.
//

import ImageIO
import UniformTypeIdentifiers
import XCTest

final class HiddenAuditTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        folder = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableHiddenAudit/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    @discardableResult
    private func write(_ relative: String, in base: URL, _ data: Data = Data("x".utf8), flagged: Bool = false) throws -> URL {
        var url = base.appending(path: relative)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        if flagged { try flag(&url) }
        return url
    }

    private func flag(_ url: inout URL) throws {
        var values = URLResourceValues()
        values.isHidden = true
        try url.setResourceValues(values)
        url.removeAllCachedResourceValues()
        XCTAssertEqual(try url.resourceValues(forKeys: [.isHiddenKey]).isHidden, true, url.lastPathComponent)
    }

    /// A card: a plain photo, a flagged one, one in a flagged folder, and the dot-named junk that stays out.
    private func card() throws -> URL {
        let card = folder.appending(path: "Card", directoryHint: .isDirectory)
        try write("DCIM/100TEST/IMG_0001.CR2", in: card)
        try write("DCIM/100TEST/IMG_0002.CR2", in: card, flagged: true)
        var hiddenFolder = card.appending(path: "DCIM/101TEST", directoryHint: .isDirectory)
        try write("IMG_0003.JPG", in: hiddenFolder)
        try flag(&hiddenFolder)
        try write("DCIM/100TEST/.IMG_0004.CR2", in: card)
        try write("DCIM/100TEST/._IMG_0001.CR2", in: card)
        try write("DCIM/100TEST/.DS_Store", in: card)
        try write(".Trashes/501/IMG_0005.CR2", in: card)
        try write("DCIM/100TEST/.IMG_0001.CR2.X.lighttable-partial", in: card)
        return card
    }

    private let cardListing = ["DCIM/100TEST/IMG_0001.CR2", "DCIM/100TEST/IMG_0002.CR2", "DCIM/101TEST/IMG_0003.JPG"]

    func testIngestListsFlaggedPhotosAndStillLeavesDotNamedOnesOut() throws {
        let card = try card()
        XCTAssertEqual(Ingest.candidates(in: card).map { Ingest.relative($0, in: card) }, cardListing)
    }

    @MainActor
    func testArtemisIngestListsAndCountsFlaggedPhotos() throws {
        let card = try card()
        XCTAssertEqual(Library.candidates(in: card, limit: 100)?.map { Ingest.relative($0, in: card) }, cardListing)
        // DCIM, 100TEST, 101TEST and the three photos: the dot-named entries are not counted against the limit.
        XCTAssertEqual(Library.candidates(in: card, limit: 6)?.count, 3)
        XCTAssertNil(Library.candidates(in: card, limit: 5))
    }

    func testFolderScanListsFlaggedPhotosAndStillLeavesDotNamedOnesOut() throws {
        let gallery = folder.appending(path: "Gallery", directoryHint: .isDirectory)
        try write("a.jpg", in: gallery)
        try write("b.jpg", in: gallery, flagged: true)
        try write("Ceremony/c.jpg", in: gallery, flagged: true)
        try write(".d.jpg", in: gallery)
        try write("._a.jpg", in: gallery)
        try write("Ceremony/.DS_Store", in: gallery)
        try write(".git/e.jpg", in: gallery)
        XCTAssertEqual(FolderScan.photos(in: gallery).map(\.id), ["a.jpg", "b.jpg", "Ceremony/c.jpg"])
    }

    private func jpeg(taken day: String) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        let exif = [kCGImagePropertyExifDateTimeOriginal: day.replacingOccurrences(of: "-", with: ":") + " 12:00:00"]
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyExifDictionary: exif] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    func testThePhotoshootDayReadsFlaggedPhotosAndNotDotNamedOnes() throws {
        let dump = folder.appending(path: "Dump", directoryHint: .isDirectory)
        try write("a.jpg", in: dump, try jpeg(taken: "2026-11-01"))
        try write("b.jpg", in: dump, try jpeg(taken: "2026-11-02"), flagged: true)
        try write("c.jpg", in: dump, try jpeg(taken: "2026-11-02"), flagged: true)
        try write(".d.jpg", in: dump, try jpeg(taken: "2026-11-03"))
        try write(".e.jpg", in: dump, try jpeg(taken: "2026-11-03"))
        try write(".f.jpg", in: dump, try jpeg(taken: "2026-11-03"))
        XCTAssertEqual(ShootDay.captured(in: dump), "2026-11-02")
    }

    private func record(finals: URL, workbench: URL) -> PhotoshootRecord {
        PhotoshootRecord(id: "x", name: "Test", kind: .portfolio, persona: "p", client: nil, created: .now,
                         finalsPath: finals.path, photoDumpPath: workbench.path, backups: [], galleries: [])
    }

    func testTheVaultCopyListsFlaggedFinalsAndSidecarsAndStillLeavesDotNamedOnesOut() throws {
        let finals = folder.appending(path: "Shoot/Finals", directoryHint: .isDirectory)
        let workbench = folder.appending(path: "Workbench", directoryHint: .isDirectory)
        try write("a.jpg", in: finals)
        try write("b.png", in: finals, flagged: true)
        try write(".DS_Store", in: finals)
        try write(".a.jpg.X.lighttable-partial", in: finals)
        try write("Day one/IMG_0001.CR2", in: workbench)
        try write("Day one/IMG_0001.xmp", in: workbench, flagged: true)
        try write("Day one/IMG_0002.superdenoise.dng", in: workbench, flagged: true)
        try write("Day one/._IMG_0001.xmp", in: workbench)
        try write("Day one/.IMG_0003.xmp", in: workbench)
        try write(".hidden/IMG_0004.xmp", in: workbench)
        var flaggedDay = workbench.appending(path: "Day two", directoryHint: .isDirectory)
        try write("IMG_0005.xmp", in: flaggedDay)
        try flag(&flaggedDay)
        let vault = folder.appending(path: "Vault", directoryHint: .isDirectory)
        let items = VaultCopy.items(record(finals: finals, workbench: workbench), vaultShoot: vault, catalog: false).items
        XCTAssertEqual(items.map(\.label).sorted(), ["Finals/a.jpg", "Finals/b.png", "Originals/Day one/IMG_0001.xmp",
                                                     "Originals/Day one/IMG_0002.superdenoise.dng", "Originals/Day two/IMG_0005.xmp"])
        XCTAssertEqual(VaultCopy.changes(record(finals: finals, workbench: workbench), vaultShoot: vault), 5, "all five counted as not backed up")
    }

    func testAFlaggedLightroomSidecarStillRefusesAddToLightCraftButADotNamedOneDoesNot() throws {
        let workbench = folder.appending(path: "Workbench", directoryHint: .isDirectory)
        try write("Day one/IMG_0001.CR2", in: workbench)
        try write("Day one/._IMG_0001.xmp", in: workbench, Data("<x:xmpmeta/>".utf8))
        try write(".hidden/IMG_0002.xmp", in: workbench, Data("<x:xmpmeta/>".utf8))
        XCTAssertNil(LightCraft.foreignSidecarRefusal(in: workbench), "dot-named files are still not looked at")
        try write("Day one/IMG_0001.xmp", in: workbench, Data("<x:xmpmeta/>".utf8), flagged: true)
        let refusal = try XCTUnwrap(LightCraft.foreignSidecarRefusal(in: workbench), "a flagged sidecar is still a sidecar")
        XCTAssertTrue(refusal.contains("IMG_0001.xmp"), refusal)
    }

    func testTheHelperLeavesOutDotNamedEntriesAndTheirContentsOnly() throws {
        try write("a/.b/c.jpg", in: folder)
        try write("a/d.jpg", in: folder, flagged: true)
        try write("._e.jpg", in: folder)
        // Many dot-named files beside real ones, so one listed before them in any folder order would show a skip.
        for n in 0..<20 {
            try write("a/.junk\(n)", in: folder)
            try write(".junk\(n)", in: folder)
            try write("a/f\(n).jpg", in: folder)
            try write("g\(n).jpg", in: folder)
        }
        let walk = try XCTUnwrap(fm.enumerator(at: folder, includingPropertiesForKeys: nil))
        let expected = (["a", "a/d.jpg"] + (0..<20).flatMap { ["a/f\($0).jpg", "g\($0).jpg"] }).sorted()
        XCTAssertEqual(DotNamed.visible(walk).map { Ingest.relative($0, in: folder) }.sorted(), expected)
    }
}
