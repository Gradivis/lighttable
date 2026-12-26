//
//  AlphaSeventySixTests.swift
//  LightTableTests
//
//  Click to zoom in the originals loupe: the tier, the zoom limit, the click point, panning, the stale full-size request
//  and the full-size loader. Fake pictures and folders in $TMPDIR (removed with the run root at bundle end).
//

import XCTest
import ImageIO
import UniformTypeIdentifiers
import LightTableKit

final class AlphaSeventySixTests: XCTestCase {
    private let view = CGSize(width: 1000, height: 600)

    func testTheTierFollowsTheSourceAndWhetherTheFileWasReached() {
        XCTAssertEqual(LoupeZoom.tier(source: .offline, reached: true), .preview)
        XCTAssertEqual(LoupeZoom.tier(source: .missing, reached: true), .preview)
        XCTAssertEqual(LoupeZoom.tier(source: .original, reached: false), .preview)
        XCTAssertEqual(LoupeZoom.tier(source: .original, reached: true), .full)
        XCTAssertEqual(LoupeZoom.tier(source: .developing(URL(fileURLWithPath: "/x")), reached: true), .full)
        XCTAssertEqual(LoupeZoom.tier(source: .developed(URL(fileURLWithPath: "/x")), reached: true), .full)
    }

    func testFullIsOneImagePixelPerScreenPixelAndPreviewIsModest() {
        let pixels = CGSize(width: 5760, height: 3840)
        let fit = LoupeZoom.fit(pixels, in: view)
        XCTAssertEqual(fit.width, 900, accuracy: 0.01)
        XCTAssertEqual(fit.height, 600, accuracy: 0.01)
        // 5760 px at 2 screen pixels to a point is 2880 pt wide: 3.2 times the fit.
        XCTAssertEqual(LoupeZoom.factor(tier: .full, pixels: pixels, fit: fit, backing: 2), 3.2, accuracy: 0.001)
        XCTAssertEqual(LoupeZoom.factor(tier: .preview, pixels: pixels, fit: fit, backing: 2), 2)
        // A preview smaller than the fit has nothing to zoom into.
        let small = CGSize(width: 720, height: 480)
        let smallFit = LoupeZoom.fit(small, in: view)
        XCTAssertFalse(LoupeZoom.canZoom(factor: LoupeZoom.factor(tier: .preview, pixels: small, fit: smallFit, backing: 2)))
        XCTAssertEqual(LoupeZoom.factor(tier: .preview, pixels: CGSize(width: 1500, height: 1000), fit: fit, backing: 2), 1, "a preview narrower than the fit has nothing to zoom into")
    }

    func testAClickZoomsInKeepingThatSpotUnderThePointerAndASecondClickReturns() {
        let pixels = CGSize(width: 5760, height: 3840)
        let fit = LoupeZoom.fit(pixels, in: view)
        let factor = LoupeZoom.factor(tier: .full, pixels: pixels, fit: fit, backing: 2)
        var zoom = LoupeZoom()
        // A click 200 pt right of the middle and 100 pt above it.
        let point = CGPoint(x: 200, y: -100)
        zoom.click(at: point, fit: fit, view: view, factor: factor)
        XCTAssertTrue(zoom.zoomed)
        // The spot under the pointer is where it was: its place in the zoomed picture, moved by the offset, is `point`.
        let size = zoom.zoomedSize(fit: fit, factor: factor)
        let spot = CGPoint(x: 0.5 + point.x / fit.width, y: 0.5 + point.y / fit.height)
        let offset = zoom.offset(fit: fit, factor: factor, view: view)
        XCTAssertEqual((spot.x - 0.5) * size.width + offset.width, point.x, accuracy: 0.01)
        XCTAssertEqual((spot.y - 0.5) * size.height + offset.height, point.y, accuracy: 0.01)
        zoom.click(at: .zero, fit: fit, view: view, factor: factor)
        XCTAssertEqual(zoom, LoupeZoom())
    }

    func testAClickOutsideThePictureOrWithNothingToZoomDoesNothing() {
        let pixels = CGSize(width: 5760, height: 3840)
        let fit = LoupeZoom.fit(pixels, in: view)
        var zoom = LoupeZoom()
        zoom.click(at: CGPoint(x: 480, y: 0), fit: fit, view: view, factor: 3.2)   // beyond the picture's right edge (450)
        XCTAssertFalse(zoom.zoomed)
        zoom.click(at: .zero, fit: fit, view: view, factor: 1)
        XCTAssertFalse(zoom.zoomed)
    }

