//
//  ExportLowResTests.swift
//  LightTableTests
//
//  The "Also export low-res PNGs" option of the Export sheet's model (ExportJob.swift): off by default, a second pass
//  through the same runner into a `Low-res PNG` folder, never overwriting, and a file over 20 MB named in the report.
//  Made-up files in a unique $TMPDIR folder (removed with the run root at bundle end).
//

import LightTableKit
import XCTest

@MainActor
final class ExportLowResTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var defaults: PreferencesStore!

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableLowRes-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defaults = PreferencesStore(folder: nil)
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func photo(_ name: String = "a.cr2") throws -> URL {
        let url = try folder("Originals").appending(path: name)
        try Data([1, 2, 3]).write(to: url)
        return url
    }

    /// Every call the runner got: the folder and the settings.
    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [(folder: URL, settings: ExportSettings)] = []
        var list: [(folder: URL, settings: ExportSettings)] { lock.withLock { all } }
        func add(_ folder: URL, _ settings: ExportSettings) { lock.withLock { all.append((folder, settings)) } }
    }

    /// A runner that writes into the first free name like the real exporter, `lowBytes` for a PNG into a Low-res folder.
    private func model(_ file: URL, calls: Calls, lowBytes: Int = 1_000) -> ExportSheetModel {
        ExportSheetModel(request: ExportAsk(files: [file], persona: "dinidh"), preferences: defaults, year: 2031, runner: { original, folder, settings, _, _ in
            calls.add(folder, settings)
            let wanted = folder.appending(path: original.deletingPathExtension().lastPathComponent + "." + settings.format.fileExtension)
            guard let target = ExportWriteGuard.freeTarget(for: wanted) else { return .failed("no free name") }
            let isLow = folder.lastPathComponent == ExportSheetModel.lowResFolderName
            try? Data(count: isLow ? lowBytes : 500).write(to: target)
            return .done
        }, pixels: { _ in nil }, calibrator: { _, _ in nil }, planDelay: .zero)
    }

    func testTheOptionIsOffByDefaultAndTheLowResSettingsAreTheDecidedOnes() {
        let m = ExportSheetModel(request: ExportAsk(files: [], persona: nil), preferences: defaults)
        XCTAssertFalse(m.alsoLowRes)
        let low = ExportSheetModel.lowResSettings
        XCTAssertEqual(ExportSheetModel.lowResLongEdge, 3600)
        XCTAssertEqual(low.format, .png)
        XCTAssertEqual(low.longEdge, 3600)
        XCTAssertEqual(low.colourSpace, .sRGB)
        XCTAssertEqual(low.bitDepth, 8)
    }

    func testOffMakesNoExtraCopyForAnyMainFormat() async throws {
        for format in ExportSettings.Format.allCases {
            let calls = Calls()
            let out = try folder("Off-\(format.rawValue)")
            let m = model(try photo(), calls: calls)
            m.format = format
            m.chooseDestination(out)
            await m.run()
            XCTAssertEqual(calls.list.count, 1, "\(format)")
            XCTAssertFalse(fm.fileExists(atPath: out.appending(path: ExportSheetModel.lowResFolderName).path), "\(format)")
        }
    }

    func testOnMakesTheExtraPNGBesideTheNormalExportForEveryMainFormat() async throws {
        for format in ExportSettings.Format.allCases {
            let calls = Calls()
            let out = try folder("On-\(format.rawValue)")
            let m = model(try photo(), calls: calls)
            m.format = format
            m.alsoLowRes = true
            m.chooseDestination(out)
            await m.run()
            let main = calls.list.first
            XCTAssertEqual(main?.settings, m.settings, "the main export's own options are untouched (\(format))")
            XCTAssertEqual(calls.list.count, 2, "\(format)")
            XCTAssertEqual(calls.list.last?.settings, ExportSheetModel.lowResSettings, "\(format)")
            XCTAssertTrue(fm.fileExists(atPath: out.appending(path: "a." + format.fileExtension).path), "\(format)")
            XCTAssertTrue(fm.fileExists(atPath: out.appending(path: "Low-res PNG/a.png").path), "\(format)")
        }
    }

    func testAnExistingLowResFileIsNeverOverwritten() async throws {
        let out = try folder("Taken")
        let low = try folder("Taken/Low-res PNG")
        let old = low.appending(path: "a.png")
        try Data([9, 9]).write(to: old)
        let m = model(try photo(), calls: Calls())
        m.alsoLowRes = true
        m.chooseDestination(out)
        await m.run()
        XCTAssertEqual(try Data(contentsOf: old), Data([9, 9]))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: low.path).count, 2)
    }

    func testTheSmallSizeIsOnlyACapSoNothingIsUpscaled() {
        let settings = ExportSheetModel.lowResSettings
        XCTAssertEqual(ExportSheetModel.outputPixels(.init(width: 2000, height: 1000), longEdge: settings.longEdge), 2_000_000)
        XCTAssertEqual(ExportSheetModel.outputPixels(.init(width: 7200, height: 3600), longEdge: settings.longEdge), 6_480_000)
    }

    func testAFileOverTwentyMegabytesIsNamedInTheReportAndAnOrdinaryOneIsNot() async throws {
        let big = try folder("Big")
        let m = model(try photo(), calls: Calls(), lowBytes: 21_000_000)
        m.alsoLowRes = true
        m.chooseDestination(big)
        await m.run()
        guard case let .finished(summary) = m.phase else { return XCTFail("not finished") }
        XCTAssertEqual(summary.noted.map(\.name), ["a.png"])
        XCTAssertTrue(summary.details.joined().contains("over 20 MB"))
        XCTAssertTrue(fm.fileExists(atPath: big.appending(path: "Low-res PNG/a.png").path), "named, not dropped")

        let small = try folder("Small")
        let n = model(try photo(), calls: Calls(), lowBytes: 11_200_000)
        n.alsoLowRes = true
        n.chooseDestination(small)
        await n.run()
        guard case let .finished(done) = n.phase else { return XCTFail("not finished") }
        XCTAssertTrue(done.noted.isEmpty)
    }

    func testNoPlatformIsNamedInTheNewWords() {
        let words = [ExportWords.lowResPNGs, ExportWords.lowResTooBig(21_000_000), ExportSheetModel.lowResFolderName]
        for text in words {
            for site in ["reddit", "instagram", "facebook", "twitter", "bluesky", "tiktok", "pinterest", "flickr", "500px"] {
                XCTAssertFalse(text.lowercased().contains(site), text)
            }
        }
    }
}
