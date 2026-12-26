//
//  AlphaSeventyFiveTests.swift
//  LightTableTests
//
//  S2: export goes through one FinalExporter seam, finals.json records what made each final (settingsHash,
//  engineVersion), and a final is stale exactly when its original, its develop settings or the engine changed.
//  Fake folders in a unique $TMPDIR folder (removed with the run root at bundle end); a FakeFinalExporter, no real CLI.
//

import XCTest
import ImageIO
import UniformTypeIdentifiers
import LightTableKit

@MainActor
final class AlphaSeventyFiveTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha75-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func xmp(_ settings: String?, spacing: String = " ") -> String {
        let attribute = settings.map { "\(spacing)lc:settings=\"\($0)\"" } ?? ""
        return """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
        <rdf:Description xmlns:lc="http://ns.lightcraft.app/lc/1.0/"\(attribute)/></rdf:RDF></x:xmpmeta>
        """
    }

    private struct Shoot {
        var copy: URL, finals: URL, original: URL, sidecar: URL
    }

    private func shoot(settings: String? = "{&quot;exposure&quot;:1}") throws -> Shoot {
        let copy = root.appending(path: "copy", directoryHint: .isDirectory)
        let finals = root.appending(path: "finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: copy, withIntermediateDirectories: true)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
        let original = copy.appending(path: "IMG_1.CR2"), sidecar = copy.appending(path: "IMG_1.xmp")
        try Data("raw".utf8).write(to: original)
        try Data(xmp(settings).utf8).write(to: sidecar)
        return Shoot(copy: copy, finals: finals, original: original, sidecar: sidecar)
    }

    /// Exports through a fake that writes the final, and returns the record the run would keep.
    private func exported(_ s: Shoot) async throws -> FinalRecord {
        let fake = FakeFinalExporter { call in
            try? Data("jpeg".utf8).write(to: call.target)
            return .done
        }
        let target = s.finals.appending(path: "IMG_1.jpg")
        let (result, entry) = await FinalsExport.exportAndStamp(s.original, to: target, exporter: fake, workingCopy: s.copy, expect: nil)
        XCTAssertEqual(result, .done)
        XCTAssertEqual(fake.calls.map(\.target), [target])
        return try XCTUnwrap(entry)
    }

    private func state(_ s: Shoot, _ record: FinalRecord) -> FinalState? {
        FinalsSync.statuses(finalsFolder: s.finals, workingCopy: s.copy, records: ["IMG_1.jpg": record])["IMG_1.jpg"]?.state
    }

    func testSettingsHashSaysWhatDecidesTheLook() throws {
        let s = try shoot()
        XCTAssertEqual(FinalsRecord.settingsHash(sidecar: nil), "none")
        let lc = try XCTUnwrap(FinalsRecord.settingsHash(sidecar: s.sidecar))
        XCTAssertTrue(lc.hasPrefix("lc:"))
        XCTAssertEqual(lc.count, 3 + 12)
        try Data(xmp(nil).utf8).write(to: s.sidecar)
        XCTAssertEqual(FinalsRecord.settingsHash(sidecar: s.sidecar), "none")
        try Data("not xml <".utf8).write(to: s.sidecar)
        XCTAssertNil(FinalsRecord.settingsHash(sidecar: s.sidecar))
    }

    func testAnExportRecordsWhatMadeTheFinal() async throws {
        let s = try shoot()
        let record = try await exported(s)
        XCTAssertEqual(record.settingsHash, FinalsRecord.settingsHash(sidecar: s.sidecar))
        XCTAssertEqual(record.engineVersion, PreviewKey.engineVersion)
        XCTAssertEqual(record.finalStamp, FileStamp.of(s.finals.appending(path: "IMG_1.jpg")))
        XCTAssertEqual(state(s, record), .current)
    }

    func testAReSaveOfUnchangedSettingsDoesNotMakeTheFinalStale() async throws {
        let s = try shoot()
        let record = try await exported(s)
        // Same settings, different bytes (and so a different size): the stamp rule alone would say stale.
        try Data(xmp("{&quot;exposure&quot;:1}", spacing: "   ").utf8).write(to: s.sidecar)
        XCTAssertFalse(record.sidecarStamp?.same(.of(s.sidecar)) ?? false)
        XCTAssertEqual(state(s, record), .current)
    }

    func testChangedSettingsTheOriginalOrTheEngineMakeTheFinalStale() async throws {
        let s = try shoot()
        let record = try await exported(s)
        try Data(xmp("{&quot;exposure&quot;:2}").utf8).write(to: s.sidecar)
        XCTAssertEqual(state(s, record), .stale)
        try Data(xmp("{&quot;exposure&quot;:1}").utf8).write(to: s.sidecar)
        XCTAssertEqual(state(s, record), .current)
        var older = record
        older.engineVersion = "0.0.1"
        XCTAssertEqual(state(s, older), .stale)
        try Data("raw changed".utf8).write(to: s.original)
        XCTAssertEqual(state(s, record), .stale)
    }

    func testARowWithNoHashKeepsTheStampRule() async throws {
        let s = try shoot()
        var old = try await exported(s)
        (old.settingsHash, old.engineVersion) = (nil, nil)
        XCTAssertEqual(state(s, old), .current)
        try Data(xmp("{&quot;exposure&quot;:1}", spacing: "   ").utf8).write(to: s.sidecar)
        XCTAssertEqual(state(s, old), .stale)
    }

    func testAnUnreadableSidecarFallsBackToTheStampRule() async throws {
        let s = try shoot()
        let record = try await exported(s)
        try Data("not xml <".utf8).write(to: s.sidecar)
        XCTAssertEqual(state(s, record), .stale)
    }

    func testTheCLIExporterIsTheOldExportOneUnchanged() async throws {
        let s = try shoot(settings: nil)
        let target = s.finals.appending(path: "IMG_1.jpg")
        let runner: LightCraft.Runner = { _, arguments in
            if let at = arguments.firstIndex(of: "-o") { try? Data("new".utf8).write(to: URL(fileURLWithPath: arguments[at + 1])) }
            return ConnectionTest.Output(status: 0)
        }
        let result = await CLIFinalExporter(cli: "/fake/lightcraft-cli", runner: runner).export(s.original, to: target, expecting: nil)
        guard case .noted = result else { return XCTFail("a sidecar with no settings exports unedited, with a note: \(result)") }
        XCTAssertEqual(try Data(contentsOf: target), Data("new".utf8))
    }

    func testAdoptingOverAHashedRecordDropsTheOldHash() async throws {
        let s = try shoot()
        let record = try await exported(s)
        XCTAssertNotNil(record.settingsHash)
        try FinalsRecord.write(["IMG_1.jpg": record], in: root, photoshoot: "p")
        XCTAssertEqual(FinalsRecord.read(in: root).records["IMG_1.jpg"]?.settingsHash, record.settingsHash, "the hash round-trips")
        XCTAssertEqual(FinalsRecord.read(in: root).records["IMG_1.jpg"]?.engineVersion, PreviewKey.engineVersion)
        var adopted = record
        (adopted.settingsHash, adopted.engineVersion, adopted.adopted) = (nil, nil, .now)
        try FinalsRecord.write(["IMG_1.jpg": adopted], in: root, photoshoot: "p")
        let back = try XCTUnwrap(FinalsRecord.read(in: root).records["IMG_1.jpg"])
        XCTAssertNil(back.settingsHash)
        XCTAssertNil(back.engineVersion)
        XCTAssertNotNil(back.adopted)
    }

    private func crsSidecar(applied: Bool) -> String {
        """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
        <rdf:Description xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" crs:Exposure2012="+0.50" crs:AlreadyApplied="\(applied)"/>\
        </rdf:RDF></x:xmpmeta>
        """
    }

    func testCrsSettingsHashAndAlreadyAppliedCountsAsNone() throws {
        let s = try shoot()
        try Data(crsSidecar(applied: false).utf8).write(to: s.sidecar)
        XCTAssertTrue(try XCTUnwrap(FinalsRecord.settingsHash(sidecar: s.sidecar)).hasPrefix("crs:"))
        try Data(crsSidecar(applied: true).utf8).write(to: s.sidecar)
        XCTAssertEqual(FinalsRecord.settingsHash(sidecar: s.sidecar), "none")
    }

    // MARK: Step 4: one golden from the real CLI, on a procedural picture (never his photos)

    private func procedural(at url: URL) throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 96, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let gradient = CGGradient(colorsSpace: space, colors: [CGColor(red: 0.9, green: 0.6, blue: 0.3, alpha: 1), CGColor(red: 0.2, green: 0.4, blue: 0.7, alpha: 1)] as CFArray, locations: nil)!
        ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 96, y: 64), options: [])
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func rgba(_ url: URL) throws -> RenderedImage {
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil)), 0, nil))
        let (w, h) = (image.width, image.height)
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try XCTUnwrap(CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return RenderedImage(width: w, height: h, stride: w * 4, rgba: Data(bytes), requestID: 0)
    }

    /// The equivalence anchor for the embedded engine's slice: what lightcraft-cli makes of one procedural picture with
    /// one hand-made LightCraft edit. Recorded only with LT_RECORD_GOLDEN=1, and only when no golden is there yet.
    func testTheRealCLIExporterMakesTheRecordedGolden() async throws {
        let cli = LightCraftSettings().cli
        try XCTSkipUnless(fm.isExecutableFile(atPath: cli), "lightcraft-cli is not installed")
        let copy = root.appending(path: "golden-copy", directoryHint: .isDirectory)
        let finals = root.appending(path: "golden-finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: copy, withIntermediateDirectories: true)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
        let original = copy.appending(path: "IMG_1.JPG")
        try procedural(at: original)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: copy.appending(path: "IMG_1.xmp"))
        let target = finals.appending(path: "IMG_1.jpg")
        let result = await CLIFinalExporter(cli: cli, runner: LightCraft.process).export(original, to: target, expecting: nil)
        XCTAssertEqual(result, .done)
        let image = try rgba(target)
        XCTAssertEqual([image.width, image.height], [96, 64])
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/Goldens", directoryHint: .isDirectory)
        if ProcessInfo.processInfo.environment["LT_RECORD_GOLDEN"] == "1" { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let outcome = try GoldenHarness.check(image, named: "s2-export-\(PreviewKey.engineVersion)", in: folder,
                                              tolerance: .init(channel: 4, pixels: 0.02), record: ProcessInfo.processInfo.environment["LT_RECORD_GOLDEN"] == "1")
        XCTAssertTrue(outcome == .matches || outcome == .recorded, "the CLI's look changed, or no golden is recorded yet: \(outcome)")
    }
}
