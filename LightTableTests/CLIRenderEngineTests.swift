//
//  CLIRenderEngineTests.swift
//  LightTableTests
//
//  S1: the RenderEngine that renders through lightcraft-cli. A fake Runner only: the real CLI
//  never runs here. Fake files, each test in its own unique temporary folder, nothing deleted.
//

import CoreGraphics
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

/// Stands in for lightcraft-cli: records each call and writes a small JPEG at the `-o` path, or fails.
final class FakeCLI: @unchecked Sendable {
    enum Mode { case write(width: Int, height: Int), fail, writeNothing }

    private let lock = NSLock()
    private var _calls: [[String]] = []
    private var _running = 0
    private var _most = 0
    var mode: Mode = .write(width: 600, height: 400)
    /// Held back until `release()` (the first call only), so a test can ask again while it runs.
    var holdFirst = false
    private var released = false

    var calls: [[String]] { lock.withLock { _calls } }
    var mostAtOnce: Int { lock.withLock { _most } }
    func release() { lock.withLock { released = true } }

    var runner: LightCraft.Runner {
        { [self] executable, arguments in await run(executable, arguments) }
    }

    private func run(_ executable: String, _ arguments: [String]) async -> ConnectionTest.Output {
        let (first, mode) = lock.withLock { () -> (Bool, Mode) in
            _calls.append([executable] + arguments)
            _running += 1
            _most = max(_most, _running)
            return (_calls.count == 1, self.mode)
        }
        defer { lock.withLock { _running -= 1 } }
        if first && holdFirst {
            while !lock.withLock({ released }) { try? await Task.sleep(for: .milliseconds(5)) }
        }
        // Long enough that a second render, were it let in, would overlap this one.
        try? await Task.sleep(for: .milliseconds(20))
        switch mode {
        case .fail:
            return .init(status: 2, stderr: "error: could not decode raw\n")
        case .writeNothing:
            return .init(status: 0)
        case let .write(width, height):
            guard let at = arguments.firstIndex(of: "-o"), arguments.indices.contains(at + 1) else { return .init(status: 64, stderr: "no -o") }
            FakeCLI.jpeg(width: width, height: height, to: URL(fileURLWithPath: arguments[at + 1]))
            return .init(status: 0)
        }
    }

    static func jpeg(width: Int, height: Int, to url: URL) {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: 0.8, green: 0.3, blue: 0.1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
    }
}

