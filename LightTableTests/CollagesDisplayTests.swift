//
//  CollagesDisplayTests.swift
//  LightTableTests
//
//  Collages as tiles ("Collages as tiles"): the listing, the placeholder cases (not an
//  image, not downloaded, over the size caps), the info lines, the selection that never reaches the photos, the
//  double-click that opens the large view, and that nothing in the Collages folder is ever changed. Temporary folders
//  only; nothing is deleted (the folders are removed with the run root at bundle end).
//

import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest

final class CollagesDisplayTests: XCTestCase {
    private var shoot: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        shoot = fm.testTemporaryDirectory.appending(path: "LightTableCollagesDisplay/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: shoot, withIntermediateDirectories: true)
    }

    private func put(_ path: String, _ data: Data = Data([0])) throws {
        let url = shoot.appending(path: path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    private func png(width: Int, height: Int) throws -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// Every file under the folder with its size and modification date, to compare before and after.
    private func snapshot() throws -> [String: String] {
        var out: [String: String] = [:]
        let root = Collages.folder(in: shoot)
        for case let url as URL in fm.enumerator(at: root, includingPropertiesForKeys: nil)! {
            let attrs = try fm.attributesOfItem(atPath: url.path)
            out[url.path] = "\(attrs[.size] ?? 0)|\(attrs[.modificationDate] ?? "")|\(attrs[.type] ?? "")"
        }
        return out
    }

    // MARK: Listing

    func testEveryFileInCollagesAndOneLevelDownIsListedButTheSidecarAndHiddenFiles() throws {
        for path in ["Collages/b.png", "Collages/a.psd", "Collages/notes.txt", "Collages/.hidden.png", "Collages/\(Gallery.sidecarName)",
                     "Collages/Set/z.jpg", "Collages/Set/Deep/deeper.png"] {
            try put(path)
        }
        let names = CollageItem.items(in: shoot, isDataless: { _ in false }).map { $0.url.path.replacingOccurrences(of: Collages.folder(in: shoot).path + "/", with: "") }
        XCTAssertEqual(names, ["a.psd", "b.png", "notes.txt", "Set/z.jpg"])
    }

    func testAMissingOrEmptyCollagesFolderIsAnEmptyListAndNothingIsMade() throws {
        XCTAssertEqual(CollageItem.items(in: shoot), [])
        XCTAssertFalse(fm.fileExists(atPath: Collages.folder(in: shoot).path))
        try fm.createDirectory(at: Collages.folder(in: shoot), withIntermediateDirectories: true)
        XCTAssertEqual(CollageItem.items(in: shoot), [])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: shoot.path), ["Collages"])
    }

    func testItemsCarrySizeAndTheDatalessFlag() throws {
        try put("Collages/a.png", Data(count: 7))
        try put("Collages/b.png", Data(count: 3))
        let items = CollageItem.items(in: shoot, isDataless: { $0.lastPathComponent == "b.png" })
        XCTAssertEqual(items.map(\.size), [7, 3])
        XCTAssertEqual(items.map(\.notDownloaded), [false, true])
    }

    func testASymlinkInCollagesIsNeitherListedNorFollowed() throws {
        try put("Collages/real.png")
        try put("Elsewhere/out.png")
        try put("Elsewhere/Inner/deep.png")
        let folder = Collages.folder(in: shoot)
        try fm.createSymbolicLink(at: folder.appending(path: "link.png"), withDestinationURL: shoot.appending(path: "Elsewhere/out.png"))
        try fm.createSymbolicLink(at: folder.appending(path: "Linked"), withDestinationURL: shoot.appending(path: "Elsewhere"))
        let names = CollageItem.items(in: shoot, isDataless: { _ in false }).map(\.url.lastPathComponent)
        XCTAssertEqual(names, ["real.png"])
    }

