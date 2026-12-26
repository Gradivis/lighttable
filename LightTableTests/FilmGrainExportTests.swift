//
//  FilmGrainExportTests.swift
//  LightTableTests
//
//  GRAIN1 G1d: Film Grain in every held export (credit JPEG by the engine's `pixels` encode, credit PNG and 16-bit TIFF,
//  a version's final, a print), last and at the export's own size: an export with it differs from one without, one
//  with none is unchanged, and the grain a held export carries is the loupe's at the same size. On the linked-in engine
//  with made-up pictures under the test run root.
//

import CoreGraphics
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class FilmGrainExportTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private let (width, height) = (1200, 800)
    private static let strong = #"{"amount":100,"colour":0,"iso":3200,"roughness":50,"seed":4242,"size":25,"tone":0,"v":1}"#
    private static let zero = #"{"amount":0,"colour":0,"iso":3200,"roughness":50,"seed":4242,"size":25,"tone":0,"v":1}"#

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableG1d-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func engine() throws -> EmbeddedRenderEngine {
        try EmbeddedRenderEngine(configFolder: root.appending(path: "config", directoryHint: .isDirectory))
    }

    /// A mid-tone graded JPEG (an original) in its own folder, with a sidecar holding `grain` as `lt:grain` (nil: none).
    private func original(_ name: String, grain: String?) throws -> URL {
        let folder = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "IMG_1.JPG")
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let gradient = CGGradient(colorsSpace: space, colors: [CGColor(red: 0.35, green: 0.4, blue: 0.45, alpha: 1),
                                                               CGColor(red: 0.65, green: 0.55, blue: 0.5, alpha: 1)] as CFArray, locations: nil)!
        ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let own = grain.map { "<lt:grain>\($0)</lt:grain>" } ?? ""
        let xmp = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about="" xmlns:lt="http://ns.lighttable.app/lt/1.0/">\(own)</rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        """
        try Data(xmp.utf8).write(to: folder.appending(path: "IMG_1.xmp"))
        return url
    }

    private func out(_ name: String) throws -> URL {
        let url = root.appending(path: "out-\(name)", directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The file's picture as sRGB RGBA8 (converted through its own profile).
    private func pixels(_ url: URL) throws -> [UInt8] {
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil)), 0, nil))
        return try pixels(image)
    }

    private func pixels(_ image: CGImage) throws -> [UInt8] {
        var px = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let ctx = try XCTUnwrap(CGContext(data: &px, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return px
    }

    /// Mean absolute difference over the colour channels.
    private func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        XCTAssertEqual(a.count, b.count)
        var sum = 0.0, n = 0.0
        for i in 0..<min(a.count, b.count) where i % 4 != 3 { sum += abs(Double(a[i]) - Double(b[i])); n += 1 }
        return sum / max(n, 1)
    }

    /// Correlation of two pixel-wise differences (the grain each one carries).
    private func correlation(_ a: [Double], _ b: [Double]) -> Double {
        let (ma, mb) = (a.reduce(0, +) / Double(a.count), b.reduce(0, +) / Double(b.count))
        var (ab, aa, bb) = (0.0, 0.0, 0.0)
        for i in a.indices { ab += (a[i] - ma) * (b[i] - mb); aa += (a[i] - ma) * (a[i] - ma); bb += (b[i] - mb) * (b[i] - mb) }
        return ab / max((aa * bb).squareRoot(), 1e-9)
    }

    private func delta(_ on: [UInt8], _ off: [UInt8]) -> [Double] {
        on.indices.filter { $0 % 4 != 3 }.map { Double(on[$0]) - Double(off[$0]) }
    }

    private let credit = ExportMetadata(artist: "G1d", copyright: "", website: "")

    private func export(_ exporter: EmbeddedFinalExporter, _ original: URL, as name: String, into folder: URL,
                        metadata: ExportMetadata = .none) async throws -> URL {
        let target = folder.appending(path: name)
        let (result, written) = await exporter.exportWritten(original, to: target, expecting: nil, metadata: metadata)
        if case let .failed(why) = result { XCTFail(why) }
        return try XCTUnwrap(written)
    }

    // MARK: Every held export

    func testEveryHeldExportCarriesFilmGrainAndOneWithNoneIsUnchanged() async throws {
        let engine = try engine()
        let on = try original("on", grain: Self.strong)
        let zero = try original("zero", grain: Self.zero)
        let none = try original("none", grain: nil)
        let cases: [(String, ExportSettings, ExportMetadata, PrintJob?)] = [
            ("credit.jpg", ExportSettings(format: .jpeg), credit, nil),
            ("credit.png", ExportSettings(format: .png), credit, nil),
            ("credit16.tif", ExportSettings(format: .tiff, bitDepth: 16), credit, nil),
            ("print.tif", ExportSettings(), .none, PrintJob(proof: SoftProofSettings(), layer: nil)),
        ]
        for (name, settings, metadata, print) in cases {
            let exporter = EmbeddedFinalExporter(engine: engine, settings: settings, protectedFolders: [], print: print)
            let withGrain = try pixels(try await export(exporter, on, as: name, into: try out("on-\(name)"), metadata: metadata))
            let atZero = try pixels(try await export(exporter, zero, as: name, into: try out("zero-\(name)"), metadata: metadata))
            let without = try pixels(try await export(exporter, none, as: name, into: try out("none-\(name)"), metadata: metadata))
            XCTAssertEqual(atZero, without, "\(name): Film Grain at Amount 0 takes no new step")
            XCTAssertGreaterThan(difference(withGrain, without), 1.0, "\(name): the held export carries Film Grain")
            XCTAssertLessThan(difference(withGrain, without), 25, "\(name): grain, not another picture")
        }
    }

    /// MCP-EDIT (Part A audit): an export that is not held (no credit, heal, denoise or print) gets Film Grain inside the
    /// engine; until now only held exports were checked.
    func testAPlainExportCarriesFilmGrainDrawnInsideTheEngine() async throws {
        let engine = try engine()
        let on = try original("plain-on", grain: Self.strong)
        let none = try original("plain-none", grain: nil)
        for (name, settings) in [("plain.png", ExportSettings(format: .png)), ("plain.jpg", ExportSettings(format: .jpeg))] {
            let exporter = EmbeddedFinalExporter(engine: engine, settings: settings, protectedFolders: [])
            let withGrain = try pixels(try await export(exporter, on, as: name, into: try out("p-on-\(name)")))
            let without = try pixels(try await export(exporter, none, as: name, into: try out("p-off-\(name)")))
            XCTAssertGreaterThan(difference(withGrain, without), 1.0, "\(name): the plain export carries Film Grain")
            XCTAssertLessThan(difference(withGrain, without), 25, "\(name): grain, not another picture")
        }
    }

    func testAVersionsFinalCarriesItsOwnFilmGrain() async throws {
        let engine = try engine()
        let raw = try original("version", grain: nil)
        let photo = try await engine.open(raw)
        let document = try await engine.settings(of: photo)
        await engine.closePhoto(photo)
        func version(_ grain: String?) -> PhotoVersion {
            PhotoVersion(id: "v2", name: "Two", created: "2026-12-04", basedOn: nil, basedOnName: nil,
                         edit: VersionEdit(document: document, grain: grain))
        }
        let finals = EmbeddedFinalExporter.forFinals(engine: engine, protectedFolders: [])
        let withGrain = try pixels(try await export(finals.forVersion(version(Self.strong)), raw, as: "a.jpg", into: try out("v-on")))
        let without = try pixels(try await export(finals.forVersion(version(nil)), raw, as: "a.jpg", into: try out("v-off")))
        XCTAssertGreaterThan(difference(withGrain, without), 1.0, "the version's final carries its Film Grain")

        // The version's own grain, never the sidecar's: a sidecar with grain and a version with none exports none.
        let sidecarGrain = try original("version-sidecar", grain: Self.strong)
        let plain = try pixels(try await export(finals.forVersion(version(nil)), sidecarGrain, as: "a.jpg", into: try out("v-sidecar")))
        XCTAssertEqual(difference(plain, without), 0, accuracy: 0.01)
    }

    /// ALT-EXPORT-TIME: an alternate's JPEG is now held (its capture times are moved), so with Film Grain it is drawn as
    /// a 16-bit TIFF and encoded by the engine; its grain must be what the same grain gives on a plain (not held) export.
    func testAnAlternatesHeldJPEGCarriesTheSameGrainAsAPlainExport() async throws {
        let engine = try engine()
        let on = try original("alt-plain-on", grain: Self.strong)
        let none = try original("alt-plain-none", grain: nil)
        let plain = EmbeddedFinalExporter(engine: engine, settings: ExportSettings(format: .jpeg), protectedFolders: [])
        let plainOn = try pixels(try await export(plain, on, as: "a.jpg", into: try out("ap-on")))
        let plainOff = try pixels(try await export(plain, none, as: "a.jpg", into: try out("ap-off")))
        let photo = try await engine.open(none)
        let document = try await engine.settings(of: photo)
        await engine.closePhoto(photo)
        func alternate(_ grain: String?) -> EmbeddedFinalExporter {
            plain.forVersion(PhotoVersion(id: "v2", name: "BW", created: "2026-12-18", basedOn: nil, basedOnName: nil,
                                          edit: VersionEdit(document: document, grain: grain)), alternate: 1)
        }
        let altOn = try pixels(try await export(alternate(Self.strong), none, as: "a.jpg", into: try out("aa-on")))
        let altOff = try pixels(try await export(alternate(nil), none, as: "a.jpg", into: try out("aa-off")))
        XCTAssertLessThan(difference(altOff, plainOff), 0.5, "without grain, the held alternate is the plain picture")
        XCTAssertGreaterThan(difference(altOn, altOff), 1.0, "the held alternate carries Film Grain")
        XCTAssertLessThan(difference(altOn, plainOn), 0.5, "the same grain as the plain export")
    }

    // MARK: Composite order and size

    /// Grain is the last step at the export's own size: a held PNG's grain (export with minus export without) is the
    /// loupe's grain at the same size, both drawn on the finished picture.
    func testAHeldExportsGrainIsTheLoupesAtTheSameSize() async throws {
        let engine = try engine()
        let on = try original("loupe-on", grain: Self.strong)
        let none = try original("loupe-none", grain: nil)
        let exporter = EmbeddedFinalExporter(engine: engine, settings: ExportSettings(format: .png), protectedFolders: [])
        let exported = delta(try pixels(try await export(exporter, on, as: "a.png", into: try out("o-on"), metadata: credit)),
                             try pixels(try await export(exporter, none, as: "a.png", into: try out("o-off"), metadata: credit)))
        func loupe(_ original: URL) async throws -> [UInt8] {
            let photo = try await engine.open(original)
            let rendered = try await engine.render(RenderRequest(photo: photo, width: width, height: height, requestID: 1))
            await engine.closePhoto(photo)
            XCTAssertEqual([rendered.width, rendered.height], [width, height])
            return try pixels(try XCTUnwrap(EditPanel.image(rendered)))
        }
        let shown = delta(try await loupe(on), try await loupe(none))
        XCTAssertEqual(exported.count, shown.count)
        XCTAssertGreaterThan(correlation(exported, shown), 0.95, "the same grain, on the same frame")
        let rms = { (d: [Double]) in (d.map { $0 * $0 }.reduce(0, +) / Double(d.count)).squareRoot() }
        XCTAssertEqual(rms(exported), rms(shown), accuracy: rms(shown) * 0.1, "the same strength")
    }
}