final class CLIRenderEngineTests: XCTestCase {
    private var folder: URL!
    private var temporary: URL!
    private let fm = FileManager.default
    private let cliPath = "/fake/bin/lightcraft-cli"

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableCLIEngineTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        temporary = folder.appending(path: "tmp", directoryHint: .isDirectory)
        try fm.createDirectory(at: temporary, withIntermediateDirectories: true)
    }

    private func original(_ name: String = "IMG_0001.CR3") throws -> URL {
        let url = folder.appending(path: name)
        try Data("fake raw".utf8).write(to: url)
        return url
    }

    private func engine(_ cli: FakeCLI) -> CLIRenderEngine {
        CLIRenderEngine(cli: cliPath, runner: cli.runner, temporary: temporary)
    }

    private func listing(_ dir: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() }

    func testRenderRunsTheExportArgumentsIntoAHiddenTemporaryFileAndLeavesNothingBehind() async throws {
        let cli = FakeCLI()
        let raw = try original()
        let engine = engine(cli)
        let photo = try await engine.open(raw)
        let image = try await engine.render(RenderRequest(photo: photo, width: 300, height: 300, requestID: 42))

        let call = try XCTUnwrap(cli.calls.first)
        XCTAssertEqual(call.first, cliPath)
        let arguments = Array(call.dropFirst())
        let output = URL(fileURLWithPath: arguments[3])
        XCTAssertEqual(arguments, LightCraft.renderArguments(raw, to: output) + ["--size", "300"], "the export's own arguments, long edge of the box")
        XCTAssertEqual(output.deletingLastPathComponent().standardizedFileURL, temporary.standardizedFileURL)
        XCTAssertTrue(output.lastPathComponent.hasPrefix("."), "hidden")
        XCTAssertEqual(listing(temporary), [], "no temporary file left")

        XCTAssertEqual(image.requestID, 42)
        XCTAssertEqual(image.width, 300)
        XCTAssertEqual(image.height, 200, "600 by 400 fitted into 300 by 300")
        XCTAssertEqual(image.stride, image.width * 4)
        XCTAssertEqual(image.rgba.count, image.stride * image.height)
        XCTAssertEqual(image.rgba[3], 255, "opaque")
    }

    func testAFailedRenderThrowsItsFirstLineAndLeavesNothingBehind() async throws {
        let cli = FakeCLI()
        cli.mode = .fail
        let engine = engine(cli)
        let photo = try await engine.open(try original())
        do {
            _ = try await engine.render(RenderRequest(photo: photo, width: 100, height: 100, requestID: 1))
            XCTFail("a failed render returns no picture")
        } catch let error as RenderEngineError {
            XCTAssertEqual(error, .other("error: could not decode raw"))
        }
        XCTAssertEqual(listing(temporary), [])

        cli.mode = .writeNothing
        do {
            _ = try await engine.render(RenderRequest(photo: photo, width: 100, height: 100, requestID: 2))
            XCTFail("no file, no picture")
        } catch let error as RenderEngineError {
            XCTAssertEqual(error, .other("lightcraft-cli wrote no file"))
        }
    }

    func testAnUnreachableOriginalIsRefusedAndTheCLINeverRuns() async throws {
        let cli = FakeCLI()
        let engine = engine(cli)
        let gone = folder.appending(path: "RAW Workbench/IMG_0009.CR3")
        do {
            _ = try await engine.open(gone)
            XCTFail("a missing original is refused")
        } catch let error as RenderEngineError {
            XCTAssertEqual(error, .originalUnreachable(gone.path))
        }
        let link = folder.appending(path: "LINK.CR3")
        try fm.createSymbolicLink(at: link, withDestinationURL: try original())
        do {
            _ = try await engine.open(link)
            XCTFail("a link is not a plain file")
        } catch let error as RenderEngineError {
            XCTAssertEqual(error, .originalUnreachable(link.path))
        }
        do {
            _ = try await engine.open(folder)
            XCTFail("a folder is not a plain file")
        } catch let error as RenderEngineError {
            XCTAssertEqual(error, .originalUnreachable(folder.path))
        }
        // Opened, then its volume went away (moved here, as nothing is deleted in tests).
        let raw = try original("IMG_0002.CR3")
        let photo = try await engine.open(raw)
        try fm.moveItem(at: raw, to: folder.appending(path: "elsewhere.CR3"))
        do {
            _ = try await engine.render(RenderRequest(photo: photo, width: 100, height: 100, requestID: 3))
            XCTFail("never guesses")
        } catch let error as RenderEngineError {
            XCTAssertEqual(error, .originalUnreachable(raw.path))
        }
        do {
            try await engine.develop(raw, to: folder.appending(path: "developed/IMG_0002.jpg"))
            XCTFail("never guesses")
        } catch let error as RenderEngineError {
            XCTAssertEqual(error, .originalUnreachable(raw.path))
        }
        XCTAssertTrue(cli.calls.isEmpty)
    }

    func testSettingsAreTheSidecarsAndTheEngineNeverWritesOne() async throws {
        let cli = FakeCLI()
        let engine = engine(cli)
        let plain = try await engine.open(try original("IMG_0001.CR3"))
        let none = try await engine.settings(of: plain)
        XCTAssertEqual(none, FakeEngine.defaultSettings, "no sidecar")

        let edited = try original("IMG_0002.CR3")
        let settings = #"{"version":1,"process":8,"light":{"exposure":0.7}}"#
        try Data("""
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:lc="http://ns.lightcraft.app/lc/1.0/"><lc:settings>\(settings)</lc:settings></rdf:Description>
        </rdf:RDF></x:xmpmeta>
        """.utf8).write(to: edited.deletingPathExtension().appendingPathExtension("xmp"))
        let photo = try await engine.open(edited)
        let read = try await engine.settings(of: photo)
        XCTAssertEqual(read, settings)

        // S3a: setSettings is accepted (held in memory for renders), never written, and bad JSON is refused.
        try await engine.setSettings(settings, of: photo)
        do {
            try await engine.setSettings("not json", of: photo)
            XCTFail("bad settings")
        } catch let error as RenderEngineError {
            XCTAssertEqual(error, .badSettings("not json"))
        }
        do {
            _ = try await engine.settings(of: PhotoID("nobody"))
            XCTFail("an unknown photo")
        } catch let error as RenderEngineError {
            XCTAssertEqual(error, .unknownPhoto(PhotoID("nobody")))
        }
        XCTAssertTrue(cli.calls.isEmpty, "settings never run the CLI")
    }

    func testOnlyOneRenderIsInFlightAtATime() async throws {
        let cli = FakeCLI()
        let engine = engine(cli)
        let raw = try original()
        let photo = try await engine.open(raw)
        let target = folder.appending(path: "developed/one.jpg")
        try await withThrowingTaskGroup(of: Void.self) { group in
            for id in 1...4 {
                group.addTask { _ = try await engine.render(RenderRequest(photo: photo, width: 50, height: 50, requestID: UInt64(id))) }
            }
            group.addTask { try await engine.develop(raw, to: target) }
            try await group.waitForAll()
        }
        XCTAssertEqual(cli.calls.count, 5)
        XCTAssertEqual(cli.mostAtOnce, 1)
    }

    func testDevelopWritesASmallerJPEGAtTheTargetThroughAHiddenFileBesideIt() async throws {
        let cli = FakeCLI()
        cli.mode = .write(width: 1200, height: 800)
        let engine = engine(cli)
        let raw = try original()
        let target = folder.appending(path: "cache/developed/2026-11-19/IMG_0001.CR3-abc.jpg")
        try await engine.develop(raw, to: target, maxPixelSize: 600)

        let output = URL(fileURLWithPath: try XCTUnwrap(cli.calls.first)[4])
        XCTAssertEqual(output.deletingLastPathComponent().standardizedFileURL, target.deletingLastPathComponent().standardizedFileURL, "beside the target")
        XCTAssertTrue(output.lastPathComponent.hasPrefix("."))
        XCTAssertEqual(listing(target.deletingLastPathComponent()), [target.lastPathComponent], "only the target, no hidden file left")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(target as CFURL, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual((props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue, 600)
        XCTAssertEqual((props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, 400)

        cli.mode = .fail
        let other = folder.appending(path: "cache/developed/IMG_0001.CR3-def.jpg")
        do {
            try await engine.develop(raw, to: other)
            XCTFail("a failed render writes nothing")
        } catch {}
        XCTAssertFalse(listing(other.deletingLastPathComponent()).contains { $0.hasPrefix(".") || $0 == other.lastPathComponent })
    }
}
