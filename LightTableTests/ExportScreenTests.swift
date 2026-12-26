//
//  ExportScreenTests.swift
//  LightTableTests
//
//  EXPORT-SCREEN: the Export sheet's ticks, its tied width, height and scale, the settings each photo is then made with,
//  the preview (what it is made with, one at a time, stopped by another photo or a closed sheet, never denoising), and
//  the sheet drawn off screen at two sizes. Fake engines and made-up files in a unique $TMPDIR folder.
//

import AppKit
import LightTableKit
import SwiftUI
import XCTest

@MainActor
final class ExportScreenTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var out: URL!

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableExportScreen-\(UUID().uuidString)", directoryHint: .isDirectory)
        out = root.appending(path: "Out", directoryHint: .isDirectory)
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
    }

    private func photo(_ name: String, in folder: String = "Originals") throws -> URL {
        let folder = root.appending(path: folder, directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name)
        try Data([1, 2, 3]).write(to: url)
        return url
    }

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [(name: String, settings: ExportSettings)] = []
        var made: [(name: String, settings: ExportSettings)] { lock.withLock { all } }
        func add(_ name: String, _ settings: ExportSettings) { lock.withLock { all.append((name, settings)) } }
    }

    private let recorder = Recorder()

    /// Each photo's size as it is shown, by file name; `header`, what every file's header says when that differs.
    private func model(_ files: [URL], sizes: [String: CGSize] = [:], header: CGSize? = nil, document: @escaping @Sendable (URL) -> String? = { _ in nil },
                       preferences: PreferencesStore = PreferencesStore(folder: nil), quickRaw: Bool = false,
                       calibrator: @escaping ExportSheetModel.Calibrator = { _, _ in nil },
                       waits: @escaping @Sendable (ExportItem) async -> Bool = { _ in false }) -> ExportSheetModel {
        let size: @Sendable (URL) -> CGSize? = { sizes[$0.lastPathComponent] }
        var ask = ExportAsk(files: files)
        ask.quickRaw = quickRaw
        return ExportSheetModel(request: ask, preferences: preferences, year: 2031, runner: { [recorder] original, folder, settings, _, _ in
            recorder.add(original.lastPathComponent, settings)
            let name = original.deletingPathExtension().lastPathComponent + "." + settings.format.fileExtension
            try? Data([1]).write(to: folder.appending(path: name))
            return .done
        }, pixels: { url in (header ?? size(url)).map { (Int($0.width), Int($0.height)) } }, calibrator: calibrator, planDelay: .zero,
           neuralCheck: { _ in .none }, document: document, shown: size, waitsForDenoise: waits)
    }

    private let landscape = CGSize(width: 6_000, height: 4_000)
    private let portrait = CGSize(width: 3_840, height: 5_760)

    // MARK: Ticks

    func testAPhotoLeftOutIsNeitherListedNorMade() async throws {
        let (a, b, c) = (try photo("a.cr2"), try photo("b.cr2"), try photo("c.cr2"))
        let m = model([a, b, c])
        m.chooseDestination(out)
        m.setKept(false, [ExportItem(original: b, version: nil)])
        await m.settled()
        XCTAssertEqual(m.plan.map(\.original), [a, c])
        XCTAssertEqual(m.fileCount, 2)
        await m.run()
        XCTAssertEqual(recorder.made.map(\.name), ["a.cr2", "c.cr2"])
        XCTAssertFalse(fm.fileExists(atPath: out.appending(path: "b.jpg").path))
    }

    func testTheNumberOfAPhotoLeftOutIsNotKeptForIt() async throws {
        let (one, two) = (try photo("a.cr2", in: "One"), try photo("a.cr2", in: "Two"))
        let m = model([one, two])
        m.chooseDestination(out)
        await m.settled()
        XCTAssertEqual(m.plan.compactMap { $0.target?.lastPathComponent }, ["a.jpg", "a-2.jpg"])
        m.setKept(false, [ExportItem(original: one, version: nil)])
        await m.settled()
        XCTAssertEqual(m.plan.compactMap { $0.target?.lastPathComponent }, ["a.jpg"])
    }

    func testEveryPhotoLeftOutStopsTheExportAndTickingBringsItBack() async throws {
        let files = [try photo("a.cr2"), try photo("b.cr2")]
        let m = model(files)
        m.chooseDestination(out)
        m.setKept(false, m.request.items)
        await m.settled()
        XCTAssertEqual(m.startBlocker, ExportWords.blockedAllLeftOut)
        await m.run()
        XCTAssertTrue(recorder.made.isEmpty)
        m.setKept(true, m.request.items)
        await m.settled()
        XCTAssertNil(m.startBlocker)
        XCTAssertEqual(m.plan.count, 2)
    }

    func testTicksDoNotChangeOnceTheExportBegan() async throws {
        let m = model([try photo("a.cr2"), try photo("b.cr2")])
        m.chooseDestination(out)
        await m.run()
        m.setKept(false, m.request.items)
        XCTAssertTrue(m.leftOut.isEmpty)
    }

    // MARK: Width, height and scale

    private func sized(_ size: CGSize, document: @escaping @Sendable (URL) -> String? = { _ in nil }) async throws -> (ExportSheetModel, ExportItem.Key) {
        let m = model([try photo("a.cr2")], sizes: ["a.cr2": size], document: document)
        await m.readPhotos()
        return (m, m.request.items[0].key)
    }

    func testAWidthOrHeightTypedComesOutAsTypedInThePhotosShape() async throws {
        for size in [landscape, portrait, CGSize(width: 5_000, height: 5_000), CGSize(width: 5_616, height: 3_744), CGSize(width: 997, height: 4_001)] {
            let (m, key) = try await sized(size)
            for asked in [1, 2, 333, 640, 801, 996] {
                m.setSide(.width, String(asked))
                XCTAssertEqual(m.outputSize(of: key)?.width, asked, "\(size) at \(asked) wide")
                m.setSide(.height, String(asked))
                XCTAssertEqual(m.outputSize(of: key)?.height, asked, "\(size) at \(asked) high")
            }
        }
    }

    func testTheThreeFollowEachOther() async throws {
        let (m, key) = try await sized(portrait)
        XCTAssertEqual(m.outputSize(of: key), .init(width: 3_840, height: 5_760))
        XCTAssertEqual(m.shownScale, 100)
        XCTAssertEqual(m.shownLongEdge, "5760")
        m.setSide(.width, "1920")
        XCTAssertEqual(m.outputSize(of: key), .init(width: 1_920, height: 2_880))
        XCTAssertEqual(m.shownScale, 50)
        XCTAssertEqual(m.settings.longEdge, 2_880)
        m.setScale(25)
        XCTAssertEqual(m.outputSize(of: key), .init(width: 960, height: 1_440))
        XCTAssertEqual(m.shownLongEdge, "1440")
        m.setLongEdge("576")
        XCTAssertNil(m.scale, "a long edge typed ends the scale")
        XCTAssertEqual(m.shownScale, 10)
    }

    func testNothingIsEnlargedAndTextThatIsNoNumberStopsTheExport() async throws {
        let (m, key) = try await sized(landscape)
        m.setSide(.width, "9000")
        XCTAssertTrue(m.fullSize)
        XCTAssertEqual(m.outputSize(of: key), .init(width: 6_000, height: 4_000))
        m.chooseDestination(out)
        m.setSide(.height, "")
        await m.settled()
        XCTAssertNil(m.outputSize(of: key))
        XCTAssertFalse(m.canStart, "an emptied field never exports at full size")
        m.setScale(100)
        await m.settled()
        XCTAssertTrue(m.canStart)
    }

    func testTheSizeIsTheCropsAsTurned() async throws {
        let crop = #"{"orientation": "Rotate90", "crop": {"geometry": {"rect": {"x0": 0, "y0": 0.25, "x1": 0.5, "y1": 0.75}, "angle": 0}}}"#
        let (m, key) = try await sized(landscape, document: { _ in crop })
        XCTAssertEqual(m.outputSize(of: key), .init(width: 2_000, height: 3_000))
    }

    func testAScaleIsEachPhotosOwnAndALongEdgeIsShared() async throws {
        let m = model([try photo("a.cr2"), try photo("b.cr2")], sizes: ["a.cr2": landscape, "b.cr2": CGSize(width: 2_000, height: 3_000)])
        await m.readPhotos()
        m.chooseDestination(out)
        m.setSide(.width, "500")
        XCTAssertTrue(m.fullSize, "a width is for one photo")
        m.setScale(50)
        await m.run()
        XCTAssertEqual(recorder.made.map(\.settings.longEdge), [3_000, 1_500])
    }

    func testAScaledPhotoWhoseSizeCantBeReadIsRefusedNeverMadeAtFullSize() async throws {
        let m = model([try photo("a.cr2"), try photo("b.cr2")], sizes: ["a.cr2": landscape])
        m.chooseDestination(out)
        m.setScale(50)
        await m.run()
        XCTAssertEqual(recorder.made.map(\.name), ["a.cr2"])
        XCTAssertEqual(m.plan.last?.refusal, ExportWords.sizeUnknown)
    }

    func testAWidthGivesTheExporterWhatTheSameLongEdgeGaveBefore() async throws {
        let file = try photo("a.cr2")
        let before = model([file], sizes: ["a.cr2": landscape])
        before.fullSize = false
        before.longEdgeText = "3000"
        before.chooseDestination(out)
        await before.run()
        let now = model([file], sizes: ["a.cr2": landscape])
        await now.readPhotos()
        now.setSide(.width, "3000")
        now.chooseDestination(out)
        await now.run()
        XCTAssertEqual(recorder.made.count, 2)
        XCTAssertEqual(recorder.made[0].settings, recorder.made[1].settings)
        XCTAssertEqual(recorder.made[0].settings, ExportSettings(format: .jpeg, longEdge: 3_000))
    }

    func testAScaleIsKeptForNextTimeAndDoesNotOutliveAnotherSize() async throws {
        let store = PreferencesStore(folder: nil)
        let file = try photo("a.cr2")
        func open() -> ExportSheetModel { model([file], sizes: ["a.cr2": landscape], preferences: store, quickRaw: true) }
        let first = open()
        first.setScale(50)
        first.chooseDestination(out)
        await first.run()
        let second = open()
        XCTAssertEqual(second.scale, 50)
        second.setLongEdge("3000")
        second.chooseDestination(out)
        await second.run()
        let third = open()
        XCTAssertNil(third.scale)
        XCTAssertEqual(third.longEdge, 3_000)
    }

    // MARK: The totals

    func testTheTotalsCountTheFilesAndTheDenoises() async throws {
        let (a, b) = (try photo("a.cr2"), try photo("b.cr2"))
        let m = model([a, b], waits: { $0.original.lastPathComponent == "b.cr2" })
        await m.readPhotos()
        m.chooseDestination(out)
        await m.settled()
        XCTAssertEqual(m.denoisedFirst, 1)
        m.alsoLowRes = true
        XCTAssertEqual(m.fileCount, 4)
        m.setKept(false, [ExportItem(original: b, version: nil)])
        await m.settled()
        XCTAssertEqual(m.denoisedFirst, 0)
        XCTAssertEqual(ExportWords.totals(files: 2, bytes: 46_000_000, lowRes: true), "2 files, about 46 MB, and 2 low-res PNGs.")
        XCTAssertEqual(ExportWords.totals(files: 1, bytes: nil, lowRes: false), "1 file.")
    }

    /// The estimate is the crop's, not the whole photo's: with a quality, with a scale, and from a measured render.
    func testTheEstimateIsForTheCroppedSize() async throws {
        let crop = #"{"orientation": "Rotate90", "crop": {"geometry": {"rect": {"x0": 0, "y0": 0.25, "x1": 0.5, "y1": 0.75}, "angle": 0}}}"#
        let m = model([try photo("a.cr2")], sizes: ["a.cr2": landscape], document: { _ in crop }, calibrator: { _, _ in 1_000_000 })
        m.chooseDestination(out)
        await m.settled()
        let line = try XCTUnwrap(m.plan.first)
        let rate = ExportSheetModel.jpegBytesPerPixel(quality: m.quality)
        XCTAssertEqual(Double(try XCTUnwrap(m.estimatedBytes(for: line))), 2_000 * 3_000 * rate, accuracy: 2)
        m.setScale(50)
        await m.settled()
        XCTAssertEqual(Double(try XCTUnwrap(m.estimatedBytes(for: try XCTUnwrap(m.plan.first)))), 1_000 * 1_500 * rate, accuracy: 2)
        m.setScale(100)
        m.format = .tiff
        await m.settled()
        await m.calibrated()
        XCTAssertEqual(Double(try XCTUnwrap(m.estimatedBytes(for: try XCTUnwrap(m.plan.first)))), 9_000_000, accuracy: 20_000,
                       "1 MB measured at a third of the crop's long edge")
    }

    /// A portrait RAW's header gives its sides unturned; the crop is of the photo as shown.
    func testAPortraitPhotosEstimateFollowsItsCropAsShown() async throws {
        let crop = #"{"crop": {"geometry": {"rect": {"x0": 0.2, "y0": 0.1, "x1": 0.8, "y1": 0.9}, "angle": 0}}}"#
        let m = model([try photo("a.cr2")], sizes: ["a.cr2": portrait], header: CGSize(width: 5_760, height: 3_840), document: { _ in crop })
        await m.readPhotos()
        m.chooseDestination(out)
        m.setLongEdge("2304")
        await m.settled()
        XCTAssertEqual(m.outputSize(of: m.request.items[0].key), .init(width: 1_152, height: 2_304))
        XCTAssertEqual(Double(try XCTUnwrap(m.estimatedBytes(for: try XCTUnwrap(m.plan.first)))),
                       1_152 * 2_304 * ExportSheetModel.jpegBytesPerPixel(quality: m.quality), accuracy: 2)
    }

    func testTheFolderIsShownByItsLastTwoParts() {
        XCTAssertEqual(ExportWords.shortPath(URL(fileURLWithPath: "/Users/x/Shoot/Finals", isDirectory: true)), "Shoot/Finals")
        XCTAssertEqual(ExportWords.shortPath(URL(fileURLWithPath: "/Finals", isDirectory: true)), "Finals")
    }

    // MARK: The preview

    private actor PreviewEngine: EditorEngine {
        nonisolated let info = LightTableKit.EngineInfo(version: "test", process: 0)
        nonisolated let key = "test"
        nonisolated let draftsAndRegions = true
        private(set) var opened: [String] = []
        private(set) var edits: [[String]] = []
        private(set) var closed = 0
        private(set) var renders = 0
        private var held: [CheckedContinuation<Void, Never>] = []
        private var holds: Bool

        init(holds: Bool = false) { self.holds = holds }

        func release() {
            holds = false
            held.forEach { $0.resume() }
            held = []
        }

        func open(_ original: URL) async throws -> PhotoID {
            opened.append(original.lastPathComponent)
            return PhotoID(original.lastPathComponent)
        }
        func settings(of photo: PhotoID) async throws -> String { "{}" }
        func setSettings(_ json: String, of photo: PhotoID) async throws {}
        func setEdits(_ arguments: [String], of photo: PhotoID) async throws { edits.append(arguments) }
        func closePhoto(_ photo: PhotoID) async { closed += 1 }
        func render(_ request: RenderRequest) async throws -> RenderedImage { try await render(request, priority: .editor) }
        func render(_ request: RenderRequest, priority: RenderPriority) async throws -> RenderedImage {
            renders += 1
            if holds { await withCheckedContinuation { held.append($0) } }
            return RenderedImage(width: 2, height: 2, stride: 8, rgba: Data(repeating: 255, count: 16), requestID: request.requestID)
        }
        func develop(_ original: URL, to target: URL, maxPixelSize: Int) async throws {}
        func fullSize(_ original: URL) async throws -> CGImage { throw RenderEngineError.cancelled }
        func fullSize(of photo: PhotoID) async throws -> CGImage { throw RenderEngineError.cancelled }
    }

    private let box = FitRenderSize.Box(width: 200, height: 100)
    private func item(_ name: String) -> ExportItem { ExportItem(original: URL(fileURLWithPath: "/shoot/\(name)"), version: nil) }

    private func wait(_ what: String, _ until: () async -> Bool) async throws {
        for _ in 0..<400 {
            if await until() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("timed out waiting for \(what)")
    }

    func testThePreviewIsMadeWithTheRecipeAndSaysWhatItLeavesOut() async throws {
        let engine = PreviewEngine()
        let preview = ExportPreviewModel(engine: engine, rest: .zero) { _, _ in
            .init(arguments: ["--set", "light.exposure=1"], waitsForDenoise: true, notes: [ExportPreviewWords.notDenoised("its denoised file isn't there")])
        }
        preview.show(item("a.cr2"))
        let picture = await preview.picture(of: item("a.cr2"), box: box)
        XCTAssertNotNil(picture)
        XCTAssertEqual(preview.notes, ["Shown without Neural Denoise: its denoised file isn't there. Export makes it first."])
        let (edits, opened, closed) = (await engine.edits, await engine.opened, await engine.closed)
        XCTAssertEqual(edits, [["--set", "light.exposure=1"]])
        XCTAssertEqual(opened.count, closed)
    }

    func testAnotherPhotoWaitsForTheStepUnderWayAndTakesThePlaceOfTheFirst() async throws {
        let engine = PreviewEngine(holds: true)
        let blend = PictureBlend(source: URL(fileURLWithPath: "/shoot/a.superdenoise.dng"), stamp: nil, amount: 0.5)
        let preview = ExportPreviewModel(engine: engine, rest: .zero) { item, _ in
            .init(blend: item.original.lastPathComponent == "a.cr2" ? blend : nil)
        }
        let (a, b) = (item("a.cr2"), item("b.cr2"))
        preview.show(a)
        let first = Task { await preview.picture(of: a, box: self.box) }
        try await wait("the first render") { await engine.renders == 1 }
        preview.show(b)
        let second = Task { await preview.picture(of: b, box: self.box) }
        try await Task.sleep(for: .milliseconds(50))
        let during = await engine.opened
        XCTAssertEqual(during, ["a.cr2"], "one photo at a time")
        await engine.release()
        let (one, two) = (await first.value, await second.value)
        XCTAssertNil(one, "it is not the photo on show any more")
        XCTAssertNotNil(two)
        let (opened, closed) = (await engine.opened, await engine.closed)
        XCTAssertEqual(opened, ["a.cr2", "b.cr2"], "the first photo's second picture is never begun")
        XCTAssertEqual(closed, 2)
    }

    func testAClosedSheetRendersNothingMore() async throws {
        let engine = PreviewEngine()
        let preview = ExportPreviewModel(engine: engine, rest: .milliseconds(50)) { _, _ in .init() }
        let a = item("a.cr2")
        preview.show(a)
        let asked = Task { await preview.picture(of: a, box: self.box) }
        await Task.yield()
        preview.close()
        let picture = await asked.value
        XCTAssertNil(picture)
        preview.show(item("b.cr2"))
        let later = await preview.picture(of: item("b.cr2"), box: box)
        XCTAssertNil(later)
        let opened = await engine.opened
        XCTAssertEqual(opened, [])
    }

    /// The preview's source names no way to start a denoise: it only reads the export's plan.
    func testThePreviewCannotStartADenoise() throws {
        let model = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "LightTable/Model/ExportPreview.swift")
        let source = try String(contentsOf: model, encoding: .utf8)
        for word in ["SuperDenoiseExport.make", "superDenoiseMake", "sharedRunner", "SuperDenoiseRunner", "exportAll"] {
            XCTAssertFalse(source.contains(word), word)
        }
    }

    // MARK: The list's thumbnails

    func testAThumbnailIsTheDevelopedPreviewOfItsOwnVersionOnceThereIsOne() throws {
        let raw = try photo("a.cr2")
        let version = PhotoVersion(id: "8f2c0000-0000-0000-0000-000000000000", name: "Agencia", created: "2026-12-04T10:00:00Z",
                                   basedOn: VersionFile.mainID, basedOnName: "Main", edit: VersionEdit(document: #"{"a":1}"#))
        XCTAssertNil(DevelopedOriginals.cached(raw, key: "a.cr2", in: root), "no edits")
        let sidecar = raw.deletingPathExtension().appendingPathExtension("xmp")
        try Data("""
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:lc="http://ns.lightcraft.app/lc/1.0/"><lc:settings>{"version":1,"process":8,"light":{"exposure":0.7}}</lc:settings></rdf:Description></rdf:RDF></x:xmpmeta>
        """.utf8).write(to: sidecar)
        XCTAssertNil(DevelopedOriginals.cached(raw, key: "a.cr2", in: root), "edited, nothing developed yet")

        let first = try XCTUnwrap(DevelopedPreviews.url(of: raw, sidecar: sidecar, key: "a.cr2", in: root, engine: "embedded"))
        try fm.createDirectory(at: first.deletingLastPathComponent(), withIntermediateDirectories: true)
        FakeCLI.jpeg(width: 10, height: 10, to: first)
        XCTAssertEqual(DevelopedOriginals.cached(raw, key: "a.cr2", in: root), first)
        XCTAssertNil(DevelopedOriginals.cached(raw, version: version, key: "a.cr2", in: root), "never version 1's look for another version")

        let second = try XCTUnwrap(DevelopedPreviews.url(of: raw, version: version, key: "a.cr2", in: root))
        FakeCLI.jpeg(width: 10, height: 10, to: second)
        XCTAssertEqual(DevelopedOriginals.cached(raw, version: version, key: "a.cr2", in: root), second)
    }

    // MARK: The sheet

    func testTheSheetFitsThirteenInchScreens() {
        for visible in [CGSize(width: 1_440, height: 805), CGSize(width: 1_280, height: 705), CGSize(width: 1_710, height: 1_010)] {
            let size = ExportSheet.size(on: visible)
            XCTAssertLessThanOrEqual(size.width, visible.width)
            XCTAssertLessThanOrEqual(size.height, visible.height)
        }
        XCTAssertEqual(ExportSheet.size(on: CGSize(width: 2_560, height: 1_400)), ExportSheet.largest)
    }

    /// Drawn off screen at both sizes, before and after an export: always the size given. The pictures are attached to be looked at.
    func testTheSheetKeepsItsSizeAtEveryPhase() async throws {
        let files = [try photo("a.cr2"), try photo("b.cr2"), try photo("c.cr2")]
        for size in [ExportSheet.largest, ExportSheet.size(on: CGSize(width: 1_280, height: 705))] {
            let m = model(files, sizes: ["a.cr2": landscape, "b.cr2": portrait, "c.cr2": landscape], waits: { $0.original.lastPathComponent == "a.cr2" })
            await m.readPhotos()
            try snapshot(m, size, "no folder")
            m.chooseDestination(out)
            m.setKept(false, [m.request.items[2]])
            await m.settled()
            try snapshot(m, size, "ready")
            await m.run()
            try snapshot(m, size, "finished")
        }
    }

    private func snapshot(_ model: ExportSheetModel, _ size: CGSize, _ name: String) throws {
        let host = NSHostingView(rootView: ExportSheet(model: model, size: size))
        XCTAssertEqual(host.fittingSize, size, name)
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let picture = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: picture)
        let attachment = XCTAttachment(data: try XCTUnwrap(picture.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
        attachment.name = "Export sheet \(Int(size.width)) x \(Int(size.height)), \(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
