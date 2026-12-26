//
//  AlphaFortyFourTests.swift
//  LightTableTests
//
//  Alpha 44: Export to Finals renders a photo with LightCraft's own edits. Its sidecar holds them in `lc:settings`
//  (JSON), which `render --settings` cannot read; LightCraft's render reads the sidecar beside the original itself.
//  A sidecar that is there but can't be read fails that photo with the reason and never exports it unedited. The
//  sidecar is the real one LightCraft wrote (LightCraftSidecarFixture); every image is generated in a temporary folder.
//  Two tests run the real lightcraft-cli (never the app) and are skipped when it is not installed.
//

import XCTest
import ImageIO
import UniformTypeIdentifiers

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var commands: [[String]] = []

    /// Writes the -o file it is given, as the real CLI would; runs nothing.
    var runner: LightCraft.Runner {
        { [self] executable, arguments in
            lock.withLock { commands.append([executable] + arguments) }
            if let at = arguments.firstIndex(of: "-o") { try? Data("new".utf8).write(to: URL(fileURLWithPath: arguments[at + 1])) }
            return ConnectionTest.Output(status: 0)
        }
    }
}

@MainActor
final class AlphaFortyFourTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha44-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        guard let root else { return }
        try? fm.removeItem(at: root)
    }

    private func folder(_ path: String) throws -> URL {
        let url = root.appending(path: path, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    private func file(_ url: URL, _ text: String = "x") throws -> URL {
        try Data(text.utf8).write(to: url)
        return url
    }

    private func xmp(_ body: String) -> String {
        """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
        <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:lc="http://ns.lightcraft.app/lc/1.0/" \
        xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" \(body)</rdf:Description></rdf:RDF></x:xmpmeta>
        """
    }

    // MARK: Where the sidecar is

    func testTheSidecarIsFoundWhereLightCraftLooksForIt() throws {
        let dump = try folder("Photo Dump/Wedding")
        let raw = try file(dump.appending(path: "IMG_0001.CR3"))
        XCTAssertNil(LightCraft.sidecar(of: raw), "no sidecar")
        let full = try file(dump.appending(path: "IMG_0001.CR3.xmp"), LightCraftSidecarFixture.edited)
        XCTAssertEqual(LightCraft.sidecar(of: raw), full, "LightCraft also reads <name>.xmp when there is no <stem>.xmp")
        let stem = try file(dump.appending(path: "IMG_0001.xmp"), LightCraftSidecarFixture.edited)
        XCTAssertEqual(LightCraft.sidecar(of: raw), stem, "<stem>.xmp first, as LightCraft's stem naming reads it")
    }

    // MARK: Whether it can be read

    func testLightCraftsOwnSidecarCanBeRead() throws {
        let sidecar = try file(root.appending(path: "IMG_0003.xmp"), LightCraftSidecarFixture.edited)
        XCTAssertNil(LightCraft.sidecarProblem(sidecar))
    }

    func testAnAdobeSidecarCanBeRead() throws {
        XCTAssertNil(LightCraft.sidecarProblem(try file(root.appending(path: "a.xmp"), xmp(#"crs:Exposure2012="+0.50">"#))), "as an attribute")
        XCTAssertNil(LightCraft.sidecarProblem(try file(root.appending(path: "b.xmp"), xmp(#"><crs:Contrast2012>+20</crs:Contrast2012>"#))), "as an element")
    }

    func testASidecarThatCannotBeReadSaysWhy() throws {
        XCTAssertEqual(LightCraft.sidecarProblem(try file(root.appending(path: "a.xmp"), "not xmp at all")), "it isn't valid XMP")
        XCTAssertEqual(LightCraft.sidecarProblem(try file(root.appending(path: "b.xmp"), xmp("><lc:settings>{\"light\": </lc:settings>"))),
                       "its LightCraft settings aren't valid")
        // Alpha 45: still reported, but no longer a failure: such a photo is exported unedited with a note.
        XCTAssertEqual(LightCraft.sidecarProblem(try file(root.appending(path: "c.xmp"), xmp("><xmp:Rating>3</xmp:Rating>"))),
                       LightCraft.noDevelopSettings)
        XCTAssertEqual(LightCraft.sidecarProblem(try file(root.appending(path: "d.xmp"), xmp(#"crs:Version="15.0" crs:ProcessVersion="11.0">"#))),
                       "it holds no develop settings", "only bookkeeping, as LightCraft's own reading skips")
        XCTAssertEqual(LightCraft.sidecarProblem(try file(root.appending(path: "e.xmp"), xmp(#"crs:AlreadyApplied="True" crs:Exposure2012="+1">"#))),
                       "it holds no develop settings", "settings already in the pixels")
        let locked = try file(root.appending(path: "f.xmp"), LightCraftSidecarFixture.edited)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path) }
        XCTAssertEqual(LightCraft.sidecarProblem(locked), "it can't be opened")
    }

    // MARK: Export

    func testAnUnreadableSidecarFailsThatPhotoAndNeverExportsItUnedited() async throws {
        let dump = try folder("Photo Dump/Wedding")
        let finals = try folder("Finals/Wedding/Finals")
        let a = try file(dump.appending(path: "IMG_0001.JPG")), b = try file(dump.appending(path: "IMG_0002.JPG"))
        try file(dump.appending(path: "IMG_0001.xmp"), "not xmp at all")
        try file(finals.appending(path: "IMG_0001.jpg"), "old")
        let recorder = Recorder()
        let export = FinalsExport()
        await export.run([a, b], finals: finals, settings: LightCraftSettings(), runner: recorder.runner, exists: { _ in true })
        XCTAssertEqual(export.summary, "Exported 1, 1 failed")
        XCTAssertEqual(export.failures, [FinalsExport.Failure(
            name: "IMG_0001.JPG",
            reason: "its edits in IMG_0001.xmp can't be read (it isn't valid XMP), so it was not exported rather than exported without them")])
        XCTAssertEqual(recorder.commands.count, 1, "nothing is run for the photo with the unreadable sidecar")
        XCTAssertEqual(recorder.commands.first?[1...2], ["render", b.path])
        XCTAssertEqual(try String(contentsOf: finals.appending(path: "IMG_0001.jpg"), encoding: .utf8), "old", "its earlier final is kept")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path).sorted(), ["IMG_0001.jpg", "IMG_0002.jpg"])
    }

    // MARK: The real CLI, headless, on a generated image with LightCraft's real sidecar

    func testTheRealCLIRendersLightCraftsOwnEditsAndAnUneditedPhotoAsBefore() async throws {
        let cli = LightCraftSettings().cli
        try XCTSkipUnless(fm.isExecutableFile(atPath: cli), "lightcraft-cli is not installed")
        let plainDump = try folder("Photo Dump/Plain"), editedDump = try folder("Photo Dump/Edited")
        let plainFinals = try folder("Finals/Plain"), editedFinals = try folder("Finals/Edited")
        let plain = plainDump.appending(path: "IMG_0003.JPG"), edited = editedDump.appending(path: "IMG_0003.JPG")
        try generateJPEG(at: plain, width: 320, height: 240)
        try fm.copyItem(at: plain, to: edited)
        let sidecar = try file(editedDump.appending(path: "IMG_0003.xmp"), LightCraftSidecarFixture.edited)
        let sidecarBefore = try Data(contentsOf: sidecar)

        let export = FinalsExport()
        let real = { (path: String) in FileManager.default.fileExists(atPath: path) }
        await export.run([plain], finals: plainFinals, settings: LightCraftSettings(), runner: LightCraft.process, exists: real)
        XCTAssertEqual(export.summary, "Exported 1", "unedited: \(export.failures)")
        await export.run([edited], finals: editedFinals, settings: LightCraftSettings(), runner: LightCraft.process, exists: real)
        XCTAssertEqual(export.summary, "Exported 1", "edited: \(export.failures)")

        let a = try pixels(plainFinals.appending(path: "IMG_0003.jpg")), b = try pixels(editedFinals.appending(path: "IMG_0003.jpg"))
        XCTAssertEqual(a.count, b.count, "same size")
        let difference = zip(a, b).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(max(a.count, 1))
        XCTAssertGreaterThan(difference, 4, "the edit is applied: mean difference \(difference) of 255 per channel")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: editedFinals.path), ["IMG_0003.jpg"], "no .xmp copied into Finals")
        XCTAssertEqual(try Data(contentsOf: sidecar), sidecarBefore, "the sidecar is left as it was")
    }

    func testTheRealCLIWithAnUnreadableSidecarExportsNothing() async throws {
        let cli = LightCraftSettings().cli
        try XCTSkipUnless(fm.isExecutableFile(atPath: cli), "lightcraft-cli is not installed")
        let dump = try folder("Photo Dump/Broken"), finals = try folder("Finals/Broken")
        let original = dump.appending(path: "IMG_0003.JPG")
        try generateJPEG(at: original, width: 64, height: 48)
        try file(dump.appending(path: "IMG_0003.xmp"), "not xmp at all")
        let export = FinalsExport()
        await export.run([original], finals: finals, settings: LightCraftSettings(), runner: LightCraft.process,
                         exists: { FileManager.default.fileExists(atPath: $0) })
        XCTAssertEqual(export.summary, "Exported 0, 1 failed", "LightCraft alone would have exported it unedited")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path), [])
    }

    private func generateJPEG(at url: URL, width: Int, height: Int) throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let gradient = CGGradient(colorsSpace: space, colors: [CGColor(red: 0.9, green: 0.6, blue: 0.3, alpha: 1), CGColor(red: 0.2, green: 0.4, blue: 0.7, alpha: 1)] as CFArray, locations: nil)!
        ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    /// The decoded image as 8-bit sRGB RGBA bytes.
    private func pixels(_ url: URL) throws -> [UInt8] {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let ctx = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                              bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }
}
