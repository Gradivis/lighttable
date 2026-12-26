//
//  OpenOneTiffTests.swift
//  LightTableTests
//
//  OPEN1 (1): a TIFF original end to end on the linked-in engine, headless, on made-up 8- and 16-bit RGB TIFFs in this
//  run's own temporary folder: it is listed and decoded, opens for editing, takes an Exposure and a crop, saves them to
//  its sidecar (the TIFF itself untouched), opens again with the same edits, renders brighter, exports at the cropped
//  size as JPEG and TIFF, and its pick round-trips. Nothing is deleted, nothing of his is read.
//

import CoreGraphics
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class OpenOneTiffTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var engine: EmbeddedRenderEngine!
    private let width = 480
    private let height = 320

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableOpenOneTiff-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: shoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
        engine = try EmbeddedRenderEngine(configFolder: root.appending(path: "config", directoryHint: .isDirectory))
    }

    private var shoot: URL { root.appending(path: "shoot", directoryHint: .isDirectory) }
    private var finals: URL { root.appending(path: "Finals", directoryHint: .isDirectory) }

    /// An RGB TIFF, a soft gradient, at 8 or 16 bits a channel.
    private func tiff(_ name: String, bits: Int) throws -> URL {
        let channels = 3
        let bytesPer = bits / 8
        var pixels = Data(count: width * height * channels * bytesPer)
        pixels.withUnsafeMutableBytes { raw in
            for y in 0..<height { for x in 0..<width { for c in 0..<channels {
                let value = 0.15 + 0.5 * Double(x + y * c) / Double(width + height * 2)
                let i = (y * width + x) * channels + c
                if bits == 16 {
                    raw.storeBytes(of: UInt16(value * 65535).littleEndian, toByteOffset: i * 2, as: UInt16.self)
                } else {
                    raw[i] = UInt8(value * 255)
                }
            } } }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: pixels as CFData))
        let info = bits == 16 ? CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
                              : CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue)
        let image = try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: bits, bitsPerPixel: bits * channels,
                                          bytesPerRow: width * channels * bytesPer, space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                                          bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let url = shoot.appending(path: name)
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    private func session(_ original: URL, engine: EmbeddedRenderEngine? = nil) async throws -> EditSession {
        let engine = engine ?? self.engine!
        let catalogue = try await engine.catalogue()
        var environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
        environment.idle = .seconds(600)
        let opened = try await EditSession.open(original, catalogue: catalogue, environment: environment) { true }
        let session = try XCTUnwrap(opened, "\(original.lastPathComponent) opens for editing")
        _ = await session.settledCropRefusal()
        XCTAssertTrue(session.cropEditsAllowed, "crop commands are allowed on \(original.lastPathComponent)")
        return session
    }

    private func rendered(_ session: EditSession, _ original: URL, engine: EmbeddedRenderEngine? = nil) async throws -> RenderedImage {
        let engine = engine ?? self.engine!
        let photo = try await engine.open(original)
        try await engine.setEdits(session.renderArguments, of: photo)
        let image = try await engine.render(RenderRequest(photo: photo, width: 1000, height: 1000, requestID: 1))
        await engine.closePhoto(photo)
        return image
    }

    private func mean(_ image: RenderedImage) -> Double {
        var sum = 0.0
        var n = 0.0
        for y in stride(from: image.height / 4, to: image.height * 3 / 4, by: 4) {
            for x in stride(from: image.width / 4, to: image.width * 3 / 4, by: 4) {
                let i = y * image.stride + x * 4
                sum += Double(image.rgba[i]) + Double(image.rgba[i + 1]) + Double(image.rgba[i + 2])
                n += 3
            }
        }
        return sum / n
    }

    private func image(_ url: URL) throws -> CGImage {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    func testATiffIsListedEditedSavedReopenedAndExported() async throws {
        for (name, bits) in [("SCAN8.tif", 8), ("SCAN16.tiff", 16)] {
            let original = try tiff(name, bits: bits)
            let bytes = try Data(contentsOf: original)
            let stem = original.deletingPathExtension().lastPathComponent

            // Listed as an original and decoded for the grid.
            guard case let .files(_, listed) = Originals.list(shoot.path) else { return XCTFail("\(name): the shoot folder lists") }
            XCTAssertTrue(listed.contains(original), "\(name) is listed as an original")
            let large = await Thumbnails.large(for: original)
            XCTAssertNotNil(large, "\(name) decodes for the loupe")

            // Edited: Exposure +1 and a crop, then saved to the sidecar only.
            let session = try await session(original)
            let plain = try await rendered(session, original)
            let exposure = try XCTUnwrap(session.catalogue["light.exposure"])
            XCTAssertTrue(session.edit { $0.set(exposure, to: 1) })
            _ = try await session.perform("crop.set", params: #"{"rect":[0.1,0.1,0.6,0.9]}"#)
            let edited = try await rendered(session, original)
            XCTAssertGreaterThan(mean(edited), mean(plain) + 10, "\(name): Exposure +1 brightens the picture")
            await session.save()
            XCTAssertEqual(session.saving, .saved, name)
            let sidecar = shoot.appending(path: "\(stem).xmp")
            XCTAssertNotNil(SidecarReader.read(sidecar)?.lcSettings, "\(name): the edit is in \(stem).xmp")
            XCTAssertEqual(try Data(contentsOf: original), bytes, "\(name): the TIFF itself is untouched")
            _ = await session.close()

            // Reopened on a fresh engine: the same edits.
            let fresh = try EmbeddedRenderEngine(configFolder: root.appending(path: "config-\(stem)", directoryHint: .isDirectory))
            let reopened = try await self.session(original, engine: fresh)
            XCTAssertEqual(reopened.edits.value(exposure), 1, accuracy: 1e-6, "\(name): Exposure kept")
            for (got, want) in zip(CropFrame.rect(of: reopened.document), [0.1, 0.1, 0.6, 0.9]) {
                XCTAssertEqual(got, want, accuracy: 1e-6, "\(name): crop kept")
            }
            XCTAssertFalse(reopened.hasUnsavedEdits, name)
            let again = try await rendered(reopened, original, engine: fresh)
            XCTAssertEqual([again.width, again.height], [edited.width, edited.height], "\(name): the same rendered size")
            _ = await reopened.close()

            // Exported at the cropped size as JPEG and as 16-bit TIFF; only the sidecar is beside the original.
            for (settings, target) in [(ExportSettings(), "\(stem).jpg"), (ExportSettings(format: .tiff, bitDepth: 16), "\(stem)-16.tif")] {
                let url = finals.appending(path: target)
                let result = await EmbeddedFinalExporter(engine: engine, settings: settings, protectedFolders: []).export(original, to: url, expecting: nil)
                XCTAssertEqual(result, .done, target)
                let made = try image(url)
                XCTAssertEqual(Double(made.width), Double(width) * 0.5, accuracy: 1.5, "\(target): cropped width")
                XCTAssertEqual(Double(made.height), Double(height) * 0.8, accuracy: 1.5, "\(target): cropped height")
            }
            XCTAssertEqual(try Data(contentsOf: original), bytes, "\(name): untouched by the export")

            // Picked: the pick is kept under the TIFF's own name.
            _ = try PhotoshootPicks.set([name], picked: true, stage: .editing, in: shoot, photoshoot: "tiff", originals: shoot.path)
            XCTAssertTrue(PhotoshootPicks.read(in: shoot).names(.editing).contains(name), "\(name): picked")
        }
    }
}
