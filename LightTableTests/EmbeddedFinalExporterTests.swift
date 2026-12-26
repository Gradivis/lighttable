//
//  EmbeddedFinalExporterTests.swift
//  LightTableTests
//
//  E1: the embedded JPEG and PNG export and its write guard, on the linked-in engine with
//  made-up pictures in a unique $TMPDIR folder (removed with the run root at bundle end; the one test of the failure path moves its
//  own made-up temp file to the Trash, as the exporter does). The CLI golden and the three-photo batch golden are in
//  EmbeddedExportGoldenTests. S-T: TIFF (8 and 16-bit, none and LZW, with and without the credit) and the hidden and
//  Lightroom folder refusals in both layers.
//

import CoreGraphics
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class EmbeddedFinalExporterTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableExportE1-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func names(_ url: URL) throws -> [String] { try fm.contentsOfDirectory(atPath: url.path).sorted() }

    private func engine() throws -> EmbeddedRenderEngine {
        try EmbeddedRenderEngine(configFolder: root.appending(path: "config", directoryHint: .isDirectory))
    }

    private func exporter(_ engine: EmbeddedRenderEngine, _ settings: ExportSettings = ExportSettings(), protecting: [URL] = []) -> EmbeddedFinalExporter {
        EmbeddedFinalExporter(engine: engine, settings: settings, protectedFolders: protecting)
    }

    /// A flat or graded sRGB JPEG, as a camera's JPEG would be (an original).
    private func picture(_ url: URL, width: Int = 96, height: Int = 64, colour: (CGFloat, CGFloat, CGFloat)? = nil) throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        if let (r, g, b) = colour {
            ctx.setFillColor(CGColor(colorSpace: space, components: [r, g, b, 1])!)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        } else {
            let gradient = CGGradient(colorsSpace: space, colors: [CGColor(red: 0.9, green: 0.6, blue: 0.3, alpha: 1), CGColor(red: 0.2, green: 0.4, blue: 0.7, alpha: 1)] as CFArray, locations: nil)!
            ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        }
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func image(_ url: URL) throws -> CGImage {
        try XCTUnwrap(CGImageSourceCreateImageAtIndex(try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil)), 0, nil))
    }

    private func profileName(_ url: URL) -> String {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return "" }
        return props[kCGImagePropertyProfileName] as? String ?? ""
    }

    /// The centre pixel as sRGB 8-bit (converted through the file's own profile).
    private func srgbCentre(_ image: CGImage) throws -> [Int] {
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = try XCTUnwrap(CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: -image.width / 2, y: -image.height / 2, width: image.width, height: image.height))
        return px.prefix(3).map(Int.init)
    }

    /// The centre pixel's stored values, unconverted (8-bit files only).
    private func storedCentre(_ image: CGImage) throws -> [Int] {
        let data = try XCTUnwrap(image.dataProvider?.data) as Data
        let offset = (image.height / 2) * image.bytesPerRow + (image.width / 2) * (image.bitsPerPixel / 8)
        return (0..<3).map { Int(data[offset + $0]) }
    }

    // MARK: The guard, without the engine

    func testTheGuardRefusesAProtectedFolderAndAnythingInsideIt() throws {
        let originals = try folder("Workbench/Rooftops/Originals")
        let dated = try folder("Workbench/Rooftops/Originals/2026-11-22")
        let finals = try folder("Finals")
        let original = try folder("elsewhere").appending(path: "IMG_1.CR2")
        let upper = URL(fileURLWithPath: originals.path.uppercased(), isDirectory: true)
        let link = root.appending(path: "link-to-originals")
        try fm.createSymbolicLink(at: link, withDestinationURL: originals)
        for target in [originals.appending(path: "a.jpg"), dated.appending(path: "a.jpg"), link.appending(path: "a.jpg")] {
            XCTAssertNotNil(ExportWriteGuard.problem(target: target, original: original, format: .jpeg, protected: [originals]), target.path)
            XCTAssertNotNil(ExportWriteGuard.problem(target: target, original: original, format: .jpeg, protected: [upper]), "case does not get round it")
        }
        XCTAssertNil(ExportWriteGuard.problem(target: finals.appending(path: "a.jpg"), original: original, format: .jpeg, protected: [originals]))
        let beside = try folder("Workbench/Rooftops/Originals-old")
        XCTAssertNil(ExportWriteGuard.problem(target: beside.appending(path: "a.jpg"), original: original, format: .jpeg, protected: [originals]),
                     "a folder whose name only starts the same is not inside")
    }

    func testTheGuardRefusesAProtectedFolderReachedByAnotherPath() throws {
        let originals = try folder("Workbench/Rooftops/Originals")
        let dated = try folder("Workbench/Rooftops/Originals/2026-11-22")
        let original = try folder("elsewhere").appending(path: "IMG_1.CR2")
        // The Data volume's own path is a second name (a firmlink) for every folder under /private, /Users and the rest.
        let alias = URL(fileURLWithPath: "/System/Volumes/Data" + originals.path, isDirectory: true)
        try XCTSkipUnless(fm.fileExists(atPath: alias.path), "no Data volume alias here")
        let target = dated.appending(path: "a.jpg")
        XCTAssertNotNil(ExportWriteGuard.problem(target: target, original: original, format: .jpeg, protected: [alias]))
        XCTAssertNotNil(ExportWriteGuard.problem(target: alias.appending(path: "2026-11-22/a.jpg"), original: original, format: .jpeg, protected: [originals]))
        XCTAssertNil(ExportWriteGuard.problem(target: try folder("Finals").appending(path: "a.jpg"), original: original, format: .jpeg, protected: [alias]))
    }

    func testAnExportCarriesNoLocationAndKeepsKeywordsAndCaption() async throws {
        let engine = try engine()
        let copy = try folder("copy"), finals = try folder("Finals")
        let original = copy.appending(path: "IMG_1.JPG")
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 96, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(CGColor(red: 0.4, green: 0.5, blue: 0.6, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 96, height: 64))
        let properties: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 48.85, kCGImagePropertyGPSLatitudeRef: "N",
                                            kCGImagePropertyGPSLongitude: 2.35, kCGImagePropertyGPSLongitudeRef: "E"],
            kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCCity: "LtCityMark", kCGImagePropertyIPTCCountryPrimaryLocationName: "LtCountryMark",
                                             kCGImagePropertyIPTCKeywords: ["LtKeywordMark"], kCGImagePropertyIPTCCaptionAbstract: "LtCaptionMark"],
        ]
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(original as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, ctx.makeImage()!, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        for format in [ExportSettings.Format.jpeg, .png] {
            let target = finals.appending(path: "IMG_1.\(format.fileExtension)")
            let result = await exporter(engine, ExportSettings(format: format)).export(original, to: target, expecting: nil)
            XCTAssertEqual(result, .done)
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(target as CFURL, nil))
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
            XCTAssertNil(props[kCGImagePropertyGPSDictionary], "\(format): GPS")
            let text = String(decoding: try Data(contentsOf: target), as: UTF8.self)
            for place in ["LtCityMark", "LtCountryMark", "GPSLatitude"] { XCTAssertFalse(text.contains(place), "\(format) carries \(place)") }
            for kept in ["LtKeywordMark", "LtCaptionMark"] { XCTAssertTrue(text.contains(kept), "\(format) lost \(kept)") }
        }
    }

    func testTheGuardRefusesTheOriginalsOwnFolderAndSoTheOriginalAndItsSidecar() throws {
        let shoot = try folder("copy")
        let original = shoot.appending(path: "IMG_1.CR2")
        for name in ["IMG_1.jpg", "IMG_1.CR2.jpg", "other.png"] {
            let format: ExportSettings.Format = name.hasSuffix("png") ? .png : .jpeg
            XCTAssertNotNil(ExportWriteGuard.problem(target: shoot.appending(path: name), original: original, format: format, protected: []), name)
        }
    }

    func testTheGuardRefusesHiddenNamesWrongExtensionsAndMissingFolders() throws {
        let finals = try folder("Finals")
        let original = try folder("copy").appending(path: "IMG_1.CR2")
        let refused: [(URL, ExportSettings.Format)] = [
            (finals.appending(path: ".hidden.jpg"), .jpeg),
            (finals.appending(path: "a.png"), .jpeg),
            (finals.appending(path: "a.jpg"), .png),
            (finals.appending(path: "a.xmp"), .jpeg),
            (finals.appending(path: "a"), .jpeg),
            (finals.appending(path: "missing/a.jpg"), .jpeg),
            (URL(string: "https://example.com/a.jpg")!, .jpeg),
        ]
        for (target, format) in refused {
            XCTAssertNotNil(ExportWriteGuard.problem(target: target, original: original, format: format, protected: []), target.absoluteString)
        }
        XCTAssertNil(ExportWriteGuard.problem(target: finals.appending(path: "a.JPEG"), original: original, format: .jpeg, protected: []))
        XCTAssertNil(ExportWriteGuard.problem(target: finals.appending(path: "a.png"), original: original, format: .png, protected: []))
        XCTAssertFalse(fm.fileExists(atPath: finals.appending(path: "missing").path), "no folder is made")
    }

    func testAFreeTargetSkipsFilesFoldersAndLinks() throws {
        let finals = try folder("Finals")
        try Data("theirs".utf8).write(to: finals.appending(path: "a.jpg"))
        try fm.createDirectory(at: finals.appending(path: "a-2.jpg"), withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: finals.appending(path: "a-3.jpg"), withDestinationURL: root.appending(path: "nowhere.jpg"))
        XCTAssertEqual(ExportWriteGuard.freeTarget(for: finals.appending(path: "a.jpg"))?.lastPathComponent, "a-4.jpg")
        XCTAssertEqual(ExportWriteGuard.freeTarget(for: finals.appending(path: "b.jpg"))?.lastPathComponent, "b.jpg")
    }

    func testOnlyItsOwnHiddenTempCountsAsLeftover() throws {
        let finals = try folder("Finals")
        let target = finals.appending(path: "a.jpg")
        XCTAssertTrue(ExportWriteGuard.isOwnTemp(finals.appending(path: ".a.jpg.lt-export-1-0"), of: target))
        XCTAssertFalse(ExportWriteGuard.isOwnTemp(finals.appending(path: "a.jpg"), of: target))
        XCTAssertFalse(ExportWriteGuard.isOwnTemp(finals.appending(path: ".b.jpg.lt-export-1-0"), of: target))
        XCTAssertFalse(ExportWriteGuard.isOwnTemp(root.appending(path: ".a.jpg.lt-export-1-0"), of: target), "beside the target or in the temp folder only")
        let staging = try XCTUnwrap(ExportWriteGuard.tempFolder)
        XCTAssertTrue(ExportWriteGuard.isOwnTemp(staging.appending(path: ".a.jpg.lt-export-1-0"), of: target))
        XCTAssertFalse(ExportWriteGuard.isOwnTemp(staging.appending(path: ".b.jpg.lt-export-1-0"), of: target))
    }

    func testAFailureMovesOnlyItsOwnTempToTheTrash() throws {
        let finals = try folder("Finals")
        let target = finals.appending(path: "a.jpg")
        let own = finals.appending(path: ".a.jpg.lt-export-\(getpid())-test")
        let other = finals.appending(path: ".b.jpg.lt-export-\(getpid())-test")
        try Data("half".utf8).write(to: own)
        try Data("not mine".utf8).write(to: other)
        let mine = EmbeddedFinalExporter.failure(.init(kind: "exportFailed", error: "disk gone", leftover: own), target: target)
        XCTAssertEqual(mine, .failed("disk gone"))
        XCTAssertFalse(fm.fileExists(atPath: own.path), "its own temp went to the Trash")
        let theirs = EmbeddedFinalExporter.failure(.init(kind: "exportFailed", error: "disk gone", leftover: other), target: target)
        XCTAssertEqual(theirs, .failed("disk gone"))
        XCTAssertTrue(fm.fileExists(atPath: other.path), "a file that is not its own temp is never touched")
    }

    func testReplacingAFileAndBadSettingsAreRefusedBeforeTheEngine() async throws {
        let engine = try engine()
        let finals = try folder("Finals")
        let original = try folder("copy").appending(path: "IMG_1.JPG")
        try picture(original)
        let replace = await exporter(engine).export(original, to: finals.appending(path: "a.jpg"), expecting: ExpectedFinal(size: 1, modified: 1))
        XCTAssertEqual(replace, .failed("This export never replaces a file."))
        for bad in [ExportSettings(bitDepth: 16), ExportSettings(quality: 0), ExportSettings(longEdge: 0)] {
            let result = await exporter(engine, bad).export(original, to: finals.appending(path: "a.jpg"), expecting: nil)
            guard case .failed = result else { return XCTFail("\(bad) was not refused") }
        }
        XCTAssertEqual(try names(finals), [])
    }

    // MARK: Through the engine

    func testAJpegIsWrittenWithTheSidecarsEditsAndNothingElseIsTouched() async throws {
        let engine = try engine()
        let copy = try folder("copy"), finals = try folder("Finals")
        let original = copy.appending(path: "IMG_1.JPG"), sidecar = copy.appending(path: "IMG_1.xmp")
        try picture(original)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: sidecar)
        let (originalBytes, sidecarBytes) = (try Data(contentsOf: original), try Data(contentsOf: sidecar))
        let target = finals.appending(path: "IMG_1.jpg")
        let result = await exporter(engine).export(original, to: target, expecting: nil)
        XCTAssertEqual(result, .done)
        let made = try image(target)
        XCTAssertEqual([made.width, made.height], [96, 64])
        XCTAssertEqual(try names(finals), ["IMG_1.jpg"], "no hidden temp left")
        XCTAssertEqual(try names(copy), ["IMG_1.JPG", "IMG_1.xmp"], "no sidecar or file written beside the original")
        XCTAssertEqual(try Data(contentsOf: original), originalBytes)
        XCTAssertEqual(try Data(contentsOf: sidecar), sidecarBytes)
        // The edit is in it: the unedited export differs.
        let plainCopy = try folder("plain"), plainFinals = try folder("plainFinals")
        let plain = plainCopy.appending(path: "IMG_1.JPG")
        try picture(plain)
        let plainResult = await exporter(engine).export(plain, to: plainFinals.appending(path: "IMG_1.jpg"), expecting: nil)
        XCTAssertEqual(plainResult, .done)
        XCTAssertNotEqual(try srgbCentre(made), try srgbCentre(try image(plainFinals.appending(path: "IMG_1.jpg"))))
    }

    func testAnUnknownProfileExportsAsColorAndAKnownOneAsItsOwnWithNoSidecarWritten() async throws {
        let own = #""profile":{"id":"lc.color","amount":100.0},"#
        XCTAssertTrue(LightCraftSidecarFixture.edited.contains(own))
        func settings(_ sidecar: String) -> String {
            let start = sidecar.range(of: "<lc:settings>")!.upperBound, end = sidecar.range(of: "</lc:settings>")!.lowerBound
            return String(sidecar[start..<end])
        }
        let unknown = LightCraftSidecarFixture.edited.replacingOccurrences(of: own, with: "")
        let mono = LightCraftSidecarFixture.edited.replacingOccurrences(of: own, with: #""profile":{"id":"lc.mono","amount":100.0},"#)
        let neutral = LightCraftSidecarFixture.edited.replacingOccurrences(of: own, with: #""profile":{"id":"lc.neutral","amount":100.0},"#)
        XCTAssertEqual(EmbeddedRenderEngine.exportProfile(opened: settings(unknown)), EmbeddedRenderEngine.startingProfile)
        XCTAssertEqual(EmbeddedRenderEngine.startingProfile, "lc.color", "PROF1")
        XCTAssertNil(EmbeddedRenderEngine.exportProfile(opened: settings(mono)), "a known profile is its own")
        XCTAssertNil(EmbeddedRenderEngine.exportProfile(opened: settings(LightCraftSidecarFixture.edited)), "an explicit lc.color is its own")

        let engine = try engine()
        var made: [String: CGImage] = [:]
        for (name, sidecarText) in [("unknown", unknown), ("mono", mono), ("neutral", neutral), ("color", LightCraftSidecarFixture.edited)] {
            let copy = try folder("copy-\(name)"), finals = try folder("Finals-\(name)")
            let original = copy.appending(path: "IMG_1.JPG"), sidecar = copy.appending(path: "IMG_1.xmp")
            try picture(original)
            try Data(sidecarText.utf8).write(to: sidecar)
            let sidecarBytes = try Data(contentsOf: sidecar)
            let target = finals.appending(path: "IMG_1.jpg")
            let result = await exporter(engine).export(original, to: target, expecting: nil)
            XCTAssertEqual(result, .done, name)
            XCTAssertEqual(try Data(contentsOf: sidecar), sidecarBytes, "\(name): the sidecar is never written")
            XCTAssertEqual(try names(copy), ["IMG_1.JPG", "IMG_1.xmp"], name)
            made[name] = try image(target)
        }
        let color = try srgbCentre(try XCTUnwrap(made["color"]))
        XCTAssertEqual(try srgbCentre(try XCTUnwrap(made["unknown"])), color, "unknown exports as Color, the starting profile")
        XCTAssertNotEqual(try srgbCentre(try XCTUnwrap(made["mono"])), color, "lc.mono keeps its own")
        // An explicit lc.neutral keeps its own end to end, and differs from Color, so the unknown one matching Color is the start.
        XCTAssertNotEqual(try srgbCentre(try XCTUnwrap(made["neutral"])), color, "lc.neutral keeps its own")
    }

    func testATakenNameGetsANumberAndTheFileThereIsUntouched() async throws {
        let engine = try engine()
        let finals = try folder("Finals")
        let original = try folder("copy").appending(path: "IMG_1.JPG")
        try picture(original)
        try Data("theirs".utf8).write(to: finals.appending(path: "IMG_1.jpg"))
        let result = await exporter(engine).export(original, to: finals.appending(path: "IMG_1.jpg"), expecting: nil)
        XCTAssertEqual(result, .noted(["IMG_1.JPG was exported as IMG_1-2.jpg: IMG_1.jpg was taken"]))
        XCTAssertEqual(try Data(contentsOf: finals.appending(path: "IMG_1.jpg")), Data("theirs".utf8))
        XCTAssertEqual(try names(finals), ["IMG_1-2.jpg", "IMG_1.jpg"])
    }

    func testTheEngineRefusesAProtectedTargetByItself() async throws {
        let engine = try engine()
        let originals = try folder("Workbench/Originals")
        let original = try folder("copy").appending(path: "IMG_1.JPG")
        try picture(original)
        let reply = try await engine.export(original, to: originals.appending(path: "IMG_1.jpg"), settings: ExportSettings(), protect: [originals])
        XCTAssertEqual(reply.kind, "guard")
        XCTAssertNil(reply.written)
        let beside = try await engine.export(original, to: original.deletingLastPathComponent().appending(path: "IMG_1.jpg"), settings: ExportSettings(), protect: [])
        XCTAssertEqual(beside.kind, "guard", "the original's own folder, with no protect list at all")
        XCTAssertEqual(try names(originals), [])
        XCTAssertEqual(try names(original.deletingLastPathComponent()), ["IMG_1.JPG"])
    }

    func testEachColourSpaceIsConvertedAndItsProfileEmbedded() async throws {
        let engine = try engine()
        let copy = try folder("copy"), finals = try folder("Finals")
        let original = copy.appending(path: "swatch.JPG")
        let swatch: (CGFloat, CGFloat, CGFloat) = (0.85, 0.25, 0.15)
        try picture(original, width: 32, height: 32, colour: swatch)
        // Look-independent: a bare photo exports from the starting profile (Color since 2026-12-03), so each space is compared with the sRGB
        // export of the same swatch (the first in the list), never with the swatch's own colour.
        var reference: [Int]?
        var stored: [String: [Int]] = [:]
        for (space, marker) in [(ExportSettings.ColourSpace.sRGB, "sRGB"), (.displayP3, "P3"), (.adobeRGB, "Adobe")] {
            let target = finals.appending(path: "swatch-\(space.rawValue).jpg")
            let result = await exporter(engine, ExportSettings(colourSpace: space)).export(original, to: target, expecting: nil)
            XCTAssertEqual(result, .done, space.rawValue)
            XCTAssertTrue(profileName(target).contains(marker), "\(space.rawValue): profile \(profileName(target))")
            let made = try image(target)
            let back = try srgbCentre(made)
            if let reference {
                for c in 0..<3 { XCTAssertEqual(back[c], reference[c], accuracy: 6, "\(space.rawValue) channel \(c): \(back) for the sRGB \(reference)") }
            } else {
                reference = back
            }
            stored[space.rawValue] = try storedCentre(made)
        }
        XCTAssertNotEqual(stored["srgb"], stored["displayP3"], "converted, not only tagged")
        XCTAssertNotEqual(stored["srgb"], stored["adobeRgb"], "converted, not only tagged")
    }

    func testPngIsEightBitByDefaultAndSixteenWhenAsked() async throws {
        let engine = try engine()
        let finals = try folder("Finals")
        let original = try folder("copy").appending(path: "IMG_1.JPG")
        try picture(original)
        for depth in [8, 16] {
            let target = finals.appending(path: "IMG_1-\(depth).png")
            let result = await exporter(engine, ExportSettings(format: .png, bitDepth: depth)).export(original, to: target, expecting: nil)
            XCTAssertEqual(result, .done)
            XCTAssertEqual(try image(target).bitsPerComponent, depth)
            XCTAssertEqual(try Data(contentsOf: target).prefix(4), Data([0x89, 0x50, 0x4E, 0x47]))
        }
    }

    /// LT-PNG-DITHER: a PNG asked for with the dither is still 8-bit, and its samples are rounded with the wrapper's
    /// noise, not the engine's ordered pattern, so it differs from the plain PNG of the same photo.
    func testADitheredPngIsEightBitAndRoundedDifferently() async throws {
        let engine = try engine()
        let finals = try folder("Finals")
        let original = try folder("copy").appending(path: "IMG_1.JPG")
        try picture(original)
        var pixels: [Data] = []
        for dither in [false, true] {
            let target = finals.appending(path: "IMG_1-\(dither).png")
            let result = await exporter(engine, ExportSettings(format: .png, bitDepth: 8, pngDither: dither)).export(original, to: target, expecting: nil)
            XCTAssertEqual(result, .done)
            let made = try image(target)
            XCTAssertEqual(made.bitsPerComponent, 8)
            pixels.append(try XCTUnwrap(made.dataProvider?.data as Data?))
        }
        XCTAssertEqual(pixels[0].count, pixels[1].count)
        XCTAssertNotEqual(pixels[0], pixels[1])
    }

    /// SM1: a JPEG XL is written by the engine, 8 or 16-bit, read back by ImageIO at that depth; with a credit (which
    /// LightTable can't write into one) it is refused before the engine is asked, and nothing is left.
    func testAJpegXLIsWrittenAndACreditIsRefused() async throws {
        let engine = try engine()
        let finals = try folder("Finals")
        let original = try folder("copy").appending(path: "IMG_1.JPG")
        try picture(original)
        for depth in [8, 16] {
            let target = finals.appending(path: "IMG_1-\(depth).jxl")
            let result = await exporter(engine, ExportSettings(format: .jxl, quality: 90, bitDepth: depth)).export(original, to: target, expecting: nil)
            XCTAssertEqual(result, .done)
            let head = try Data(contentsOf: target).prefix(8)
            XCTAssertTrue(head.starts(with: [0xFF, 0x0A]) || head.starts(with: [0, 0, 0, 0x0C, 0x4A, 0x58, 0x4C, 0x20]), "a JPEG XL")
            XCTAssertEqual(try image(target).bitsPerComponent, depth)
        }
        let who = ExportMetadata(artist: markers[0], copyright: markers[1], website: markers[2])
        let credited = await exporter(engine, ExportSettings(format: .jxl)).export(original, to: finals.appending(path: "IMG_1.jxl"), expecting: nil, metadata: who)
        XCTAssertEqual(credited, .failed(ExportWords.jpegXLHeld))
        XCTAssertEqual(try names(finals), ["IMG_1-16.jxl", "IMG_1-8.jxl"])
    }

    func testJpegQualityExtremes() async throws {
        let engine = try engine()
        let finals = try folder("Finals")
        let original = try folder("copy").appending(path: "IMG_1.JPG")
        try picture(original, width: 400, height: 300)
        var sizes: [Int] = []
        for quality in [1, 100] {
            let target = finals.appending(path: "q\(quality).jpg")
            let result = await exporter(engine, ExportSettings(quality: quality)).export(original, to: target, expecting: nil)
            XCTAssertEqual(result, .done)
            sizes.append(try Data(contentsOf: target).count)
            XCTAssertEqual([try image(target).width, try image(target).height], [400, 300])
        }
        XCTAssertLessThan(sizes[0] * 3, sizes[1], "quality 1 is far smaller than 100: \(sizes)")
    }

    func testTheLongEdgeShrinksAfterDevelopmentAndNeverEnlarges() async throws {
        let engine = try engine()
        let finals = try folder("Finals")
        let original = try folder("copy").appending(path: "IMG_1.JPG")
        try picture(original)
        for (edge, want) in [(48, [48, 32]), (500, [96, 64]), (96, [96, 64])] {
            let target = finals.appending(path: "e\(edge).jpg")
            let result = await exporter(engine, ExportSettings(longEdge: edge)).export(original, to: target, expecting: nil)
            XCTAssertEqual(result, .done)
            XCTAssertEqual([try image(target).width, try image(target).height], want, "long edge \(edge)")
        }
    }

    func testCancelStopsBetweenPhotosAndLeavesNothingPartial() async throws {
        let engine = try engine()
        let copy = try folder("copy"), finals = try folder("Finals")
        let originals = (1...3).map { copy.appending(path: "IMG_\($0).JPG") }
        for o in originals { try picture(o) }
        let asked = Counter()
        let (outcomes, notStarted) = await exporter(engine).exportAll(originals, into: finals) { asked.next() > 1 }
        XCTAssertEqual(outcomes.map(\.result), [.done])
        XCTAssertEqual(notStarted, 2)
        XCTAssertEqual(try names(finals), ["IMG_1.jpg"], "the one under way finished; no hidden file, nothing half made")
    }

    func testABatchExportsEachPhotoAndNumbersASecondOfTheSameName() async throws {
        let engine = try engine()
        let a = try folder("a"), b = try folder("b"), finals = try folder("Finals")
        try picture(a.appending(path: "IMG_1.JPG"))
        try picture(b.appending(path: "IMG_1.JPG"))
        let (outcomes, notStarted) = await exporter(engine).exportAll([a.appending(path: "IMG_1.JPG"), b.appending(path: "IMG_1.JPG")], into: finals)
        XCTAssertEqual(notStarted, 0)
        XCTAssertEqual(outcomes.map(\.result), [.done, .noted(["IMG_1.JPG was exported as IMG_1-2.jpg: IMG_1.jpg was taken"])])
        XCTAssertEqual(try names(finals), ["IMG_1-2.jpg", "IMG_1.jpg"])
    }

    func testAPhotoPastTheFrameLimitFailsAloneWithAPlainMessage() async throws {
        let engine = try engine()
        let copy = try folder("copy"), finals = try folder("Finals")
        let big = copy.appending(path: "BIG.JPG"), small = copy.appending(path: "SMALL.JPG")
        try picture(big, width: 8200, height: 8200, colour: (0.5, 0.5, 0.5))
        try picture(small)
        let (outcomes, _) = await exporter(engine).exportAll([big, small], into: finals)
        XCTAssertEqual(outcomes.count, 2)
        guard case let .failed(why) = outcomes.first?.result else { return XCTFail("the big photo was exported: \(outcomes)") }
        XCTAssertTrue(why.hasPrefix("It is too large to export"), why)
        XCTAssertEqual(outcomes.last?.result, .done, "the rest of the batch goes on")
        XCTAssertEqual(try names(finals), ["SMALL.jpg"])
    }

    private let markers = ["LTE1ArtistMarker", "LTE1CopyrightMarker", "LTE1WebsiteMarker"]

    func testNoCreditWritesNothingFromIt() async throws {
        let engine = try engine()
        let finals = try folder("Finals")
        let original = try folder("copy").appending(path: "IMG_1.JPG")
        try picture(original)
        let result = await exporter(engine).export(original, to: finals.appending(path: "IMG_1.jpg"), expecting: nil, metadata: .none)
        XCTAssertEqual(result, .done)
        let text = String(decoding: try Data(contentsOf: finals.appending(path: "IMG_1.jpg")), as: UTF8.self)
        for marker in markers { XCTAssertFalse(text.contains(marker), marker) }
    }

    /// E1m: the credit is in the new file (written into the hidden temp before it got its name), the original is
    /// untouched, nothing else is left in the folder, and a taken name still gets a number.
    func testTheCreditIsWrittenIntoTheNewFileOnly() async throws {
        let engine = try engine()
        let copy = try folder("copy"), finals = try folder("Finals")
        let original = copy.appending(path: "IMG_1.JPG")
        try picture(original)
        let originalBytes = try Data(contentsOf: original)
        let who = ExportMetadata(artist: markers[0], copyright: markers[1], website: markers[2])
        for (settings, name) in [(ExportSettings(), "IMG_1.jpg"), (ExportSettings(format: .png, bitDepth: 16), "IMG_1.png")] {
            let result = await exporter(engine, settings).export(original, to: finals.appending(path: name), expecting: nil, metadata: who)
            XCTAssertEqual(result, .done, name)
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(finals.appending(path: name) as CFURL, nil))
            let md = try XCTUnwrap(CGImageSourceCopyMetadataAtIndex(source, 0, nil))
            let web = CGImageMetadataCopyTagWithPath(md, nil, "xmpRights:WebStatement" as CFString).flatMap { CGImageMetadataTagCopyValue($0) as? String }
            XCTAssertEqual(web, markers[2], name)
            let text = String(decoding: try Data(contentsOf: finals.appending(path: name)), as: UTF8.self)
            for marker in markers { XCTAssertTrue(text.contains(marker), "\(name): \(marker)") }
        }
        XCTAssertEqual(try image(finals.appending(path: "IMG_1.png")).bitsPerComponent, 16)
        let again = await exporter(engine).export(original, to: finals.appending(path: "IMG_1.jpg"), expecting: nil, metadata: who)
        XCTAssertEqual(again, .noted(["IMG_1.JPG was exported as IMG_1-2.jpg: IMG_1.jpg was taken"]))
        XCTAssertEqual(try names(finals), ["IMG_1-2.jpg", "IMG_1.jpg", "IMG_1.png"], "no hidden temp left")
        XCTAssertEqual(try Data(contentsOf: original), originalBytes, "the original is untouched")
        XCTAssertEqual(try names(copy), ["IMG_1.JPG"])
    }

    /// EXPORT-HIDDEN: the engine's temp is written in `ExportWriteGuard.tempFolder`, never in the export's own folder,
    /// where iCloud Drive took a dot-named temp as hidden and set UF_HIDDEN on the finished file; finished files carry
    /// no UF_HIDDEN, and a temp there counts as the export's own leftover.
    func testTheTempIsNeverWrittenInTheExportsFolderAndTheFinishedFileIsNotHidden() async throws {
        let engine = try engine()
        let finals = try folder("Stock")
        let original = try folder("copy").appending(path: "IMG_1.JPG")
        try picture(original)
        let staging = try XCTUnwrap(ExportWriteGuard.tempFolder)
        let target = finals.appending(path: "IMG_1.png")
        let held = try await engine.export(original, to: target, settings: ExportSettings(format: .png, bitDepth: 16), protect: [], hold: true)
        let temp = try XCTUnwrap(held.temp, "\(held)")
        XCTAssertEqual(temp.deletingLastPathComponent().resolvingSymlinksInPath().path, staging.resolvingSymlinksInPath().path)
        XCTAssertTrue(ExportWriteGuard.isOwnTemp(temp, of: target))
        XCTAssertEqual(try names(finals), [], "nothing in the export's folder while it is held")
        XCTAssertEqual(ExportWriteGuard.publish(temp, as: target), .success(target))
        let who = ExportMetadata(artist: markers[0], copyright: markers[1], website: markers[2])
        for (settings, name) in [(ExportSettings(), "IMG_1.jpg"), (ExportSettings(format: .png, bitDepth: 16), "IMG_1-2.png")] {
            let result = await exporter(engine, settings).export(original, to: finals.appending(path: name), expecting: nil, metadata: who)
            XCTAssertEqual(result, .done, name)
        }
        XCTAssertEqual(try names(finals), ["IMG_1-2.png", "IMG_1.jpg", "IMG_1.png"])
        for name in try names(finals) {
            var info = stat()
            XCTAssertEqual(lstat(finals.appending(path: name).path, &info), 0)
            XCTAssertEqual(info.st_flags & UInt32(UF_HIDDEN), 0, "\(name) is not hidden")
        }
    }

    /// EXPORT-HIDDEN: Update finals' swap parks the old final in the render's place, so a render held in the temp folder
    /// is moved beside the final first. A swap that fails after the old final got its .bak leaves the old final at the
    /// final's own name; a final saved over during the swap is kept at a visible .bak2 beside it, named in the note.
    /// Never in TMPDIR.
    func testAnUpdateFinalsSwapNeverLeavesTheOldFinalInTheTempFolder() throws {
        let finals = try folder("Finals")
        let staging = try XCTUnwrap(ExportWriteGuard.tempFolder)
        let target = finals.appending(path: "a.jpg")
        func held(_ text: String) throws -> URL {
            let temp = staging.appending(path: ".a.jpg.lt-export-\(getpid())-\(UUID().uuidString.prefix(8))")
            try Data(text.utf8).write(to: temp)
            return try ExportWriteGuard.beside(temp, of: target).get()
        }

        try Data("old".utf8).write(to: target)
        let render = try held("new")
        XCTAssertEqual(render.deletingLastPathComponent().path, finals.path)
        XCTAssertTrue(ExportWriteGuard.isOwnTemp(render, of: target))
        let failing: (String, String, UInt32) -> Int32 = { _, _, _ in errno = EIO; return -1 }
        let failed = LightCraft.replaceFinal(target, with: render, expect: FileStamp.of(target)!, rename: failing)
        XCTAssertEqual(try Data(contentsOf: target), Data("old".utf8), "the old final is where it was")
        guard case let .failed(words) = failed.result else { return XCTFail("\(failed.result)") }
        XCTAssertTrue(words.contains("a.jpg"), words)
        XCTAssertTrue(failed.renderStillHere)
        try fm.removeItem(at: render)

        let second = try held("newest")
        var saved = false
        let savingOver: (String, String) -> Int32 = { from, to in
            let made = Darwin.link(from, to)
            if !saved {
                saved = true
                try? Data("saved meanwhile".utf8).write(to: finals.appending(path: "x"))
                _ = rename(finals.appending(path: "x").path, from)
            }
            return made
        }
        let swapped = LightCraft.replaceFinal(target, with: second, expect: FileStamp.of(target)!, link: savingOver)
        XCTAssertEqual(try Data(contentsOf: target), Data("newest".utf8))
        XCTAssertEqual(try Data(contentsOf: finals.appending(path: "a.jpg.bak")), Data("old".utf8), "the old final at its .bak")
        XCTAssertEqual(try Data(contentsOf: finals.appending(path: "a.jpg.bak2")), Data("saved meanwhile".utf8))
        guard case let .noted(notes) = swapped.result else { return XCTFail("\(swapped.result)") }
        XCTAssertTrue(notes.contains { $0.contains("a.jpg.bak2") }, "\(notes)")
        XCTAssertEqual(try names(staging).filter { $0.hasPrefix(".a.jpg.") }, [], "nothing parked in the temp folder")
    }

    func testPublishingAHeldTempNeverReplacesAFile() throws {
        let finals = try folder("Finals")
        let target = finals.appending(path: "a.jpg")
        try Data("there first".utf8).write(to: target)
        let temp = finals.appending(path: ".a.jpg.lt-export-1-1")
        try Data("new".utf8).write(to: temp)
        XCTAssertEqual(ExportWriteGuard.publish(temp, as: target), .success(finals.appending(path: "a-2.jpg")))
        XCTAssertEqual(try Data(contentsOf: target), Data("there first".utf8))
        XCTAssertEqual(try names(finals), ["a-2.jpg", "a.jpg"])
    }

    func testAnUnreadableSidecarFailsAndWritesNothing() async throws {
        let engine = try engine()
        let copy = try folder("copy"), finals = try folder("Finals")
        let original = copy.appending(path: "IMG_1.JPG")
        try picture(original)
        try Data("not xmp at all".utf8).write(to: copy.appending(path: "IMG_1.xmp"))
        let result = await exporter(engine).export(original, to: finals.appending(path: "IMG_1.jpg"), expecting: nil)
        guard case .failed = result else { return XCTFail("exported without its edits: \(result)") }
        XCTAssertEqual(try names(finals), [])
    }

    // MARK: S-T: TIFF, and the hidden and Lightroom folder refusals

    /// The picture's samples as 16-bit RGBA in its own colour space (8-bit widened exactly), so a PNG and a TIFF of the
    /// same render can be compared sample for sample.
    private func samples(_ image: CGImage) throws -> [UInt16] {
        var out = [UInt16](repeating: 0, count: image.width * image.height * 4)
        let space = try XCTUnwrap(image.colorSpace)
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        let ctx = try XCTUnwrap(CGContext(data: &out, width: image.width, height: image.height, bitsPerComponent: 16,
                                          bytesPerRow: image.width * 8, space: space, bitmapInfo: info))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return out
    }

    private func storage(_ url: URL) throws -> [Int?] {
        let s = ExportCreditWriter.storage(try Data(contentsOf: url))
        return [s?.compression, s?.depth]
    }

    /// The raw bytes of a TIFF's ICC profile tag (34675) in its first IFD, read from the file itself.
    private func iccTag(_ url: URL) throws -> Data? {
        let d = [UInt8](try Data(contentsOf: url))
        let little = d[0] == 0x49
        func u16(_ at: Int) -> Int { little ? Int(d[at]) | Int(d[at + 1]) << 8 : Int(d[at]) << 8 | Int(d[at + 1]) }
        func u32(_ at: Int) -> Int { little ? u16(at) | u16(at + 2) << 16 : u16(at) << 16 | u16(at + 2) }
        let ifd = u32(4)
        for entry in 0..<u16(ifd) {
            let at = ifd + 2 + entry * 12
            guard u16(at) == 34675 else { continue }
            let (count, offset) = (u32(at + 4), u32(at + 8))
            return Data(d[offset..<(offset + count)])
        }
        return nil
    }

    func testTheGuardTakesTifOrTiffForATiffOnly() throws {
        let finals = try folder("Finals")
        let original = try folder("copy").appending(path: "IMG_1.CR2")
        for name in ["a.tif", "a.tiff", "a.TIF"] {
            XCTAssertNil(ExportWriteGuard.problem(target: finals.appending(path: name), original: original, format: .tiff, protected: []), name)
        }
        let refused: [(String, ExportSettings.Format)] = [("a.jpg", .tiff), ("a.png", .tiff), ("a.tf", .tiff), ("a.tif.jpg", .tiff),
                                                           ("a.tif", .jpeg), ("a.tiff", .png)]
        for (name, format) in refused {
            XCTAssertNotNil(ExportWriteGuard.problem(target: finals.appending(path: name), original: original, format: format, protected: []), name)
        }
    }

    func testTheGuardRefusesAHiddenFolderAndAnyFolderInsideOne() throws {
        let original = try folder("copy").appending(path: "IMG_1.CR2")
        let hidden = try folder("Shoots/.secret"), deeper = try folder("Shoots/.secret/Exported")
        let link = root.appending(path: "visible-link")
        try fm.createSymbolicLink(at: link, withDestinationURL: hidden)
        // And the path as asked: a hidden link to a visible folder (resolved, it is visible).
        let open = try folder("Shoots/Open")
        let alias = root.appending(path: "Shoots/.alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: open)
        XCTAssertFalse(alias.resolvingSymlinksInPath().pathComponents.contains { $0.hasPrefix(".") })
        for target in [hidden.appending(path: "a.jpg"), deeper.appending(path: "a.jpg"), link.appending(path: "a.jpg"), alias.appending(path: "a.jpg")] {
            let problem = ExportWriteGuard.problem(target: target, original: original, format: .jpeg, protected: [])
            XCTAssertTrue(problem?.contains("hidden folder") == true, "\(target.path): \(problem ?? "allowed")")
        }
        XCTAssertNil(ExportWriteGuard.problem(target: try folder("Shoots/Finals").appending(path: "a.jpg"), original: original, format: .jpeg, protected: []))
    }

    func testTheGuardRefusesALightroomLibrarysFolders() throws {
        let original = try folder("copy").appending(path: "IMG_1.CR2")
        let library = try folder("Lightroom")
        try Data("not a real one".utf8).write(to: library.appending(path: "Lightroom Catalog.LRCAT"))
        let inside = [try folder("Lightroom"), try folder("Lightroom/Lightroom Catalog Previews.lrdata"),
                      try folder("Lightroom/Lightroom Catalog Previews.lrdata/0/A"), try folder("Lightroom/Smart Previews"),
                      try folder("Lightroom/Previews"), try folder("Other.lrcat-data"), try folder("Lightroom Library.lrlibrary/originals")]
        for f in inside {
            let problem = ExportWriteGuard.problem(target: f.appending(path: "a.jpg"), original: original, format: .jpeg, protected: [])
            XCTAssertTrue(problem?.contains("Lightroom") == true, "\(f.path): \(problem ?? "allowed")")
        }
        for f in [try folder("Away/Previews"), try folder("Exported")] {
            XCTAssertNil(ExportWriteGuard.problem(target: f.appending(path: "a.jpg"), original: original, format: .jpeg, protected: []), f.path)
        }
    }

    /// A folder that can't be listed (write and enter only) is refused, and says so, not "holds a Lightroom library";
    /// in both layers.
    func testAFolderThatCantBeListedIsRefusedWithThatReason() async throws {
        let engine = try engine()
        let original = try folder("copy").appending(path: "IMG_1.JPG")
        try picture(original)
        let closed = try folder("Closed"), parent = try folder("Parent"), previews = try folder("Parent/Previews")
        for f in [closed, parent] { try fm.setAttributes([.posixPermissions: 0o300], ofItemAtPath: f.path) }
        var words: [String] = []
        for target in [closed.appending(path: "IMG_1.jpg"), previews.appending(path: "IMG_1.jpg")] {
            words.append(ExportWriteGuard.problem(target: target, original: original, format: .jpeg, protected: []) ?? "allowed")
            let reply = try await engine.export(original, to: target, settings: ExportSettings(), protect: [])
            XCTAssertEqual(reply.kind, "guard", "\(target.path): \(reply.error ?? "written")")
            words.append(reply.error ?? "written")
        }
        for f in [closed, parent] { try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path) }
        for w in words {
            XCTAssertTrue(w.contains("can't be listed (checked for a Lightroom library)"), w)
            XCTAssertFalse(w.contains("holds a Lightroom library"), w)
        }
        XCTAssertEqual(try names(closed), [])
        XCTAssertEqual(try names(previews), [])
    }

    func testTheEngineRefusesAHiddenOrLightroomFolderByItself() async throws {
        let engine = try engine()
        let original = try folder("copy").appending(path: "IMG_1.JPG")
        try picture(original)
        let library = try folder("Lightroom")
        try Data("x".utf8).write(to: library.appending(path: "Lightroom Catalog.lrcat"))
        for f in [try folder(".hidden"), try folder("Finals/.x/y"), library, try folder("Lightroom/Smart Previews")] {
            let reply = try await engine.export(original, to: f.appending(path: "IMG_1.jpg"), settings: ExportSettings(), protect: [])
            XCTAssertEqual(reply.kind, "guard", "\(f.path): \(reply.error ?? "written")")
            XCTAssertNil(reply.written)
        }
        XCTAssertEqual(try names(library), ["Lightroom Catalog.lrcat", "Smart Previews"])
        XCTAssertEqual(try names(root.appending(path: ".hidden")), [])
    }

    func testATiffIsWrittenAtEightAndSixteenBitsWithNoCompressionOrLzwAndMatchesThePng() async throws {
        let engine = try engine()
        let finals = try folder("Finals")
        let original = try folder("copy").appending(path: "IMG_1.JPG")
        try picture(original)
        for depth in [8, 16] {
            let png = finals.appending(path: "same-\(depth).png")
            let madePng = await exporter(engine, ExportSettings(format: .png, bitDepth: depth)).export(original, to: png, expecting: nil)
            XCTAssertEqual(madePng, .done)
            let want = try samples(try image(png))
            for (compression, tag) in [(ExportSettings.Compression.none, 1), (.lzw, 5)] {
                let target = finals.appending(path: "IMG_1-\(depth)-\(compression.rawValue).tif")
                let settings = ExportSettings(format: .tiff, bitDepth: depth, compression: compression)
                let result = await exporter(engine, settings).export(original, to: target, expecting: nil)
                XCTAssertEqual(result, .done, target.lastPathComponent)
                let made = try image(target)
                XCTAssertEqual([made.width, made.height], [96, 64])
                XCTAssertEqual(made.bitsPerComponent, depth)
                XCTAssertEqual(try storage(target), [tag, depth], target.lastPathComponent)
                XCTAssertTrue(profileName(target).contains("sRGB"), profileName(target))
                XCTAssertEqual(try samples(made), want, "\(target.lastPathComponent): the same pixels as the PNG")
            }
        }
        // The defaults: 16-bit and LZW.
        let byDefault = await exporter(engine, ExportSettings(format: .tiff)).export(original, to: finals.appending(path: "d.tiff"), expecting: nil)
        XCTAssertEqual(byDefault, .done)
        XCTAssertEqual(try storage(finals.appending(path: "d.tiff")), [5, 16])
        XCTAssertFalse(try names(finals).contains { $0.hasPrefix(".") }, "no hidden temp left")
    }

    func testATiffConvertsEachColourSpaceAndEmbedsItsProfile() async throws {
        let engine = try engine()
        let copy = try folder("copy"), finals = try folder("Finals")
        let original = copy.appending(path: "swatch.JPG")
        let swatch: (CGFloat, CGFloat, CGFloat) = (0.85, 0.25, 0.15)
        try picture(original, width: 32, height: 32, colour: swatch)
        // Look-independent: a bare photo exports from the starting profile (Neutral since 2026-12-02), so each space is compared with the sRGB
        // export of the same swatch (the first in the list), never with the swatch's own colour.
        var reference: [Int]?
        var stored: [String: [UInt16]] = [:]
        for (space, marker) in [(ExportSettings.ColourSpace.sRGB, "sRGB"), (.displayP3, "P3"), (.adobeRGB, "Adobe")] {
            let target = finals.appending(path: "swatch-\(space.rawValue).tif")
            let result = await exporter(engine, ExportSettings(format: .tiff, colourSpace: space)).export(original, to: target, expecting: nil)
            XCTAssertEqual(result, .done, space.rawValue)
            XCTAssertTrue(profileName(target).contains(marker), "\(space.rawValue): profile \(profileName(target))")
            let made = try image(target)
            let back = try srgbCentre(made)
            if let reference {
                for c in 0..<3 { XCTAssertEqual(back[c], reference[c], accuracy: 6, "\(space.rawValue) channel \(c): \(back) for the sRGB \(reference)") }
            } else {
                reference = back
            }
            stored[space.rawValue] = Array(try samples(made).prefix(4))
        }
        XCTAssertNotEqual(stored["srgb"], stored["displayP3"], "converted, not only tagged")
        XCTAssertNotEqual(stored["srgb"], stored["adobeRgb"], "converted, not only tagged")
    }

    /// The credit on a TIFF: the same pixels, depth, profile and compression as the same export without it, the credit's
    /// fields there, and no location (the original carries GPS and place names).
    func testTheCreditOnATiffKeepsItsPixelsAndCompressionAndCarriesNoLocation() async throws {
        let engine = try engine()
        let copy = try folder("copy"), plain = try folder("plain"), credited = try folder("credited")
        let original = copy.appending(path: "IMG_1.JPG")
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 96, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let gradient = CGGradient(colorsSpace: space, colors: [CGColor(red: 0.9, green: 0.6, blue: 0.3, alpha: 1), CGColor(red: 0.2, green: 0.4, blue: 0.7, alpha: 1)] as CFArray, locations: nil)!
        ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 96, y: 64), options: [])
        let properties: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 48.85, kCGImagePropertyGPSLatitudeRef: "N",
                                            kCGImagePropertyGPSLongitude: 2.35, kCGImagePropertyGPSLongitudeRef: "E"],
            kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCCity: "LtCityMark", kCGImagePropertyIPTCCountryPrimaryLocationName: "LtCountryMark",
                                             kCGImagePropertyIPTCKeywords: ["LtKeywordMark"]],
        ]
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(original as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, ctx.makeImage()!, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let who = ExportMetadata(artist: markers[0], copyright: markers[1], website: markers[2])
        for depth in [8, 16] {
            for (compression, tag) in [(ExportSettings.Compression.none, 1), (.lzw, 5)] {
                let name = "IMG_1-\(depth)-\(compression.rawValue).tif"
                let settings = ExportSettings(format: .tiff, bitDepth: depth, compression: compression)
                let unCredited = await exporter(engine, settings).export(original, to: plain.appending(path: name), expecting: nil)
                XCTAssertEqual(unCredited, .done, name)
                let result = await exporter(engine, settings).export(original, to: credited.appending(path: name), expecting: nil, metadata: who)
                XCTAssertEqual(result, .done, name)
                let (a, b) = (plain.appending(path: name), credited.appending(path: name))
                XCTAssertEqual(try storage(b), [tag, depth], "\(name): the compression and depth survive the credit")
                XCTAssertEqual(try image(b).dataProvider?.data as Data?, try image(a).dataProvider?.data as Data?, "\(name): the pixels are identical")
                XCTAssertEqual(try image(b).colorSpace?.copyICCData() as Data?, try image(a).colorSpace?.copyICCData() as Data?, "\(name): the profile")
                let embedded = try XCTUnwrap(try iccTag(a), "\(name): an ICC tag")
                XCTAssertEqual(try iccTag(b), embedded, "\(name): the embedded ICC bytes, as stored in the file, are the same")
                let source = try XCTUnwrap(CGImageSourceCreateWithURL(b as CFURL, nil))
                let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
                let tags = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
                XCTAssertEqual(tags[kCGImagePropertyTIFFArtist] as? String, markers[0], name)
                XCTAssertEqual(tags[kCGImagePropertyTIFFCopyright] as? String, markers[1], name)
                let iptc = props[kCGImagePropertyIPTCDictionary] as? [CFString: Any] ?? [:]
                XCTAssertEqual(iptc[kCGImagePropertyIPTCByline] as? [String], [markers[0]], name)
                XCTAssertNil(props[kCGImagePropertyGPSDictionary], "\(name): GPS")
                let text = String(decoding: try Data(contentsOf: b), as: UTF8.self)
                for marker in markers { XCTAssertTrue(text.contains(marker), "\(name): \(marker)") }
                for place in ["LtCityMark", "LtCountryMark", "GPSLatitude"] { XCTAssertFalse(text.contains(place), "\(name) carries \(place)") }
                XCTAssertTrue(text.contains("LtKeywordMark"), "\(name): keywords stay")
            }
        }
        XCTAssertFalse(try names(credited).contains { $0.hasPrefix(".") }, "no hidden temp left")
    }

    // MARK: DN1, Denoise

    /// DN1: a raw with Denoise on exported "Denoise needs a library on disk to keep its pictures in"; it now exports, as
    /// the export sheet's PNG and its low-res copy, and comes out unlike the same raw at Denoise 0.
    func testARawWithDenoiseOnExportsDenoised() async throws {
        let sample = try RealSample.cr2()
        let engine = try engine()
        var pictures: [Data] = []
        for amount in ["0.0", "100.0"] {
            let shoot = try folder("denoise-\(amount)"), out = try folder("out-\(amount)")
            let raw = shoot.appending(path: "IMG.CR2")
            try fm.copyItem(at: sample, to: raw)
            try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: raw.path)
            let off = #""enhance":{"denoise":0.0,"#
            XCTAssertTrue(LightCraftSidecarFixture.edited.contains(off))
            let sidecar = LightCraftSidecarFixture.edited.replacingOccurrences(of: off, with: #""enhance":{"denoise":\#(amount),"#)
            try Data(sidecar.utf8).write(to: shoot.appending(path: "IMG.xmp"))
            let made = await exporter(engine, ExportSettings(format: .png, longEdge: 400, colourSpace: .sRGB, bitDepth: 8))
                .exportAll([raw], into: out)
            XCTAssertEqual(made.outcomes.first?.result, .done, "Denoise \(amount)")
            let low = await exporter(engine, ExportSheetModel.lowResSettings).exportAll([raw], into: try folder("low-\(amount)"))
            XCTAssertEqual(low.outcomes.first?.result, .done, "low-res, Denoise \(amount)")
            pictures.append(try rgba(out.appending(path: "IMG.png")))
        }
        XCTAssertEqual(pictures[0].count, pictures[1].count)
        XCTAssertNotEqual(pictures[0], pictures[1], "the export is made from the denoised picture")
    }

    /// DN1: the engine starts some errors with the photo's file name, and every list of failures names the photo
    /// already: the reply keeps the name out, so it is shown once.
    func testAnEngineErrorNamingThePhotoIsShownWithTheNameOnce() {
        let raw = URL(fileURLWithPath: "/shoot/5DM04222.CR2")
        let error = "5DM04222.CR2: Denoise needs a library on disk to keep its pictures in"
        XCTAssertEqual(EmbeddedRenderEngine.unnamed(error, raw), "Denoise needs a library on disk to keep its pictures in")
        XCTAssertEqual(EmbeddedRenderEngine.unnamed("no such photo", raw), "no such photo")
        XCTAssertEqual(EmbeddedRenderEngine.unnamed("IMG.CR2: another photo", raw), "IMG.CR2: another photo")
        let reply = EmbeddedRenderEngine.ExportReply(kind: "exportFailed", error: EmbeddedRenderEngine.unnamed(error, raw))
        XCTAssertEqual(EmbeddedFinalExporter.failure(reply, target: URL(fileURLWithPath: "/out/5DM04222.png")),
                       .failed("Denoise needs a library on disk to keep its pictures in"))
    }

    private func rgba(_ url: URL) throws -> Data {
        let picture = try image(url)
        let (w, h) = (picture.width, picture.height)
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try XCTUnwrap(CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(picture, in: CGRect(x: 0, y: 0, width: w, height: h))
        return Data(bytes)
    }
}

/// Counts calls (the cancel test's "has it been cancelled" answer).
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func next() -> Int { lock.withLock { n += 1; return n } }
}