    func testPanningMovesThePictureWithThePointerAndNeverLeavesAGap() {
        let pixels = CGSize(width: 5760, height: 3840)
        let fit = LoupeZoom.fit(pixels, in: view)
        let factor: CGFloat = 3.2
        var zoom = LoupeZoom()
        zoom.click(at: .zero, fit: fit, view: view, factor: factor)
        XCTAssertEqual(zoom.focus.x, 0.5, accuracy: 1e-9)
        // Dragging 288 pt right (a tenth of the 2880 pt picture) shows 0.1 further left.
        zoom.pan(by: CGSize(width: 288, height: 0), fit: fit, view: view, factor: factor)
        XCTAssertEqual(zoom.focus.x, 0.4, accuracy: 1e-6)
        // A huge drag stops at the edge: the view's half width over the picture's width.
        zoom.pan(by: CGSize(width: 100_000, height: 100_000), fit: fit, view: view, factor: factor)
        XCTAssertEqual(zoom.focus.x, 500 / 2880, accuracy: 1e-6)
        XCTAssertEqual(zoom.focus.y, 300 / 1920, accuracy: 1e-6)
        zoom.pan(by: CGSize(width: -100_000, height: -100_000), fit: fit, view: view, factor: factor)
        XCTAssertEqual(zoom.focus.x, 1 - 500 / 2880, accuracy: 1e-6)
        // A picture smaller than the view on one axis stays centred on it.
        XCTAssertEqual(LoupeZoom.clamp(CGPoint(x: 0.9, y: 0.1), zoomedSize: CGSize(width: 800, height: 3000), view: view).x, 0.5)
    }

    func testPanningWhenNotZoomedDoesNothing() {
        var zoom = LoupeZoom()
        zoom.pan(by: CGSize(width: 50, height: 50), fit: CGSize(width: 900, height: 600), view: view, factor: 3)
        XCTAssertEqual(zoom, LoupeZoom())
    }

    func testTheViewIsClampedWhenDrawnSoAResizeNeverShowsAGap() {
        var zoom = LoupeZoom()
        zoom.zoomed = true
        zoom.focus = CGPoint(x: 0.02, y: 0.98)   // as left by a larger window
        let fit = CGSize(width: 900, height: 600)
        let offset = zoom.offset(fit: fit, factor: 3.2, view: CGSize(width: 1400, height: 900))
        // Half the view over the picture's size is the nearest the view may look to an edge.
        XCTAssertEqual(offset.width, -(1400 / 2 / 2880 - 0.5) * 2880, accuracy: 0.01)
        XCTAssertEqual(offset.height, -((1 - 450.0 / 1920) - 0.5) * 1920, accuracy: 0.01)
    }

    func testOnlyTheLastRequestForTheOriginalOnScreenMayLand() {
        var requests = FullSizeRequests()
        let first = requests.begin(for: "a")
        XCTAssertTrue(requests.accepts(first, for: "a", current: "a"))
        let second = requests.begin(for: "a")
        XCTAssertFalse(requests.accepts(first, for: "a", current: "a"), "a later ask supersedes it")
        XCTAssertTrue(requests.accepts(second, for: "a", current: "a"))
        XCTAssertFalse(requests.accepts(second, for: "a", current: "b"), "another original is on screen now")
        requests.cancel()
        XCTAssertFalse(requests.accepts(second, for: "a", current: "a"), "zooming back to fit withdraws it")
    }
}

// MARK: The full-size loader

