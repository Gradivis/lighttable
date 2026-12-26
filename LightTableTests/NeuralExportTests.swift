import CoreGraphics
import ImageIO
import LightTableKit
import XCTest

//
//  Neural slice 3f-A: export with the neural heals, from the caller's side. The check that blocks a photo (stale,
//  missing patch, newer format, Constrain Crop, 16-bit or wide colour), the sheet's Export button and run (all or
//  nothing, each blocked photo named), and the composite into an exported file matching the loupe's composite. Temp
//  folders and fakes only; no engine.
//

@MainActor
final class NeuralExportTests: XCTestCase {
    private let fm = FileManager.default
    private var export3fRoot: URL!
    private var export3fDefaults: PreferencesStore!
    private let export3fSidecar = URL(fileURLWithPath: "/nonexistent/export3f/photo.xmp")
    private let export3fID = "7a2e3d4c-0000-4000-8000-000000000001"
    private let export3fDocument = #"{"crop":{"geometry":{"rect":{"x0":0,"y0":0,"x1":1,"y1":1}}}}"#

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        export3fRoot = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableNeuralExport3f-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: export3fRoot, withIntermediateDirectories: true)
        export3fDefaults = PreferencesStore(folder: nil)
    }

    // MARK: Helpers

    private func export3fState(_ document: String? = nil) -> EditState {
        EditState(document: document ?? export3fDocument, controls: EditSettings())
    }

    private func export3fStroke(hash: String, rect: [Int] = [10, 20, 4, 4], basis: NeuralStroke.Size = .init(w: 100, h: 80)) -> NeuralStroke {
        NeuralStroke(id: export3fID, points: [[0.1, 0.1]], size: 0.05, feather: 0.5, model: .init(id: "export3f", version: "1", adapter: "none"),
                     basis: basis, rect: rect, settingsHash: hash, created: "2026-11-29T00:00:00Z")
    }

    private func export3fFresh(_ state: EditState) -> String { NeuralSettingsHash.hash(of: state, engineVersion: PreviewKey.engineVersion) }

    /// A checkerboard (red and blue squares of `cell` pixels), so a fill is visible and never cancelled out.
    private func export3fChecker(_ w: Int, _ h: Int, cell: Int = 1) -> NeuralPatch {
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let o = (y * w + x) * 4
                let red = (x / cell + y / cell) % 2 == 0
                rgba[o] = red ? 220 : 10
                rgba[o + 1] = 30
                rgba[o + 2] = red ? 10 : 230
                rgba[o + 3] = 255
            }
        }
        return NeuralPatch(width: w, height: h, rgba: rgba)
    }

    private func export3fSettings(_ format: ExportSettings.Format, bitDepth: Int = 8, colour: ExportSettings.ColourSpace = .sRGB) -> ExportSettings {
        ExportSettings(format: format, longEdge: nil, colourSpace: colour, bitDepth: bitDepth)
    }

    private func export3fGrey(_ w: Int, _ h: Int) throws -> CGImage {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return try XCTUnwrap(context.makeImage())
    }

    private func export3fWrite(_ image: CGImage, as type: String, to url: URL, quality: Double = 1) throws {
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private func export3fRead(_ url: URL) throws -> RenderedImage {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return try XCTUnwrap(NeuralComposite.rendered(image))
    }

    private func export3fPixel(_ image: RenderedImage, _ x: Int, _ y: Int) -> [UInt8] {
        let o = y * image.stride + x * 4
        return Array(image.rgba[o..<(o + 3)])
    }

    private func export3fLayer(rect: PixelRect = PixelRect(x: 10, y: 20, width: 4, height: 4),
                               framing: NeuralComposite.Framing? = .init()) -> NeuralComposite.Layer {
        NeuralComposite.Layer(sidecar: export3fSidecar, patches: [.init(id: export3fID, basis: .init(w: 100, h: 80), rect: rect, stale: false)],
                              framing: framing)
    }

    private func export3fFolder(_ name: String) throws -> URL {
        let url = export3fRoot.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func export3fFile(_ name: String, in folder: URL) throws -> URL {
        let url = folder.appending(path: name)
        try Data([1, 2, 3]).write(to: url)
        return url
    }

    private final class Export3fCalls: @unchecked Sendable {
        private let lock = NSLock()
        private var made: [URL] = []
        private var checks = 0
        var exported: [URL] { lock.withLock { made } }
        var checked: Int { lock.withLock { checks } }
        func add(_ url: URL) { lock.withLock { made.append(url) } }
        func check() -> Int { lock.withLock { checks += 1; return checks } }
    }

    /// A sheet whose runner writes `<folder>/<stem>.<ext>` and whose neural check is `check`.
    private func export3fModel(_ files: [URL], calls: Export3fCalls, check: @escaping NeuralExportCheck.Check) -> ExportSheetModel {
        ExportSheetModel(request: ExportAsk(files: files, persona: "dinidh", startFolder: nil, protectedFolders: []), preferences: export3fDefaults,
                         year: 2031, runner: { original, folder, settings, _, _ in
                             let target = folder.appending(path: original.deletingPathExtension().lastPathComponent + "." + settings.format.fileExtension)
                             try? Data([9]).write(to: target)
                             calls.add(target)
                             return .done
                         }, pixels: { _ in nil }, calibrator: { _, _ in nil }, planDelay: .zero, neuralCheck: check)
    }

    private func export3fContents(_ folder: URL) throws -> [String] {
        try fm.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix(".") }
    }

    // MARK: The check

    func testNoStrokesIsNotBlocked() {
        XCTAssertEqual(NeuralExportCheck.verdict(reading: .strokes([]), state: nil, sidecar: export3fSidecar), .none)
        XCTAssertNil(NeuralExportCheck.blocking(.none, export3fSettings(.tiff, bitDepth: 16, colour: .adobeRGB)))
    }

    func testAStaleStrokeBlocks() {
        let verdict = NeuralExportCheck.verdict(reading: .strokes([export3fStroke(hash: "made-over-older-edits")]), state: export3fState(),
                                                sidecar: export3fSidecar, read: { _, _ in self.export3fChecker(4, 4) })
        XCTAssertEqual(verdict, .blocked(.stale(count: 1)))
        XCTAssertEqual(NeuralExportCheck.blocking(verdict, export3fSettings(.jpeg)), .stale(count: 1))
    }

    func testAMissingPatchBlocks() {
        let state = export3fState()
        let verdict = NeuralExportCheck.verdict(reading: .strokes([export3fStroke(hash: export3fFresh(state))]), state: state,
                                                sidecar: export3fSidecar, read: { _, _ in nil })
        XCTAssertEqual(verdict, .blocked(.missing(count: 1)))
    }

    func testANewerFormatOrUnreadableStrokesBlock() {
        let state = export3fState()
        let stroke = export3fStroke(hash: export3fFresh(state))
        let read: NeuralComposite.Reader = { _, _ in self.export3fChecker(4, 4) }
        XCTAssertEqual(NeuralExportCheck.verdict(reading: .newer(2, [stroke]), state: state, sidecar: export3fSidecar, read: read), .blocked(.unreadable))
        XCTAssertEqual(NeuralExportCheck.verdict(reading: .corrupt, state: state, sidecar: export3fSidecar, read: read), .blocked(.unreadable))
    }

    func testConstrainCropBlocks() {
        let state = export3fState(#"{"geometry":{"vertical":20,"constrain_crop":true}}"#)
        let verdict = NeuralExportCheck.verdict(reading: .strokes([export3fStroke(hash: export3fFresh(state))]), state: state,
                                                sidecar: export3fSidecar, read: { _, _ in self.export3fChecker(4, 4) })
        XCTAssertEqual(verdict, .blocked(.constrainedCrop))
    }

    func testUnreadableEditsBlock() {
        let verdict = NeuralExportCheck.verdict(reading: .strokes([export3fStroke(hash: "any")]), state: nil, sidecar: export3fSidecar)
        XCTAssertEqual(verdict, .blocked(.noState))
    }

    func testACurrentHealExportsOnlyAt8BitSRGB() throws {
        let state = export3fState()
        let verdict = NeuralExportCheck.verdict(reading: .strokes([export3fStroke(hash: export3fFresh(state))]), state: state,
                                                sidecar: export3fSidecar, read: { _, _ in self.export3fChecker(4, 4) })
        guard case let .current(layer) = verdict else { return XCTFail("expected a current layer, got \(verdict)") }
        XCTAssertEqual(layer.strokeIDs, [export3fID])
        XCTAssertNil(NeuralExportCheck.blocking(verdict, export3fSettings(.jpeg)))
        XCTAssertNil(NeuralExportCheck.blocking(verdict, export3fSettings(.png)))
        XCTAssertEqual(NeuralExportCheck.blocking(verdict, export3fSettings(.png, bitDepth: 16)), .sixteenBit)
        XCTAssertEqual(NeuralExportCheck.blocking(verdict, export3fSettings(.tiff, bitDepth: 16)), .sixteenBit)
        XCTAssertEqual(NeuralExportCheck.blocking(verdict, export3fSettings(.jpeg, colour: .displayP3)), .wideColour)
        XCTAssertEqual(NeuralExportCheck.blocking(verdict, export3fSettings(.jxl)), .jpegXL, "SM1: a heal can't be drawn into a JPEG XL")
    }

    func testEveryReasonIsPlainWords() {
        let blocks: [NeuralExportCheck.Block] = [.stale(count: 1), .stale(count: 3), .missing(count: 1), .missing(count: 2), .unreadable,
                                                 .constrainedCrop, .noFraming, .noState, .sixteenBit, .wideColour, .jpegXL]
        for block in blocks {
            let words = ExportWords.neural(block)
            XCTAssertFalse(words.isEmpty)
            XCTAssertFalse(words.contains("\u{2014}"), words)
            XCTAssertFalse(words.contains(" \u{2013} "), words)
        }
        XCTAssertTrue(ExportWords.neural(.stale(count: 1)).contains("Redo fill"))
    }

    // MARK: The sheet: all or nothing, each blocked photo named

    func testOneBlockedPhotoTurnsExportOffNamingIt() async throws {
        let shoot = try export3fFolder("Shoot")
        let (good, bad) = (try export3fFile("A.RAF", in: shoot), try export3fFile("B.RAF", in: shoot))
        let calls = Export3fCalls()
        let m = export3fModel([good, bad], calls: calls) { url in url.lastPathComponent == "B.RAF" ? .blocked(.stale(count: 1)) : .none }
        let out = try export3fFolder("Out")
        m.chooseDestination(out)
        await m.settled()
        let blocker = try XCTUnwrap(m.startBlocker)
        XCTAssertFalse(m.canStart)
        XCTAssertTrue(blocker.contains("B.RAF"), blocker)
        XCTAssertTrue(blocker.contains(ExportWords.neural(.stale(count: 1))), blocker)
        XCTAssertFalse(blocker.contains("A.RAF"), blocker)
        await m.run()
        XCTAssertEqual(calls.exported, [], "nothing is exported")
        XCTAssertEqual(try export3fContents(out), [])
    }

    func testAHealThatGoesStaleBeforeTheRunStopsTheWholeExport() async throws {
        let shoot = try export3fFolder("Shoot")
        let files = [try export3fFile("A.RAF", in: shoot), try export3fFile("B.RAF", in: shoot)]
        let calls = Export3fCalls()
        // The list's checks (two) pass; the run's own checks find B stale.
        let m = export3fModel(files, calls: calls) { url in
            calls.check() > 2 && url.lastPathComponent == "B.RAF" ? .blocked(.missing(count: 1)) : .none
        }
        let out = try export3fFolder("Out")
        m.chooseDestination(out)
        await m.settled()
        XCTAssertTrue(m.canStart)
        await m.run()
        guard case let .finished(summary) = m.phase else { return XCTFail("expected a finished export") }
        XCTAssertEqual(summary.exported, 0)
        XCTAssertEqual(summary.failed.map(\.name), ["B.RAF"])
        XCTAssertEqual(summary.failed.first?.words, ExportWords.neural(.missing(count: 1)))
        XCTAssertEqual(calls.exported, [], "no partial finals")
        XCTAssertEqual(try export3fContents(out), [])
    }

    func testA16BitExportOfAHealedPhotoIsOffUntil8BitIsChosen() async throws {
        let shoot = try export3fFolder("Shoot")
        let photo = try export3fFile("A.RAF", in: shoot)
        let calls = Export3fCalls()
        let layer = export3fLayer()
        let m = export3fModel([photo], calls: calls) { _ in .current(layer) }
        m.format = .png
        m.chooseDestination(try export3fFolder("Out"))
        await m.settled()
        XCTAssertEqual(m.bitDepth, 16)
        XCTAssertTrue(m.startBlocker?.contains(ExportWords.neural(.sixteenBit)) == true, m.startBlocker ?? "")
        m.bitDepth = 8
        XCTAssertNil(m.startBlocker)
        await m.run()
        XCTAssertEqual(calls.exported.map(\.lastPathComponent), ["A.png"])
    }

    // MARK: The composite in the exported file

    func testThePNGFinalMatchesTheLoupeCompositeExactly() throws {
        let grey = try export3fGrey(100, 80)
        let file = export3fRoot.appending(path: "A.png")
        try export3fWrite(grey, as: "public.png", to: file)
        let patch = export3fChecker(4, 4)
        let layer = export3fLayer()
        XCTAssertNil(NeuralExportComposite.draw(layer, into: file, settings: export3fSettings(.png), read: { _, _ in patch }))
        let exported = try export3fRead(file)
        let loupe = try XCTUnwrap(NeuralComposite.rendered(NeuralComposite.apply(layer, to: grey, cropOff: false, read: { _, _ in patch }).image))
        XCTAssertEqual(exported.width, 100)
        XCTAssertEqual(exported.height, 80)
        for y in 0..<80 {
            for x in 0..<100 { XCTAssertEqual(export3fPixel(exported, x, y), export3fPixel(loupe, x, y), "pixel \(x),\(y)") }
        }
        let (red, blue, outside) = (export3fPixel(exported, 10, 20), export3fPixel(exported, 11, 20), export3fPixel(exported, 50, 50))
        XCTAssertNotEqual(red, outside, "the heal shows")
        XCTAssertNotEqual(red, blue, "the checkerboard is not smoothed away")
        XCTAssertGreaterThan(Int(red[0]), 180)
        XCTAssertGreaterThan(Int(blue[2]), 180)
    }

    func testAResizedFinalPlacesThePatchByProportion() throws {
        let grey = try export3fGrey(50, 40)
        let file = export3fRoot.appending(path: "Half.png")
        try export3fWrite(grey, as: "public.png", to: file)
        let patch = export3fChecker(8, 8, cell: 4)
        let layer = export3fLayer(rect: PixelRect(x: 40, y: 40, width: 8, height: 8))
        XCTAssertNil(NeuralExportComposite.draw(layer, into: file, settings: export3fSettings(.png), read: { _, _ in patch }))
        let exported = try export3fRead(file)
        let loupe = try XCTUnwrap(NeuralComposite.rendered(NeuralComposite.apply(layer, to: grey, cropOff: false, read: { _, _ in patch }).image))
        XCTAssertEqual(exported.rgba, loupe.rgba)
        XCTAssertNotEqual(export3fPixel(exported, 21, 21), export3fPixel(exported, 5, 5))
    }

    func testTheJPEGFinalCarriesTheHeal() throws {
        let grey = try export3fGrey(96, 96)
        let file = export3fRoot.appending(path: "A.jpg")
        try export3fWrite(grey, as: "public.jpeg", to: file)
        let patch = export3fChecker(32, 32, cell: 16)
        let layer = NeuralComposite.Layer(sidecar: export3fSidecar,
                                          patches: [.init(id: export3fID, basis: .init(w: 96, h: 96), rect: PixelRect(x: 32, y: 32, width: 32, height: 32), stale: false)],
                                          framing: .init())
        var settings = export3fSettings(.jpeg)
        settings.quality = 100
        XCTAssertNil(NeuralExportComposite.draw(layer, into: file, settings: settings, read: { _, _ in patch }))
        let exported = try export3fRead(file)
        let red = export3fPixel(exported, 40, 40)
        let blue = export3fPixel(exported, 56, 40)
        let outside = export3fPixel(exported, 10, 10)
        XCTAssertGreaterThan(Int(red[0]), 170, "\(red)")
        XCTAssertLessThan(Int(red[2]), 70, "\(red)")
        XCTAssertGreaterThan(Int(blue[2]), 170, "\(blue)")
        XCTAssertEqual(Int(outside[0]), 128, accuracy: 6)
    }

    func testA16BitFileIsNeverDrawnInto() throws {
        let grey = try export3fGrey(20, 20)
        let file = export3fRoot.appending(path: "Deep.png")
        try export3fWrite(grey, as: "public.png", to: file)
        let before = try Data(contentsOf: file)
        let problem = NeuralExportComposite.draw(export3fLayer(), into: file, settings: export3fSettings(.png, bitDepth: 16),
                                                 read: { _, _ in self.export3fChecker(4, 4) })
        XCTAssertNotNil(problem)
        XCTAssertEqual(try Data(contentsOf: file), before, "the file is left as it was")
    }

    func testAMissingPatchAtDrawTimeLeavesTheFileAlone() throws {
        let grey = try export3fGrey(100, 80)
        let file = export3fRoot.appending(path: "Gone.png")
        try export3fWrite(grey, as: "public.png", to: file)
        let before = try Data(contentsOf: file)
        XCTAssertNotNil(NeuralExportComposite.draw(export3fLayer(), into: file, settings: export3fSettings(.png), read: { _, _ in nil }))
        XCTAssertEqual(try Data(contentsOf: file), before)
    }
}
