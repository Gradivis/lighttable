//
//  ExportSheetModelTests.swift
//  LightTableTests
//
//  E2: the Export sheet's model (ExportJob.swift) against FakeFinalExporter and made-up files
//  in a unique $TMPDIR folder (removed with the run root at bundle end). Selection in, ExportSettings and ExportMetadata out, the
//  credit checkbox, the remembered folder per persona, the list of paths, cancel between photos, the result line, and
//  the one flag every entry point sets.
//

import LightTableKit
import XCTest

@MainActor
final class ExportSheetModelTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var defaults: PreferencesStore!

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableExportE2-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defaults = PreferencesStore(folder: nil)
        ExportCredits.save(ExampleCredits.records, in: defaults)
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func file(_ name: String, in folder: URL) throws -> URL {
        let url = folder.appending(path: name)
        try Data([1, 2, 3]).write(to: url)
        return url
    }

    private func request(_ files: [URL], persona: String? = "dinidh", start: URL? = nil, protected: [URL] = []) -> ExportAsk {
        ExportAsk(files: files, persona: persona, startFolder: start, protectedFolders: protected)
    }

    /// What reached the exporter: the settings of each call (FakeFinalExporter records the rest).
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [ExportSettings] = []
        var settings: [ExportSettings] { lock.withLock { all } }
        func add(_ settings: ExportSettings) { lock.withLock { all.append(settings) } }
    }

    private let recorder = Recorder()

    /// A model whose runner is a FakeFinalExporter making `<folder>/<stem>.<ext>`, recording the settings it is given.
    private func model(_ request: ExportAsk, fake: FakeFinalExporter = FakeFinalExporter(), year: Int = 2031,
                       pixels: @escaping (URL) -> (width: Int, height: Int)? = { _ in nil },
                       calibrator: @escaping ExportSheetModel.Calibrator = { _, _ in nil },
                       before: @escaping @Sendable () async -> Void = {}) -> ExportSheetModel {
        ExportSheetModel(request: request, preferences: defaults, year: year, runner: { [recorder] original, folder, settings, metadata, _ in
            recorder.add(settings)
            let target = folder.appending(path: original.deletingPathExtension().lastPathComponent + "." + settings.format.fileExtension)
            let result = await fake.export(original, to: target, expecting: nil, metadata: metadata)
            await before()
            return result
        }, pixels: pixels, calibrator: calibrator, planDelay: .zero)
    }

    // MARK: Choices in, settings and credit out

    func testDefaultsGiveTheDecidedSettingsAndTheCredit() throws {
        let shoot = try folder("Originals")
        let m = model(request([try file("a.jpg", in: shoot)]), year: 2031)
        XCTAssertEqual(m.settings, ExportSettings(format: .jpeg, quality: 98, longEdge: nil, colourSpace: .sRGB, bitDepth: 8))
        XCTAssertTrue(m.creditAvailable)
        XCTAssertTrue(m.addCredit, "on by default when the persona has a credit")
        XCTAssertEqual(m.metadata.artist, "Dinidh O'Brien")
        XCTAssertTrue(try XCTUnwrap(m.metadata.copyright).contains("© 2031 "), "the export year")
        m.addCredit = false
        XCTAssertEqual(m.metadata, .none)
    }

    func testAPersonaWithNoCreditHasTheBoxOffAndNothingIsAdded() throws {
        let shoot = try folder("Originals")
        for persona in ["other", nil] as [String?] {
            let m = model(request([try file("a.jpg", in: shoot)], persona: persona))
            XCTAssertFalse(m.creditAvailable)
            XCTAssertFalse(m.addCredit)
            m.addCredit = true
            XCTAssertEqual(m.metadata, .none, "disabled in the sheet; and even if it were set, no credit exists to add")
        }
    }

    func testPNGEnablesSixteenBitAndDisablesQuality() throws {
        let m = model(request([try file("a.jpg", in: try folder("Originals"))]))
        XCTAssertTrue(m.qualityEnabled)
        XCTAssertFalse(m.sixteenBitEnabled)
        m.format = .png
        XCTAssertFalse(m.qualityEnabled)
        XCTAssertTrue(m.sixteenBitEnabled)
        m.bitDepth = 16
        m.colourSpace = .displayP3
        XCTAssertEqual(m.settings.bitDepth, 16)
        XCTAssertEqual(m.settings.colourSpace, .displayP3)
        XCTAssertNil(m.problem)
        m.format = .jpeg
        XCTAssertEqual(m.bitDepth, 8, "16-bit does not carry over to a JPEG")
    }

    // MARK: JPEG quality, 50 to 100 (slice 2)

    func testQualityDefaultsTo98AndIsKeptWithin50To100() throws {
        let m = model(request([try file("a.jpg", in: try folder("Originals"))]))
        XCTAssertEqual(ExportSheetModel.qualityRange, 50...100)
        XCTAssertEqual(m.quality, 98, "Q1c: the default")
        XCTAssertEqual(m.settings.quality, 98)
        for (asked, kept) in [(1.0, 50.0), (49.6, 50), (50, 50), (72.4, 72), (100, 100), (101, 100), (1_000, 100)] {
            m.quality = asked
            XCTAssertEqual(m.quality, kept, "\(asked)")
            XCTAssertEqual(m.settings.quality, Int(kept))
            XCTAssertNil(m.problem)
        }
    }

    // MARK: TIFF in the sheet (S-T2)

    func testTheFormatListIsJPEGPNGTIFFWithTheirOwnNames() {
        XCTAssertEqual(ExportSettings.Format.allCases, [.jpeg, .png, .tiff, .jxl])
        XCTAssertEqual(ExportSettings.Format.allCases.map(ExportWords.formatName), ["JPEG", "PNG", "TIFF", "JPEG XL"])
    }

    func testDepthRulesPerFormatAndTheDefaultsWhenSwitching() throws {
        let m = model(request([try file("a.jpg", in: try folder("Originals"))]))
        XCTAssertFalse(m.sixteenBitEnabled)
        m.format = .tiff
        XCTAssertTrue(m.sixteenBitEnabled)
        XCTAssertEqual(m.bitDepth, 16, "a TIFF is 16-bit by default")
        XCTAssertEqual(m.compression, .lzw)
        m.bitDepth = 8
        m.compression = .none
        m.format = .png
        XCTAssertTrue(m.sixteenBitEnabled)
        XCTAssertEqual(m.bitDepth, 16, "a PNG starts at 16-bit")
        m.format = .tiff
        XCTAssertEqual(m.bitDepth, 16, "back to the TIFF defaults")
        XCTAssertEqual(m.compression, .lzw)
        m.format = .jpeg
        XCTAssertFalse(m.sixteenBitEnabled)
        XCTAssertEqual(m.bitDepth, 8)
        XCTAssertNil(m.problem)
    }

    func testCompressionIsEnabledOnlyForTIFFAndQualityOnlyForJPEG() throws {
        let m = model(request([try file("a.jpg", in: try folder("Originals"))]))
        XCTAssertFalse(m.compressionEnabled)
        XCTAssertTrue(m.qualityEnabled)
        m.format = .png
        XCTAssertFalse(m.compressionEnabled)
        XCTAssertFalse(m.qualityEnabled)
        m.format = .tiff
        XCTAssertTrue(m.compressionEnabled)
        XCTAssertFalse(m.qualityEnabled)
    }

    func testTIFFCompressionAndDepthReachTheExporter() async throws {
        let photo = try file("a.cr2", in: try folder("Originals"))
        let fake = FakeFinalExporter()
        let m = model(request([photo]), fake: fake)
        m.format = .tiff
        m.compression = .none
        m.chooseDestination(try folder("Out"))
        await m.run()
        XCTAssertEqual(recorder.settings, [ExportSettings(format: .tiff, quality: 98, longEdge: nil, colourSpace: .sRGB, bitDepth: 16, compression: .none)])
        XCTAssertEqual(fake.calls.first?.target.pathExtension, "tif")
        let lzw = model(request([photo]), fake: fake)
        lzw.format = .tiff
        lzw.chooseDestination(try folder("Out2"))
        await lzw.run()
        XCTAssertEqual(recorder.settings.last?.compression, .lzw)
        XCTAssertEqual(recorder.settings.last?.bitDepth, 16)
    }

    func testSizeEstimates() async throws {
        let photo = try file("a.cr2", in: try folder("Originals"))
        let known = model(request([photo]), pixels: { _ in (6_000, 4_000) })
        known.format = .tiff
        known.chooseDestination(try folder("Out"))
        await known.settled()
        let line = try XCTUnwrap(known.plan.first)
        let lzw16 = try XCTUnwrap(known.estimatedBytes(for: line))
        known.compression = .none
        let none16 = try XCTUnwrap(known.estimatedBytes(for: line))
        XCTAssertEqual(none16, 6_000 * 4_000 * 6, "16-bit, three channels, uncompressed")
        XCTAssertGreaterThan(lzw16, none16, "measured: LZW makes a grainy 16-bit photo larger, and the estimate says so")
        known.bitDepth = 8
        XCTAssertLessThan(try XCTUnwrap(known.estimatedBytes(for: line)), none16, "8-bit is smaller than 16-bit")
        XCTAssertEqual(known.sizeEstimate(for: line), ExportWords.sizeEstimate(bytes: 6_000 * 4_000 * 3))
        XCTAssertTrue(try XCTUnwrap(known.sizeEstimate(for: line)).contains("about 72 MB"))
        known.compression = .lzw
        XCTAssertLessThan(try XCTUnwrap(known.estimatedBytes(for: line)), 6_000 * 4_000 * 3, "8-bit LZW is smaller than none")
        known.format = .png
        known.bitDepth = 8
        let png8 = try XCTUnwrap(known.estimatedBytes(for: line))
        known.bitDepth = 16
        XCTAssertGreaterThan(try XCTUnwrap(known.estimatedBytes(for: line)), png8 * 2, "16-bit PNG is about three times 8-bit")
        known.format = .jpeg
        var last = 0
        for quality in stride(from: 50.0, through: 100, by: 5) {
            known.quality = quality
            let bytes = try XCTUnwrap(known.estimatedBytes(for: line))
            XCTAssertGreaterThan(bytes, last, "every step of the slider changes the estimate, upward")
            last = bytes
        }
        XCTAssertEqual(Double(last) / 24_000_000, 1.130, accuracy: 0.001, "quality 100 is the measured rate")
        known.fullSize = false
        known.longEdgeText = "3000"
        XCTAssertEqual(Double(try XCTUnwrap(known.estimatedBytes(for: line))), 3_000 * 2_000 * 1.130, accuracy: 2, "a quarter of the pixels")
        XCTAssertTrue(try XCTUnwrap(known.sizeEstimate(for: line)).contains("about 6.8 MB"))
        XCTAssertEqual(ExportWords.sizeEstimate(bytes: 40_000), "estimate: about 0.1 MB", "always says about")
        XCTAssertEqual(ExportWords.totalEstimate(bytes: 1_234_000_000), "In all: about 1.2 GB")

        let unknown = model(request([photo]), pixels: { _ in nil })
        unknown.chooseDestination(try folder("Out3"))
        await unknown.settled()
        XCTAssertNil(unknown.sizeEstimate(for: try XCTUnwrap(unknown.plan.first)), "no estimate when the size is unknown")
        XCTAssertNil(unknown.totalEstimate)
    }

    /// The estimates at the CR2's own size
    /// (5760 x 3840) are the figures measured on it (on LightCraft 0.22.0 since ENG1), in MB (million bytes), within 5 percent.
    func testTheEstimatesAtTheCR2SizeMatchTheChecklistFigures() async throws {
        let photo = try file("a.cr2", in: try folder("Originals"))
        let m = model(request([photo]), pixels: { _ in (5_760, 3_840) })
        m.chooseDestination(try folder("Out"))
        await m.settled()
        let line = try XCTUnwrap(m.plan.first)
        func mb(_ label: String) throws -> Double { Double(try XCTUnwrap(m.estimatedBytes(for: line), label)) / 1_000_000 }
        func check(_ label: String, _ want: Double) throws {
            let got = try mb(label)
            XCTAssertEqual(got, want, accuracy: want * 0.05, "\(label): estimate \(got) MB, checklist \(want) MB")
        }
        m.format = .jpeg
        m.quality = 100
        try check("JPEG 100", 25)
        m.quality = 95
        try check("JPEG 95", 9)
        m.format = .png
        m.bitDepth = 8
        try check("PNG 8", 36)
        m.bitDepth = 16
        try check("PNG 16", 111)
        m.format = .tiff
        m.bitDepth = 8
        m.compression = .none
        try check("TIFF 8 none", 66)
        m.compression = .lzw
        try check("TIFF 8 LZW", 43)
        m.bitDepth = 16
        m.compression = .none
        try check("TIFF 16 none", 133)
        m.compression = .lzw
        try check("TIFF 16 LZW", 150)
    }

    // MARK: PNG 16-bit and the size slider (slice A2)

    func testPNGStartsSixteenBitAtFullSizeAndEightBitStaysSelectable() throws {
        let m = model(request([try file("a.cr2", in: try folder("Originals"))]))
        XCTAssertFalse(m.sliderEnabled, "JPEG keeps its own size controls")
        m.format = .png
        XCTAssertEqual(m.settings, ExportSettings(format: .png, quality: 98, longEdge: nil, colourSpace: .sRGB, bitDepth: 16))
        XCTAssertTrue(m.fullSize)
        XCTAssertTrue(m.sliderEnabled)
        m.bitDepth = 8
        XCTAssertEqual(m.settings.bitDepth, 8, "8-bit stays selectable")
        m.format = .tiff
        XCTAssertEqual(m.settings.bitDepth, 16)
        XCTAssertEqual(m.compression, .lzw)
        XCTAssertTrue(m.sliderEnabled)
        m.format = .jpeg
        XCTAssertEqual(m.settings.bitDepth, 8)
        XCTAssertEqual(ExportSettings.Format.png.defaultBitDepth, 8, "the kit's own default is left alone")
    }

    func testTheSliderRunsFromTheFloorToTheLargestPhotoAndNeverUpscales() async throws {
        let shoot = try folder("Originals")
        let big = try file("big.cr2", in: shoot)
        let small = try file("small.cr2", in: shoot)
        let m = model(request([big, small]), pixels: { $0.lastPathComponent == "big.cr2" ? (6_000, 3_000) : (2_000, 1_000) })
        m.format = .png
        XCTAssertNil(m.longEdgeRange, "no range before the list is made")
        XCTAssertEqual(m.sliderNote, ExportWords.sliderWaiting)
        m.chooseDestination(try folder("Out"))
        await m.settled()
        XCTAssertEqual(m.longEdgeRange, 1_000...6_000, "up to the largest photo in the batch")
        XCTAssertEqual(m.sliderEdge, 6_000)
        XCTAssertEqual(m.sliderWords, "full size")
        m.sliderEdge = 3_000
        await m.settled()
        XCTAssertFalse(m.fullSize)
        XCTAssertEqual(m.longEdge, 3_000)
        XCTAssertEqual(m.sliderWords, "3000 px")
        let lines = Dictionary(uniqueKeysWithValues: m.plan.map { ($0.original.lastPathComponent, $0) })
        XCTAssertEqual(Double(try XCTUnwrap(m.estimatedBytes(for: try XCTUnwrap(lines["big.cr2"])))), 3_000 * 1_500 * 5.02, accuracy: 2)
        XCTAssertEqual(Double(try XCTUnwrap(m.estimatedBytes(for: try XCTUnwrap(lines["small.cr2"])))), 2_000 * 1_000 * 5.02, accuracy: 2,
                       "smaller than the chosen edge: never upscaled")
        m.sliderEdge = 400
        XCTAssertEqual(m.longEdge, 1_000, "never below the floor")
        m.sliderEdge = 6_000
        XCTAssertTrue(m.fullSize, "the top is full size")
        XCTAssertNil(m.settings.longEdge)

        let tiny = model(request([try file("tiny.cr2", in: shoot)]), pixels: { _ in (900, 600) })
        tiny.format = .png
        tiny.chooseDestination(try folder("Out2"))
        await tiny.settled()
        XCTAssertNil(tiny.longEdgeRange, "a photo at or below the floor has no slider")
        XCTAssertEqual(tiny.sliderNote, ExportWords.sliderFullSize)
    }

    func testTheEstimateScalesOneCalibrationPerPhotoAndDepthByPixelCount() async throws {
        let asked = Recorder()
        let photo = try file("a.cr2", in: try folder("Originals"))
        let m = model(request([photo]), pixels: { _ in (6_000, 3_000) }, calibrator: { [asked] _, settings in
            asked.add(settings)
            return 1_000_000
        })
        m.format = .png
        m.chooseDestination(try folder("Out"))
        await m.settled()
        await m.calibrated()
        XCTAssertEqual(asked.settings, [ExportSettings(format: .png, quality: 100, longEdge: 2_000, colourSpace: .sRGB, bitDepth: 16)],
                       "one render at a third of the long edge")
        let growth = ExportSheetModel.sizeGrowth(format: .png, bitDepth: 16)
        XCTAssertGreaterThan(growth, 1.0, "PNG grows a little faster than its pixel count")
        XCTAssertEqual(m.estimatedBytes(for: try XCTUnwrap(m.plan.first)), Int((1_000_000 * pow(9.0, growth)).rounded()),
                       "1 MB for 2000 x 1000, scaled to 6000 x 3000 (9 times the pixels)")
        for edge in [5_000.0, 4_000, 3_000] { m.sliderEdge = edge }
        await m.settled()
        await m.calibrated()
        XCTAssertEqual(asked.settings.count, 1, "moving the slider asks for nothing new")
        let scaled = Int((1_000_000 * pow(2.25, growth)).rounded())
        XCTAssertEqual(m.estimatedBytes(for: try XCTUnwrap(m.plan.first)), scaled)
        XCTAssertEqual(m.sliderEstimate, ExportWords.sizeEstimate(bytes: scaled))
        m.bitDepth = 8
        await m.calibrated()
        XCTAssertEqual(asked.settings.count, 2)
        XCTAssertEqual(asked.settings.last?.bitDepth, 8)
        m.bitDepth = 16
        await m.calibrated()
        XCTAssertEqual(asked.settings.count, 2, "cached per photo and depth")
    }

    func testTheEstimateFallsBackToTheTableWhenTheCalibrationFails() async throws {
        let asked = Recorder()
        let photo = try file("a.cr2", in: try folder("Originals"))
        let m = model(request([photo]), pixels: { _ in (6_000, 3_000) }, calibrator: { [asked] _, settings in
            asked.add(settings)
            return nil
        })
        m.format = .png
        m.chooseDestination(try folder("Out"))
        await m.settled()
        await m.calibrated()
        XCTAssertEqual(Double(try XCTUnwrap(m.estimatedBytes(for: try XCTUnwrap(m.plan.first)))), 6_000 * 3_000 * 5.02, accuracy: 2)
        XCTAssertTrue(try XCTUnwrap(m.sliderEstimate).contains("about"))
        m.sliderEdge = 3_000
        await m.settled()
        await m.calibrated()
        XCTAssertEqual(asked.settings.count, 1, "a failed calibration is not asked again on every move")
    }

    func testTheReportGivesTheRealSizeOfTheWrittenFiles() async throws {
        let photo = try file("a.cr2", in: try folder("Originals"))
        let m = ExportSheetModel(request: request([photo]), preferences: defaults, year: 2031, runner: { original, folder, settings, _, _ in
            let target = folder.appending(path: original.deletingPathExtension().lastPathComponent + "." + settings.format.fileExtension)
            try? Data(count: 2_500_000).write(to: target)
            return .done
        }, pixels: { _ in nil }, calibrator: { _, _ in nil }, planDelay: .zero)
        m.format = .png
        m.chooseDestination(try folder("Out"))
        await m.run()
        guard case let .finished(summary) = m.phase else { return XCTFail("not finished") }
        XCTAssertEqual(summary.bytesWritten, 2_500_000)
        XCTAssertEqual(summary.line, "Exported 1, 2.5 MB")
    }

    /// SM1: JPEG XL takes the quality and 8 or 16-bit, and never a credit (LightTable can't write one into it).
    func testJpegXLTakesQualityAndDepthButNoCredit() async throws {
        let photo = try file("a.cr2", in: try folder("Originals"))
        let fake = FakeFinalExporter()
        let m = model(request([photo]), fake: fake)
        XCTAssertTrue(m.creditAvailable)
        m.format = .jxl
        XCTAssertEqual(m.bitDepth, 8)
        XCTAssertTrue(m.qualityEnabled)
        XCTAssertTrue(m.sixteenBitEnabled)
        XCTAssertFalse(m.compressionEnabled)
        XCTAssertFalse(m.sliderEnabled)
        XCTAssertFalse(m.creditAvailable)
        XCTAssertEqual(m.creditNote, ExportWords.noCreditJPEGXL)
        XCTAssertEqual(m.metadata, .none, "the box may still be ticked; nothing is sent")
        m.bitDepth = 16
        m.quality = 80
        XCTAssertNil(m.problem)
        m.chooseDestination(try folder("Out"))
        await m.run()
        XCTAssertEqual(recorder.settings, [ExportSettings(format: .jxl, quality: 80, longEdge: nil, colourSpace: .sRGB, bitDepth: 16)])
        XCTAssertEqual(fake.calls.first?.target.pathExtension, "jxl")
        XCTAssertEqual(fake.calls.first?.metadata, ExportMetadata.none)
    }

    // MARK: Subfolder tokens (SM1)

    func testTheSubfolderTokensFillInAndAreMadeSafe() {
        let taken = ExportSubfolder.Capture(day: "2026-12-02", hour: "14")
        XCTAssertEqual(ExportSubfolder.components("{album}/{date}/{hour}", album: "Rooftops at Dusk", capture: taken),
                       ["Rooftops at Dusk", "2026-12-02", "14"])
        XCTAssertEqual(ExportSubfolder.components("Web {date}", album: nil, capture: taken), ["Web 2026-12-02"])
        XCTAssertEqual(ExportSubfolder.components("{album}", album: "A/B: C", capture: nil), ["A-B- C"], "a token's own / and : never make folders")
        XCTAssertEqual(ExportSubfolder.components("../.hidden/./ x /{album}//", album: "  ", capture: nil), ["hidden", "x"],
                       "never above the chosen folder, never hidden, no empty names")
        XCTAssertEqual(ExportSubfolder.components("", album: "A", capture: taken), [])
        XCTAssertEqual(ExportSubfolder.components("{album}", album: "a\u{7}b", capture: nil), ["ab"], "no control characters")
        XCTAssertEqual(ExportSubfolder.safeName(String(repeating: "é", count: 200))?.utf8.count, 254, "at most 255 bytes")
    }

    func testTheCaptureDateIsReadAsTheCameraWroteIt() {
        XCTAssertEqual(ExportSubfolder.capture(exifText: "2026:12:02 14:05:09"), .init(day: "2026-12-02", hour: "14"))
        XCTAssertNil(ExportSubfolder.capture(exifText: "    :  :     :  :  "))
        XCTAssertNil(ExportSubfolder.capture(exifText: "0000:00:00 00:00:00"))
        let photo = URL(fileURLWithPath: "/nowhere/\(UUID().uuidString).cr2")
        XCTAssertNil(ExportSubfolder.capture(of: photo), "nothing to read")
    }

    func testEachPhotoGoesIntoItsOwnSubfolderMadeOnlyWhenExported() async throws {
        let shoot = try folder("Originals")
        let (a, b) = (try file("a.cr2", in: shoot), try file("b.cr2", in: shoot))
        let days: [URL: ExportSubfolder.Capture] = [a: .init(day: "2026-12-01", hour: "09"), b: .init(day: "2026-12-02", hour: "21")]
        let ask = ExportAsk(files: [a, b], persona: "dinidh", startFolder: nil, protectedFolders: [], album: "Rooftops")
        let make = { [defaults] in
            ExportSheetModel(request: ask, preferences: defaults!, year: 2031, runner: { original, folder, settings, metadata, _ in
                let target = folder.appending(path: original.deletingPathExtension().lastPathComponent + "." + settings.format.fileExtension)
                return await FakeFinalExporter().export(original, to: target, expecting: nil, metadata: metadata)
            }, pixels: { _ in nil }, calibrator: { _, _ in nil }, planDelay: .zero, captured: { days[$0] })
        }
        let m = make()
        XCTAssertEqual(m.subfolder, "", "none until one is typed")
        let out = try folder("Out")
        m.chooseDestination(out)
        m.subfolder = "{album}/{date}"
        await m.settled()
        XCTAssertEqual(m.plan.map { $0.target?.path }, [out.appending(path: "Rooftops/2026-12-01/a.jpg").path,
                                                         out.appending(path: "Rooftops/2026-12-02/b.jpg").path])
        XCTAssertEqual(m.subfolderPreview, ExportWords.subfolderPreview(out.appending(path: "Rooftops/2026-12-01").path))
        XCTAssertFalse(fm.fileExists(atPath: out.appending(path: "Rooftops").path), "the list makes no folder")
        await m.run()
        guard case let .finished(summary) = m.phase else { return XCTFail("not finished") }
        XCTAssertEqual(summary.exported, 2)
        XCTAssertTrue(fm.fileExists(atPath: out.appending(path: "Rooftops/2026-12-02").path), "made for the export")
        XCTAssertEqual(make().subfolder, "{album}/{date}", "the last one used is kept")
    }

    func testASubfolderInsideAnOriginalsFolderIsStillRefused() async throws {
        let shoot = try folder("Originals")
        let photo = try file("a.cr2", in: shoot)
        let ask = ExportAsk(files: [photo], persona: "dinidh", startFolder: nil, protectedFolders: [shoot], album: "Shoot")
        let m = ExportSheetModel(request: ask, preferences: defaults, year: 2031, runner: { _, _, _, _, _ in .done },
                                 pixels: { _ in nil }, calibrator: { _, _ in nil }, planDelay: .zero, captured: { _ in nil })
        m.chooseDestination(shoot)
        m.subfolder = "{album}"
        await m.settled()
        XCTAssertNil(m.plan.first?.target)
        XCTAssertNotNil(m.plan.first?.refusal)
        XCTAssertFalse(fm.fileExists(atPath: shoot.appending(path: "Shoot").path))
    }

    func testTheNewSizeWordsUseOnlyPlainWords() {
        let added = [ExportWords.sliderFullSize, ExportWords.pixelEdge(5_760), ExportWords.sliderWaiting,
                     ExportWords.writtenSize(28_000_000), ExportWords.writtenSize(1_500_000_000),
                     ExportSummary(exported: 1, bytesWritten: 28_000_000).line]
        let allowed: Set<String> = ["full", "size", "px", "mb", "gb", "choose", "a", "folder", "to", "set", "the", "exported"]
        for words in added {
            let found = words.lowercased().split { !$0.isLetter }.map(String.init)
            XCTAssertTrue(Set(found).isSubset(of: allowed), "\(words): only plain size words, no service or site named")
        }
    }

    func testTheTotalAddsTheKnownPhotosAndFollowsTheSettings() async throws {
        let shoot = try folder("Originals")
        let photos = try ["a", "b", "c"].map { try file("\($0).cr2", in: shoot) }
        let m = model(request(photos), pixels: { $0.lastPathComponent == "c.cr2" ? nil : (6_000, 4_000) })
        m.format = .tiff
        m.bitDepth = 8
        m.compression = .none
        m.chooseDestination(try folder("Out"))
        await m.settled()
        XCTAssertEqual(m.totalEstimatedBytes, 2 * 6_000 * 4_000 * 3, "two known photos; the unknown one is left out")
        XCTAssertEqual(m.totalEstimate, "In all: about 144 MB")
        m.format = .jpeg
        let jpeg100 = try XCTUnwrap(m.totalEstimatedBytes)
        m.quality = 50
        XCTAssertLessThan(try XCTUnwrap(m.totalEstimatedBytes), jpeg100)
    }

    func testLongestEdgeComesFromTheTextAndABadOneBlocksStarting() async throws {
        let shoot = try folder("Originals")
        let m = model(request([try file("a.jpg", in: shoot)]))
        m.chooseDestination(try folder("Out"))
        m.fullSize = false
        m.longEdgeText = "1600"
        XCTAssertEqual(m.settings.longEdge, 1600)
        await m.settled()
        XCTAssertTrue(m.canStart)
        m.longEdgeText = "wide"
        XCTAssertNotNil(m.problem)
        XCTAssertFalse(m.canStart)
        m.fullSize = true
        XCTAssertNil(m.settings.longEdge)
        await m.settled()
        XCTAssertTrue(m.canStart)
    }

    func testTheRealPersonaIdsReachTheCreditsThroughTheSheet() throws {
        let photo = try file("a.jpg", in: try folder("Originals"))
        ExportCredits.save(ExampleCredits.records, in: defaults)
        for (persona, artist) in [("dinidh", "Dinidh O'Brien"), ("intrepid-libertine", "Intrepid Libertine")] {
            let m = model(request([photo], persona: persona))
            XCTAssertTrue(m.creditAvailable, persona)
            XCTAssertTrue(m.addCredit, persona)
            XCTAssertEqual(m.metadata.artist, artist)
        }
        let none = model(request([photo], persona: "other"))
        XCTAssertFalse(none.creditAvailable)
        XCTAssertFalse(none.addCredit)
    }

    // MARK: The destination

    func testNothingStartsUntilAFolderIsChosen() async throws {
        let m = model(request([try file("a.jpg", in: try folder("Originals"))]))
        XCTAssertFalse(m.canStart)
        XCTAssertTrue(m.plan.isEmpty)
        m.chooseDestination(try folder("Out"))
        XCTAssertFalse(m.canStart, "not while the list is being made")
        await m.settled()
        XCTAssertTrue(m.canStart)
    }

    func testExportSaysWhyItIsOffAndCanStartMatchesIt() async throws {
        let m = model(request([try file("a.jpg", in: try folder("Originals"))]))
        XCTAssertEqual(m.startBlocker, ExportWords.blockedNoDestination)
        m.chooseDestination(try folder("Out"))
        XCTAssertEqual(m.startBlocker, ExportWords.blockedPending)
        await m.settled()
        XCTAssertNil(m.startBlocker)
        XCTAssertEqual(m.canStart, m.startBlocker == nil)
        m.fullSize = false
        m.longEdgeText = "wide"
        XCTAssertNotNil(m.problem)
        XCTAssertEqual(m.startBlocker, m.problem, "a settings problem is named at once, not hidden behind the list being made")
        XCTAssertFalse(m.canStart)
        m.fullSize = true
        await m.settled()
        m.start()
        XCTAssertEqual(m.startBlocker, ExportWords.blockedAlreadyUsed)
        XCTAssertEqual(m.canStart, m.startBlocker == nil)
    }

    func testNothingRunnableIsNamedAsTheReason() async throws {
        let shoot = try folder("Originals")
        let m = model(request([try file("a.cr2", in: shoot)]))
        m.chooseDestination(shoot)
        await m.settled()
        XCTAssertEqual(m.startBlocker, ExportWords.blockedNothing)
    }

    func testTheLastFolderIsRememberedPerPersonaAndTheFinalsFolderIsTheFallback() throws {
        let shoot = try folder("Originals"), finals = try folder("Finals")
        let (one, two) = (try folder("OutOne"), try folder("OutTwo"))
        let photo = try file("a.jpg", in: shoot)
        model(request([photo], persona: "dinidh", start: finals)).chooseDestination(one)
        model(request([photo], persona: "intrepid-libertine", start: finals)).chooseDestination(two)
        XCTAssertEqual(model(request([photo], persona: "dinidh", start: finals)).pickerStart?.path, one.path)
        XCTAssertEqual(model(request([photo], persona: "intrepid-libertine", start: finals)).pickerStart?.path, two.path)
        XCTAssertEqual(model(request([photo], persona: "other", start: finals)).pickerStart?.path, finals.path, "nothing remembered: opens on Finals")
        defaults.set(["other": root.appending(path: "gone").path], forKey: ExportDestinations.key)
        XCTAssertEqual(model(request([photo], persona: "other", start: finals)).pickerStart?.path, finals.path, "a remembered folder that is gone")
    }

    func testTheSheetOpensOnTheLastChosenFolderAndFollowsANewChoice() async throws {
        let shoot = try folder("Originals"), (one, two) = (try folder("OutOne"), try folder("OutTwo"))
        let photo = try file("a.jpg", in: shoot)
        let fresh = model(request([photo], persona: "dinidh"))
        XCTAssertNil(fresh.destination, "nothing chosen yet")
        XCTAssertEqual(fresh.startBlocker, ExportWords.blockedNoDestination)
        fresh.chooseDestination(one)
        let again = model(request([photo], persona: "dinidh"))
        XCTAssertEqual(again.destination?.path, one.path, "opens on the last chosen folder")
        await again.settled()
        XCTAssertNil(again.startBlocker, "and is ready to export without choosing")
        again.chooseDestination(two)
        XCTAssertEqual(model(request([photo], persona: "dinidh")).destination?.path, two.path, "a new choice replaces it")
        XCTAssertNil(model(request([photo], persona: "intrepid-libertine")).destination, "another persona has its own")
        defaults.set(["dinidh": root.appending(path: "gone").path], forKey: ExportDestinations.key)
        XCTAssertNil(model(request([photo], persona: "dinidh")).destination, "a folder that is gone is not used")
    }

    // MARK: The list of what will be made

    func testTheListHasAbsolutePathsAndNumbersATakenName() async throws {
        let shoot = try folder("Originals"), out = try folder("Out")
        _ = try file("a.jpg", in: out)
        let first = try file("a.cr2", in: shoot), second = try file("b.cr2", in: shoot)
        let other = try folder("Other")
        let third = try file("b.cr2", in: other)
        let m = model(request([first, second, third]))
        m.chooseDestination(out)
        await m.settled()
        XCTAssertEqual(m.plan.compactMap(\.target).map(\.lastPathComponent), ["a-2.jpg", "b.jpg", "b-2.jpg"])
        XCTAssertTrue(m.plan.allSatisfy { $0.target?.path.hasPrefix("/") == true })
        m.format = .png
        await m.settled()
        XCTAssertEqual(m.plan.compactMap(\.target).map(\.lastPathComponent), ["a.png", "b.png", "b-2.png"], "the list follows the format")
    }

    func testAPhotoIntoAFolderOfOriginalsIsRefusedAndNamedNotTheWholeBatch() async throws {
        let shoot = try folder("Originals"), out = try folder("Out"), vault = try folder("Vault")
        let kept = try file("a.cr2", in: shoot), refused = try file("b.cr2", in: vault)
        let ran = FakeFinalExporter()
        let m = model(request([kept, refused], protected: [vault]), fake: ran)
        m.chooseDestination(vault)
        await m.settled()
        XCTAssertTrue(m.runnable.isEmpty, "every photo is refused into a folder of originals")
        XCTAssertFalse(m.canStart)
        m.chooseDestination(out)
        await m.settled()
        XCTAssertEqual(m.runnable.count, 2, "the same photos are fine into another folder")
        // The photo's own folder is refused for it alone.
        let mixed = model(request([kept, refused]))
        mixed.chooseDestination(shoot)
        await mixed.settled()
        XCTAssertNil(mixed.plan[0].target)
        XCTAssertTrue(try XCTUnwrap(mixed.plan[0].refusal).contains("holds originals"))
        XCTAssertNotNil(mixed.plan[1].target)
        XCTAssertTrue(mixed.plan[0].text.hasPrefix("a.cr2: "))
    }

    func testAPhotoThatMayBeTooLargeIsFlaggedAndStillTried() async throws {
        let shoot = try folder("Originals")
        let photo = try file("big.cr2", in: shoot)
        let m = model(request([photo]), pixels: { _ in (10_000, 8_000) })
        m.chooseDestination(try folder("Out"))
        await m.settled()
        XCTAssertNotNil(m.plan[0].warning)
        XCTAssertTrue(m.canStart)
        m.fullSize = false
        m.longEdgeText = "4000"
        await m.settled()
        XCTAssertNil(m.plan[0].warning, "smaller than the limit once resized")
    }

    // MARK: Running

    /// Photos from two folders into one of them: that folder's own photos are refused (an export never goes where
    /// originals are), named, and the rest are made.
    func testARunMakesTheAllowedPhotosAndNamesTheRest() async throws {
        let shoot = try folder("Originals"), out = try folder("Out")
        let photos = try ["a", "b", "c", "d"].map { try file("\($0).cr2", in: shoot) }
        let refused = try file("z.cr2", in: out)
        let fake = FakeFinalExporter { call in
            switch call.original.deletingPathExtension().lastPathComponent {
            case "b": .noted(["b.cr2 was exported as b-2.jpg: b.jpg was taken"])
            case "c": .failed("It is too large to export.")
            default: .done
            }
        }
        let m = model(request(photos + [refused]), fake: fake)
        m.quality = 72
        m.colourSpace = .adobeRGB
        m.chooseDestination(out)
        await m.settled()
        XCTAssertNil(m.plan.last?.target, "z.cr2 lives in the chosen folder")
        await m.run()
        guard case let .finished(summary) = m.phase else { return XCTFail("not finished") }
        XCTAssertEqual(summary.exported, 3, "a and d done, b noted; c failed")
        XCTAssertEqual(summary.noted.map(\.name), ["b.cr2"])
        XCTAssertEqual(summary.failed.map(\.name), ["c.cr2"])
        XCTAssertEqual(summary.skipped.map(\.name), ["z.cr2"])
        XCTAssertEqual(summary.line, "Exported 3, 1 noted, 1 failed, 1 not allowed")
        XCTAssertTrue(summary.details.contains("c.cr2: It is too large to export."))
        XCTAssertEqual(fake.calls.count, 4, "the refused one never reaches the exporter")
        XCTAssertTrue(fake.calls.allSatisfy { $0.target.deletingLastPathComponent().path == out.path && $0.target.pathExtension == "jpg" })
        XCTAssertTrue(fake.calls.allSatisfy { $0.metadata.artist == "Dinidh O'Brien" })
        XCTAssertEqual(recorder.settings, Array(repeating: ExportSettings(format: .jpeg, quality: 72, longEdge: nil, colourSpace: .adobeRGB, bitDepth: 8), count: 4))
    }

    /// The sheet's own choices are what the exporter is given, not defaults.
    func testQualityLongEdgeColourSpaceAndBitDepthReachTheExporter() async throws {
        let photo = try file("a.cr2", in: try folder("Originals"))
        let fake = FakeFinalExporter()
        let m = model(request([photo]), fake: fake)
        m.format = .png
        m.bitDepth = 16
        m.colourSpace = .displayP3
        m.fullSize = false
        m.longEdgeText = "1800"
        m.quality = 63
        m.chooseDestination(try folder("Out"))
        await m.run()
        XCTAssertEqual(recorder.settings, [ExportSettings(format: .png, quality: 63, longEdge: 1800, colourSpace: .displayP3, bitDepth: 16)])
        XCTAssertEqual(fake.calls.first?.target.lastPathComponent, "a.png")
        let jpeg = model(request([photo]), fake: fake)
        jpeg.quality = 55
        jpeg.chooseDestination(try folder("Out2"))
        await jpeg.run()
        XCTAssertEqual(recorder.settings.last, ExportSettings(format: .jpeg, quality: 55, longEdge: nil, colourSpace: .sRGB, bitDepth: 8))
    }

    func testTheCreditYearIsTheYearTheExportRunsNotTheYearTheSheetOpened() async throws {
        final class Clock: @unchecked Sendable {
            private let lock = NSLock()
            private var date: Date
            init(_ date: Date) { self.date = date }
            var now: Date { lock.withLock { date } }
            func set(_ new: Date) { lock.withLock { date = new } }
        }
        func date(_ year: Int) -> Date { Calendar.current.date(from: DateComponents(year: year, month: 12, day: 31, hour: 23))! }
        let clock = Clock(date(2030))
        let photo = try file("a.cr2", in: try folder("Originals"))
        let fake = FakeFinalExporter()
        let m = ExportSheetModel(request: request([photo]), preferences: defaults, now: { clock.now }, runner: { original, folder, settings, metadata, _ in
            let target = folder.appending(path: original.deletingPathExtension().lastPathComponent + "." + settings.format.fileExtension)
            return await fake.export(original, to: target, expecting: nil, metadata: metadata)
        }, pixels: { _ in nil }, planDelay: .zero)
        XCTAssertTrue(m.creditAvailable)
        m.chooseDestination(try folder("Out"))
        clock.set(date(2031))
        await m.run()
        let copyright = try XCTUnwrap(fake.calls.last?.metadata.copyright)
        XCTAssertTrue(copyright.contains("© 2031 "), copyright)
    }

    func testCreditOffArrivesAsNoMetadataAndOnArrivesWithTheArtist() async throws {
        let photo = try file("a.cr2", in: try folder("Originals"))
        let fake = FakeFinalExporter()
        let off = model(request([photo]), fake: fake)
        off.addCredit = false
        off.chooseDestination(try folder("Out"))
        await off.run()
        XCTAssertEqual(fake.calls.last?.metadata, ExportMetadata.none)
        let on = model(request([photo]), fake: fake)
        on.chooseDestination(try folder("Out2"))
        await on.run()
        XCTAssertEqual(fake.calls.last?.metadata.artist, "Dinidh O'Brien")
    }

    func testCancelBeforeStartDoesNothingAndASecondStartIsIgnored() async throws {
        let shoot = try folder("Originals")
        let photos = try ["a", "b"].map { try file("\($0).cr2", in: shoot) }
        let fake = FakeFinalExporter()
        let m = model(request(photos), fake: fake)
        m.chooseDestination(try folder("Out"))
        await m.settled()
        m.cancel()
        XCTAssertFalse(m.cancelling, "nothing is running to cancel")
        m.start()
        m.start()
        XCTAssertFalse(m.canStart, "started at once: the button is off")
        for _ in 0..<1000 {
            if case .finished = m.phase { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(fake.calls.count, 2, "each photo once, not twice")
        guard case let .finished(summary) = m.phase else { return XCTFail("not finished") }
        XCTAssertEqual(summary.line, "Exported 2")
    }

    func testCancelStopsBetweenPhotosAndTheOneUnderWayFinishes() async throws {
        let shoot = try folder("Originals"), out = try folder("Out")
        let photos = try ["a", "b", "c"].map { try file("\($0).cr2", in: shoot) }
        let fake = FakeFinalExporter()
        let holder = Holder()
        let m = model(request(photos), fake: fake, before: { await holder.cancel() })
        holder.model = m
        m.chooseDestination(out)
        await m.run()
        guard case let .finished(summary) = m.phase else { return XCTFail("not finished") }
        XCTAssertEqual(fake.calls.count, 1, "the first photo finished; the others never started")
        XCTAssertEqual(summary.exported, 1)
        XCTAssertEqual(summary.notStarted, 2)
        XCTAssertEqual(summary.line, "Exported 1, 2 not started")
    }

    func testProgressIsReportedPhotoByPhoto() async throws {
        let shoot = try folder("Originals"), out = try folder("Out")
        let photos = try ["a", "b"].map { try file("\($0).cr2", in: shoot) }
        let m = model(request(photos))
        m.chooseDestination(out)
        XCTAssertEqual(m.phase, .setting)
        await m.run()
        XCTAssertEqual(m.phase, .finished(ExportSummary(exported: 2)))
        XCTAssertEqual(ExportSummary(exported: 2).line, "Exported 2")
        XCTAssertFalse(m.canStart, "a finished run is not started again")
    }

    @MainActor private final class Holder {
        var model: ExportSheetModel?
        func cancel() { model?.cancel() }
    }

    // MARK: One flag, one sheet

    private func library() throws -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        let places = StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)"))
        return Library(persist: false, showDemo: false, personas: registry, places: places)
    }

    func testEveryEntryPointSetsTheSameFlagForTheSameSelection() throws {
        let shoot = try folder("Originals")
        let photos = [try file("a.cr2", in: shoot), try file("b.cr2", in: shoot)]
        let selection = request(photos, persona: "dinidh")
        let library = try library()

        library.askExportOfSelection()
        XCTAssertNil(library.exportRequest, "File menu with nothing selected does nothing (the item is off)")

        library.exportCandidate = selection
        library.askExportOfSelection()
        let fromMenu = library.exportRequest
        library.exportRequest = nil

        library.askExport(selection)
        let fromContextMenu = library.exportRequest
        library.exportRequest = nil

        library.exportRequest = nil
        library.askExport(ExportAsk(files: photos, persona: "dinidh"))
        let fromRail = library.exportRequest

        XCTAssertEqual(fromMenu, selection)
        XCTAssertEqual(fromContextMenu, fromMenu)
        XCTAssertEqual(fromRail?.files, fromMenu?.files)
        XCTAssertEqual(fromRail?.id, fromMenu?.id, "the sheet is the same one")

        library.exportRequest = nil
        library.askExport(request([]))
        XCTAssertNil(library.exportRequest, "nothing selected, nothing to export")
    }

    func testASecondAskWhileTheSheetIsUpIsIgnored() throws {
        let shoot = try folder("Originals")
        let first = request([try file("a.cr2", in: shoot)]), second = request([try file("b.cr2", in: shoot)])
        let library = try library()
        library.askExport(first)
        library.exportCandidate = second
        library.askExportOfSelection()
        library.askExport(second)
        XCTAssertEqual(library.exportRequest, first, "the sheet and a running export are not replaced")
    }

    func testThePersonaAliasIsResolvedForPhotoshootsAndGalleries() throws {
        let shoot = try folder("Originals")
        let photo = try file("a.cr2", in: shoot)
        let library = try library()
        _ = library.personas.add(name: "Old Name", id: "old-id")
        let renamed = try XCTUnwrap(library.personas.changeID("old-id", to: "new-id"))
        XCTAssertEqual(renamed, "new-id")
        let gallery = Gallery(folder: try folder("Gallery"), scan: false)
        gallery.persona = "old-id"
        XCTAssertEqual(library.makeExportRequest(files: [photo], of: gallery).persona, "new-id")
        XCTAssertEqual(library.makeExportRequest(files: [photo], of: gallery).startFolder?.path, root.path,
                       "the picker does not start on the gallery's own folder, which an export refuses")
        let record = PhotoshootRecord(json: ["id": "s1", "name": "Shoot", "persona": "old-id", "finalsPath": root.appending(path: "Finals").path])
        let photoshoot = Photoshoot(folder: try folder("Shoot"), record: record)
        XCTAssertEqual(library.makeExportRequest(files: [photo], of: photoshoot).persona, "new-id")
        gallery.persona = "unknown"
        XCTAssertEqual(library.makeExportRequest(files: [photo], of: gallery).persona, "unknown", "no persona to resolve to: kept as it is")
    }

    func testAnUnreadableRememberedFolderIsNeverWrittenOverAndOtherPersonasKeepTheirs() throws {
        let (one, two) = (try folder("OutOne"), try folder("OutTwo"))
        defaults.set(["dinidh": one.path, "odd": 5], forKey: ExportDestinations.key)
        ExportDestinations.remember(two, for: "intrepid-libertine", in: defaults)
        XCTAssertEqual(ExportDestinations.last(for: "dinidh", in: defaults)?.path, one.path, "an odd value elsewhere loses nothing")
        XCTAssertEqual(ExportDestinations.last(for: "intrepid-libertine", in: defaults)?.path, two.path)
        defaults.set("not a dictionary", forKey: ExportDestinations.key)
        ExportDestinations.remember(one, for: "dinidh", in: defaults)
        XCTAssertEqual(defaults.string(ExportDestinations.key), "not a dictionary", "left as it is")
        XCTAssertNil(ExportDestinations.last(for: "dinidh", in: defaults))
    }

    func testTwoPhotosOfOneNameInDifferentCaseAreNumbered() async throws {
        let a = try folder("A"), b = try folder("B")
        let m = model(request([try file("IMG.cr2", in: a), try file("img.cr2", in: b)]))
        m.chooseDestination(try folder("Out"))
        await m.settled()
        XCTAssertEqual(m.plan.compactMap(\.target).map(\.lastPathComponent), ["IMG.jpg", "img-2.jpg"])
    }
}