extension AlphaSeventySixTests {
    private func folder() throws -> URL {
        let real = realpath(FileManager.default.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        let url = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha76-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func jpeg(at url: URL, width: Int, height: Int) throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(CGColor(red: 0.8, green: 0.4, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    func testAnUneditedFileIsLoadedAtItsOwnSizeAndItsSizeIsReadFromTheHeader() async throws {
        let dir = try folder()
        let file = dir.appending(path: "IMG_1.JPG")
        try jpeg(at: file, width: 3200, height: 2000)
        XCTAssertEqual(FullSizePictures.pixelSize(of: file), CGSize(width: 3200, height: 2000))
        let image = await FullSizePictures.load(file, engine: nil)
        XCTAssertEqual(image?.size, NSSize(width: 3200, height: 2000), "not capped at the loupe's 3000 px")
        XCTAssertNil(FullSizePictures.pixelSize(of: dir.appending(path: "none.JPG")))
        let none = await FullSizePictures.load(dir.appending(path: "none.JPG"), engine: nil)
        XCTAssertNil(none)
    }

    func testAnEditedFileIsRenderedFullSizeWithNoSizeLimitAndTheHiddenFileIsGone() async throws {
        let dir = try folder()
        let file = dir.appending(path: "IMG_2.JPG")
        try jpeg(at: file, width: 400, height: 300)
        let seen = Seen()
        let runner: LightCraft.Runner = { _, arguments in
            seen.add(arguments)
            if let at = arguments.firstIndex(of: "-o") { try? FileManager.default.copyItem(at: file, to: URL(fileURLWithPath: arguments[at + 1])) }
            return ConnectionTest.Output(status: 0)
        }
        let engine = CLIRenderEngine(cli: "/fake/lightcraft-cli", runner: runner, temporary: dir)
        let image = await FullSizePictures.load(file, engine: engine)
        XCTAssertEqual(image?.size, NSSize(width: 400, height: 300))
        XCTAssertFalse(seen.all.flatMap { $0 }.contains("--size"), "full size means no --size")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted(), ["IMG_2.JPG"], "no hidden file left")
    }

    func testAFailingRenderGivesNothingAndASlowOneIsGivenUpOn() async throws {
        let dir = try folder()
        let file = dir.appending(path: "IMG_3.JPG")
        try jpeg(at: file, width: 100, height: 100)
        let failing = CLIRenderEngine(cli: "/fake", runner: { _, _ in ConnectionTest.Output(status: 1, stderr: "no") }, temporary: dir)
        let failed = await FullSizePictures.load(file, engine: failing)
        XCTAssertNil(failed)
        let slow: Int? = await FullSizePictures.within(.milliseconds(50)) {
            try? await Task.sleep(for: .seconds(5))
            return 1
        }
        XCTAssertNil(slow)
        // The real case: work that cannot be cancelled. The wait must still end at the limit, not when the work does.
        let started = Date()
        let stuck: Int? = await FullSizePictures.within(.milliseconds(100)) {
            Thread.sleep(forTimeInterval: 1.5)
            return 2
        }
        XCTAssertNil(stuck)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.0, "given up on at the limit, not when the stuck work ends")
        let quick: Int? = await FullSizePictures.within(.seconds(5)) { 7 }
        XCTAssertEqual(quick, 7)
    }

    func testAnEditedFullSizeGivesUpOnAHungEngineAtTheLimit() async throws {
        let dir = try folder()
        let file = dir.appending(path: "IMG_4.JPG")
        try jpeg(at: file, width: 100, height: 100)
        let hung = CLIRenderEngine(cli: "/fake", runner: { _, _ in Thread.sleep(forTimeInterval: 1.5); return ConnectionTest.Output(status: 1) }, temporary: dir)
        let started = Date()
        let image = await FullSizePictures.loadEdited(file, arguments: [], engine: hung, limit: .milliseconds(100))
        XCTAssertNil(image)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.0, "given up on at the limit")
    }

    @MainActor
    func testOnlyTwoFullSizePicturesAreKept() {
        let cache = FullSizePictures()
        for key in ["a", "b", "c"] { cache.keep(NSImage(size: NSSize(width: 1, height: 1)), for: key) }
        XCTAssertNil(cache.cached("a"))
        XCTAssertNotNil(cache.cached("b"))
        XCTAssertNotNil(cache.cached("c"))
        cache.keep(NSImage(size: NSSize(width: 2, height: 2)), for: "b")
        XCTAssertEqual(cache.cached("b")?.size.width, 2)
        XCTAssertNotNil(cache.cached("c"))
    }
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [[String]] = []
    func add(_ arguments: [String]) { lock.withLock { calls.append(arguments) } }
    var all: [[String]] { lock.withLock { calls } }
}

extension AlphaSeventySixTests {
    /// The one approved real CR2 (LT_RAW_SAMPLE, or ~/LightTable-samples/lt-raw-sample/5DM39758.CR2), only read; skipped without it.
    func testTheApprovedCR2GivesItsFullSizeEmbeddedJPEGQuickly() async throws {
        let path = ProcessInfo.processInfo.environment["LT_RAW_SAMPLE"] ?? TestSamples.folder + "/lt-raw-sample/5DM39758.CR2"
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path), "no raw sample")
        let file = URL(fileURLWithPath: path)
        let started = Date()
        let image = await FullSizePictures.load(file, engine: nil)
        let seconds = Date().timeIntervalSince(started)
        print("ZOOM-MEASURE full-size CR2 load: \(seconds) s, \(image?.size ?? .zero), header \(String(describing: FullSizePictures.pixelSize(of: file)))")
        XCTAssertEqual(image?.size, NSSize(width: 5760, height: 3840))
        XCTAssertLessThan(seconds, 5)
    }
}