    func testAChangedFileAtTheSameNameIsANewVersionSoItIsReadAgain() throws {
        try put("Collages/a.png", Data(count: 7))
        let url = shoot.appending(path: "Collages/a.png")
        let before = try XCTUnwrap(CollageItem.items(in: shoot, isDataless: { _ in false }).first)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: url.path)
        let touched = try XCTUnwrap(CollageItem.items(in: shoot, isDataless: { _ in false }).first)
        XCTAssertEqual(touched.size, before.size)
        XCTAssertNotEqual(touched.version, before.version)
        try Data(count: 9).write(to: url)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: touched.modified)], ofItemAtPath: url.path)
        let resized = try XCTUnwrap(CollageItem.items(in: shoot, isDataless: { _ in false }).first)
        XCTAssertNotEqual(resized.version, touched.version)
        XCTAssertEqual(resized.url, before.url)
    }

    // MARK: Placeholders and guards

    func testARealImageIsReadyWithItsPixelSize() throws {
        try put("Collages/a.png", try png(width: 40, height: 30))
        let check = CollagePreview.inspect(shoot.appending(path: "Collages/a.png"), isDataless: { _ in false })
        XCTAssertEqual(check, CollageCheck(verdict: .ready, pixels: CGSize(width: 40, height: 30)))
    }

    func testANonImageIsAPlaceholderAndIsNeverOpened() throws {
        try put("Collages/notes.txt", try png(width: 10, height: 10))
        var opened = 0
        let check = CollagePreview.inspect(shoot.appending(path: "Collages/notes.txt"), isDataless: { _ in false },
                                           open: { opened += 1; return CollagePreview.openSource($0) })
        XCTAssertEqual(check, CollageCheck(verdict: .notAnImage))
        XCTAssertEqual(opened, 0)
    }

    func testADatalessFileIsNeverReadEvenWhenItLooksLikeAnImage() throws {
        try put("Collages/a.png", try png(width: 10, height: 10))
        var asked = 0
        var opened = 0
        let check = CollagePreview.inspect(shoot.appending(path: "Collages/a.png"), isDataless: { _ in asked += 1; return true },
                                           open: { opened += 1; return CollagePreview.openSource($0) })
        XCTAssertEqual(check, CollageCheck(verdict: .notDownloaded))
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(opened, 0)
    }

    func testAFileOverTheSizeCapIsTooLargeBeforeAnyDecode() throws {
        try put("Collages/a.png", try png(width: 10, height: 10))
        var opened = 0
        let check = CollagePreview.inspect(shoot.appending(path: "Collages/a.png"), size: CollagePreview.fileSizeLimit + 1, isDataless: { _ in false },
                                           open: { opened += 1; return CollagePreview.openSource($0) })
        XCTAssertEqual(check, CollageCheck(verdict: .tooLarge))
        XCTAssertEqual(opened, 0, "a file over the size cap is never opened by ImageIO")
    }

    func testAFileWithinTheCapsIsOpenedOnce() throws {
        try put("Collages/a.png", try png(width: 10, height: 10))
        var opened = 0
        let check = CollagePreview.inspect(shoot.appending(path: "Collages/a.png"), isDataless: { _ in false },
                                           open: { opened += 1; return CollagePreview.openSource($0) })
        XCTAssertEqual(check.verdict, .ready)
        XCTAssertEqual(opened, 1)
    }

    func testAPictureOverThePixelCapIsTooLargeWithItsSizeKnown() throws {
        try put("Collages/a.png", try png(width: 20, height: 10))
        let url = shoot.appending(path: "Collages/a.png")
        XCTAssertEqual(CollagePreview.inspect(url, pixelLimit: 199, isDataless: { _ in false }),
                       CollageCheck(verdict: .tooLarge, pixels: CGSize(width: 20, height: 10)))
        XCTAssertEqual(CollagePreview.inspect(url, pixelLimit: 200, isDataless: { _ in false }).verdict, .ready)
    }

    func testAnImageFileWithNothingReadableInItIsUnreadable() throws {
        try put("Collages/broken.psd", Data(count: 64))
        XCTAssertEqual(CollagePreview.inspect(shoot.appending(path: "Collages/broken.psd"), isDataless: { _ in false }), CollageCheck(verdict: .unreadable))
    }

    func testTheLargeViewDecodesWithinTheCapAndRefusesTheRest() async throws {
        try put("Collages/a.png", try png(width: 4000, height: 2000))
        try put("Collages/notes.txt")
        let big = await CollagePreview.large(shoot.appending(path: "Collages/a.png"))
        XCTAssertEqual(big.check.verdict, .ready)
        let image = try XCTUnwrap(big.image)
        XCTAssertEqual(max(image.size.width, image.size.height), CGFloat(CollagePreview.largePixelSize))
        let text = await CollagePreview.large(shoot.appending(path: "Collages/notes.txt"))
        XCTAssertEqual(text.check.verdict, .notAnImage)
        XCTAssertNil(text.image)
    }

    func testACancelledLargeViewDecodesNothingAndHasNoPicture() async throws {
        try put("Collages/a.png", try png(width: 400, height: 300))
        let url = shoot.appending(path: "Collages/a.png")
        let meter = DecodeMeter()
        let gate = DecodeGate(limit: 1)
        await gate.enter() // another large view holds the one slot
        let decode: @Sendable (URL) -> CGImage? = { meter.begin(); meter.end(); return CollagePreview.decodeLarge($0) }
        let task = Task { await CollagePreview.large(url, gate: gate, decode: decode) }
        // Cancel only once the call is queued at the gate, so this proves the check after the gate, not the one before it.
        let deadline = Date(timeIntervalSinceNow: 3)
        while await gate.waitingCount == 0, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let queued = await gate.waitingCount
        XCTAssertEqual(queued, 1, "the large view never queued at the gate within 3 seconds")
        task.cancel()
        await gate.leave()
        let result = await task.value
        XCTAssertNil(result.image)
        XCTAssertEqual(meter.calls, 0)
        // The cancelled call gave its permit back: the next large view on the same gate goes through and decodes.
        let next = await CollagePreview.large(url, gate: gate, decode: decode)
        XCTAssertNotNil(next.image)
        XCTAssertEqual(meter.calls, 1)
    }

    func testTwoLargeViewsNeverDecodeAtTheSameTime() async throws {
        try put("Collages/a.png", try png(width: 400, height: 300))
        try put("Collages/b.png", try png(width: 300, height: 400))
        let meter = DecodeMeter()
        let gate = DecodeGate(limit: 1)
        let decode: @Sendable (URL) -> CGImage? = { url in
            meter.begin()
            Thread.sleep(forTimeInterval: 0.2)
            meter.end()
            return CollagePreview.decodeLarge(url)
        }
        async let a = CollagePreview.large(shoot.appending(path: "Collages/a.png"), gate: gate, decode: decode)
        async let b = CollagePreview.large(shoot.appending(path: "Collages/b.png"), gate: gate, decode: decode)
        let (first, second) = await (a, b)
        XCTAssertNotNil(first.image)
        XCTAssertNotNil(second.image)
        XCTAssertEqual(meter.calls, 2)
        XCTAssertEqual(meter.peak, 1)
    }

    /// Points the thumbnail cache at a temporary folder for the body, so tests never write into the real one.
    private func withTemporaryThumbnails(_ body: () async throws -> Void) async throws {
        let previous = Thumbnails.folder
        let temporary = fm.testTemporaryDirectory.appending(path: "LightTableCollagesDisplay/thumbs-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: temporary, withIntermediateDirectories: true)
        Thumbnails.folder = temporary
        defer { Thumbnails.folder = previous }
        try await body()
    }

    func testTheTilePictureIsMadeForAnImageAndNotForAnythingElse() async throws {
        try await withTemporaryThumbnails { try await tilePictureIsMadeForAnImageAndNotForAnythingElse() }
    }

    private func tilePictureIsMadeForAnImageAndNotForAnythingElse() async throws {
        try put("Collages/a.png", try png(width: 400, height: 300))
        try put("Collages/notes.txt")
        let tile = await CollagePreview.tile(shoot.appending(path: "Collages/a.png"))
        XCTAssertEqual(tile.check.verdict, .ready)
        XCTAssertNotNil(tile.image)
        let text = await CollagePreview.tile(shoot.appending(path: "Collages/notes.txt"))
        XCTAssertNil(text.image)
    }

    func testAnEditedCollageAtTheSameNameGetsItsNewTilePicture() async throws {
        try await withTemporaryThumbnails {
            let url = shoot.appending(path: "Collages/a.png")
            try put("Collages/a.png", try png(width: 400, height: 200))
            let first = await CollagePreview.tile(url)
            let old = try XCTUnwrap(first.image)
            XCTAssertEqual(old.size, CGSize(width: 400, height: 200))
            try put("Collages/a.png", try png(width: 200, height: 400))
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: url.path)
            // A fresh URL, as a new listing gives: a URL object can keep resource values it read before.
            let second = await CollagePreview.tile(URL(fileURLWithPath: url.path))
            let new = try XCTUnwrap(second.image)
            XCTAssertEqual(new.size, CGSize(width: 200, height: 400))
        }
    }

    // MARK: Read only

    func testListingInspectingAndDecodingChangeNothingInTheCollagesFolder() async throws {
        try await withTemporaryThumbnails { try await listingInspectingAndDecodingChangeNothing() }
    }

    private func listingInspectingAndDecodingChangeNothing() async throws {
        try put("Collages/a.png", try png(width: 400, height: 300))
        try put("Collages/Set/b.png", try png(width: 50, height: 50))
        try put("Collages/c.psd", Data(count: 32))
        try put("Collages/notes.txt")
        let before = try snapshot()
        let items = CollageItem.items(in: shoot)
        for item in items {
            _ = CollagePreview.inspect(item.url)
            _ = await CollagePreview.tile(item.url, size: item.size)
            _ = await CollagePreview.large(item.url)
        }
        XCTAssertEqual(try snapshot(), before)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: shoot.path), ["Collages"])
    }

    func testThePreviewCacheIsNotBesideTheFiles() throws {
        XCTAssertFalse(Thumbnails.folder.path.hasPrefix(shoot.path))
        XCTAssertTrue(Thumbnails.folder.path.contains("/Caches/"))
    }

    // MARK: Info lines

    func testInfoLinesGiveNameFormatPixelSizeAndSize() {
        let lines = CollageWords.infoLines(name: "diptych.png", extension: "png", size: 2_000_000, state: .read(CollageCheck(verdict: .ready, pixels: CGSize(width: 4000, height: 3000))))
        XCTAssertEqual(lines[0], "diptych.png")
        XCTAssertTrue(lines[1].hasPrefix("Format: "), lines[1])
        XCTAssertTrue(lines[1].hasSuffix("(.png)"), lines[1])
        XCTAssertEqual(lines[2], "Pixel size: 4000 x 3000")
        XCTAssertTrue(lines[3].hasPrefix("Size: "), lines[3])
        XCTAssertEqual(lines.count, 4)
    }

    func testInfoLinesSayWhyThereIsNoPicture() {
        XCTAssertTrue(CollageWords.infoLines(name: "a", extension: "psd", size: nil, state: .reading).contains("Reading..."))
        XCTAssertTrue(CollageWords.infoLines(name: "a", extension: "txt", size: 1, state: .read(CollageCheck(verdict: .notAnImage))).contains("Not an image: no preview"))
        XCTAssertTrue(CollageWords.infoLines(name: "a", extension: "png", size: 1, state: .read(CollageCheck(verdict: .notDownloaded))).contains("Not downloaded"))
        let large = CollageWords.infoLines(name: "a", extension: "psb", size: 1, state: .read(CollageCheck(verdict: .tooLarge, pixels: CGSize(width: 20000, height: 20000))))
        XCTAssertTrue(large.contains("Too large to preview"))
        XCTAssertTrue(large.contains("Pixel size: 20000 x 20000"))
    }

    // MARK: Selection and the large view

    private func items(_ names: [String]) -> [CollageItem] {
        names.map { CollageItem(url: URL(fileURLWithPath: "/tmp/Collages/\($0)"), size: 1, notDownloaded: false) }
    }

    func testASingleClickSelectsAndDoesNotOpen() {
        var photos = GridSelection()
        var collages = CollageSelection()
        let url = items(["a.png"])[0].url
        collages.click(url, count: 1, photos: &photos)
        XCTAssertEqual(collages.selected, url)
        XCTAssertNil(collages.open)
    }

    func testADoubleClickOpensTheLargeViewAndCloseKeepsTheSelection() {
        var photos = GridSelection()
        var collages = CollageSelection()
        let url = items(["a.png"])[0].url
        collages.click(url, count: 1, photos: &photos)
        collages.click(url, count: 2, photos: &photos)
        XCTAssertEqual(collages.open, url)
        collages.close()
        XCTAssertNil(collages.open)
        XCTAssertEqual(collages.selected, url)
    }

    func testAClickNeverReachesThePhotoSelectionAndLetsGoOfIt() {
        var photos = GridSelection()
        let photo = URL(fileURLWithPath: "/tmp/Finals/p.jpg")
        photos.apply(.highlight, on: photo, shown: [photo])
        XCTAssertEqual(photos.highlighted, photo)
        var collages = CollageSelection()
        let url = items(["a.png"])[0].url
        collages.click(url, count: 2, photos: &photos)
        XCTAssertNil(photos.highlighted)
        XCTAssertTrue(photos.actionTargets.isEmpty)
        XCTAssertTrue(photos.deleteTargets.isEmpty)
    }

    func testTheArrowsStepThroughTheListAndStopAtItsEnds() {
        var photos = GridSelection()
        var collages = CollageSelection()
        let list = items(["a.png", "b.png", "c.png"])
        collages.click(list[0].url, count: 2, photos: &photos)
        collages.step(-1, in: list)
        XCTAssertEqual(collages.open, list[0].url)
        collages.step(1, in: list)
        collages.step(1, in: list)
        collages.step(1, in: list)
        XCTAssertEqual(collages.open, list[2].url)
        XCTAssertEqual(collages.selected, list[2].url)
    }

    func testAReloadThatNoLongerListsTheFileClosesAndClearsIt() {
        var photos = GridSelection()
        var collages = CollageSelection()
        let list = items(["a.png", "b.png"])
        collages.click(list[1].url, count: 2, photos: &photos)
        collages.keep(only: [list[0]])
        XCTAssertNil(collages.selected)
        XCTAssertNil(collages.open)
    }
}

/// Counts decodes and the most running at once.
private final class DecodeMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var running = 0
    private var counted = (calls: 0, peak: 0)

    var calls: Int { lock.withLock { counted.calls } }
    var peak: Int { lock.withLock { counted.peak } }

    func begin() {
        lock.withLock {
            running += 1
            counted.calls += 1
            counted.peak = max(counted.peak, running)
        }
    }

    func end() { lock.withLock { running -= 1 } }
}
