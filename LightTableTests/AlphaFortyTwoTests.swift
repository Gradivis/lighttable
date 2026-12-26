//
//  AlphaFortyTwoTests.swift
//  LightTableTests
//
//  Alpha 42: Edit in LightCraft and Export to Finals on a photoshoot's checked originals. Every command goes to a
//  recording runner that executes nothing, so no app is opened, quit or touched; every folder is a fake one in a
//  temporary folder. One test runs the real lightcraft-cli on a generated image in the temporary folder (the CLI
//  only, never the app), and is skipped when the CLI is not installed.
//

import XCTest
import ImageIO
import UniformTypeIdentifiers

/// Records every command and answers from a script; never runs anything.
private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var commands: [[String]] = []
    var answer: (String, [String]) -> ConnectionTest.Output = { _, _ in ConnectionTest.Output(status: 0) }

    var runner: LightCraft.Runner {
        { [self] executable, arguments in
            let reply = lock.withLock { () -> (String, [String]) -> ConnectionTest.Output in
                commands.append([executable] + arguments)
                return answer
            }
            return reply(executable, arguments)
        }
    }
}

@MainActor
final class AlphaFortyTwoTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let settings = LightCraftSettings()

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha42-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        // The unique folder is removed with the run root at bundle end.
    }

    private func folder(_ path: String) throws -> URL {
        let url = root.appending(path: path, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func file(_ url: URL, _ text: String = "x") throws -> URL {
        try Data(text.utf8).write(to: url)
        return url
    }

    // MARK: Settings

    func testSettingsHaveTheDefaultsAndAreKeptInPlacesJSON() throws {
        let places = StoragePlaces(folder: root)
        XCTAssertEqual(places.lightCraft.app, "/Applications/LightCraft.app")
        XCTAssertEqual(places.lightCraft.cli, "/opt/homebrew/bin/lightcraft-cli")
        XCTAssertEqual(places.lightCraft.port, 7980)
        places.lightCraft.port = 7999
        places.lightCraft.cli = "/usr/local/bin/lightcraft-cli"
        let again = StoragePlaces(folder: root)
        XCTAssertEqual(again.lightCraft.port, 7999)
        XCTAssertEqual(again.lightCraft.cli, "/usr/local/bin/lightcraft-cli")
        XCTAssertEqual(again.lightCraft.app, "/Applications/LightCraft.app", "a field not saved keeps its default")
    }

    // MARK: The Edit in… menu

    func testTheMenuIsForCheckedOriginalsOfARealPhotoshootOnly() {
        XCTAssertFalse(EditIn.available(side: .originals, checked: 0, isExample: false))
        XCTAssertEqual(EditIn.help(side: .originals, checked: 0, isExample: false), "Check the originals to edit first")
        XCTAssertFalse(EditIn.available(side: .finals, checked: 3, isExample: false))
        XCTAssertEqual(EditIn.help(side: .finals, checked: 3, isExample: false), "Editing is for originals: switch to Originals")
        XCTAssertFalse(EditIn.available(side: .originals, checked: 2, isExample: true))
        XCTAssertTrue(EditIn.available(side: .originals, checked: 2, isExample: false))
        XCTAssertEqual(EditIn.help(side: .originals, checked: 2, isExample: false), "Edit the 2 checked originals, or export them to Finals")
        XCTAssertEqual(EditIn.help(side: .originals, checked: 1, isExample: false), "Edit the 1 checked original, or export it to Finals")
    }

    // MARK: Edit in LightCraft

    func testTheLibraryIsInThePhotoshootsOwnFolder() {
        let shoot = root.appending(path: "Wedding", directoryHint: .isDirectory)
        XCTAssertEqual(LightCraft.library(in: shoot), shoot.appending(path: "LightCraft Library", directoryHint: .isDirectory))
    }

    func testWithLightCraftClosedItTurnsOnXMPWritingThenOpensTheAppOnTheLibraryAndTheFiles() async throws {
        let dump = try folder("Photo Dump/Wedding")
        let a = try file(dump.appending(path: "IMG_0001.CR3")), b = try file(try folder("Photo Dump/Wedding/2026-11-15").appending(path: "IMG_0002.CR3"))
        let library = LightCraft.library(in: try folder("Finals/Wedding"))
        let recorder = Recorder()
        let problem = await LightCraft.edit([a, b], workingCopy: dump, library: library, settings: settings, running: false,
                                            runner: recorder.runner, exists: { _ in true })
        XCTAssertNil(problem)
        XCTAssertEqual(recorder.commands, [
            ["/opt/homebrew/bin/lightcraft-cli", "run", "--library", library.path, "library.xmpPreferences", "autoWrite=true", "naming=stem"],
            ["/usr/bin/open", "-a", "/Applications/LightCraft.app", "--args", "--library", library.path, "--no-demo", "--control", "7980", a.path, b.path],
        ])
    }

    func testWithLightCraftOpenOnThisLibraryItAddsTheFilesOverThePort() async throws {
        let dump = try folder("Photo Dump/Wedding")
        let a = try file(dump.appending(path: "IMG_0001.CR3"))
        let library = LightCraft.library(in: try folder("Finals/Wedding"))
        let recorder = Recorder()
        recorder.answer = { _, args in
            args.contains("library.info")
                ? ConnectionTest.Output(status: 0, stdout: #"{"command":"library.info","ok":true,"result":{"persistent":true,"path":"\#(library.path)/"},"ms":1}"# + "\n")
                : ConnectionTest.Output(status: 0)
        }
        let problem = await LightCraft.edit([a], workingCopy: dump, library: library, settings: settings, running: true,
                                            runner: recorder.runner, exists: { _ in true })
        XCTAssertNil(problem)
        XCTAssertEqual(recorder.commands, [
            ["/opt/homebrew/bin/lightcraft-cli", "run", "--connect", "127.0.0.1:7980", "library.info"],
            ["/opt/homebrew/bin/lightcraft-cli", "run", "--connect", "127.0.0.1:7980", "library.xmpPreferences", "autoWrite=true", "naming=stem",
             "library.import", "paths=[\"\(a.path)\"]", "mode=add"],
        ])
    }

    func testWithLightCraftOpenWithoutThePortItSaysQuitAndTryAgainAndOpensNothing() async throws {
        let dump = try folder("Photo Dump/Wedding")
        let a = try file(dump.appending(path: "IMG_0001.CR3"))
        let recorder = Recorder()
        recorder.answer = { _, _ in ConnectionTest.Output(status: 1, stderr: "connection refused") }
        let problem = await LightCraft.edit([a], workingCopy: dump, library: LightCraft.library(in: root), settings: settings, running: true,
                                            runner: recorder.runner, exists: { _ in true })
        XCTAssertEqual(problem, "LightCraft is open, but not in a way LightTable can reach. Quit LightCraft and try again.")
        XCTAssertEqual(recorder.commands.count, 1, "only the question, never a quit or an open")
    }

    func testWithLightCraftOpenOnAnotherLibraryItSaysSoAndAddsNothing() async throws {
        let dump = try folder("Photo Dump/Wedding")
        let a = try file(dump.appending(path: "IMG_0001.CR3"))
        let recorder = Recorder()
        recorder.answer = { _, _ in
            ConnectionTest.Output(status: 0, stdout: #"{"command":"library.info","ok":true,"result":{"persistent":true,"path":"/Users/x/Other/LightCraft Library"},"ms":1}"#)
        }
        let problem = await LightCraft.edit([a], workingCopy: dump, library: LightCraft.library(in: root), settings: settings, running: true,
                                            runner: recorder.runner, exists: { _ in true })
        XCTAssertEqual(problem, "LightCraft has another library open. Quit LightCraft and try again.")
        XCTAssertEqual(recorder.commands.count, 1)
    }

    func testEditRefusesFilesOutsideTheWorkingCopyAndMissingApps() async throws {
        let dump = try folder("Photo Dump/Wedding")
        let outside = try file(try folder("Elsewhere").appending(path: "IMG_9.CR3"))
        let recorder = Recorder()
        var problem = await LightCraft.edit([outside], workingCopy: dump, library: LightCraft.library(in: root), settings: settings, running: false,
                                            runner: recorder.runner, exists: { _ in true })
        XCTAssertEqual(problem, "IMG_9.CR3 is not in this photoshoot's RAW Workbench folder, so nothing was opened.")
        problem = await LightCraft.edit([], workingCopy: dump, library: LightCraft.library(in: root), settings: settings, running: false,
                                        runner: recorder.runner, exists: { _ in true })
        XCTAssertEqual(problem, "None of the checked originals is in the RAW Workbench now, so nothing was opened.", "only missing picks checked")
        let a = try file(dump.appending(path: "IMG_0001.CR3"))
        problem = await LightCraft.edit([a], workingCopy: dump, library: LightCraft.library(in: root), settings: settings, running: false,
                                        runner: recorder.runner, exists: { $0 != "/Applications/LightCraft.app" })
        XCTAssertEqual(problem, "LightCraft isn't at /Applications/LightCraft.app. Set where it is in Settings › Photoshoots.")
        problem = await LightCraft.edit([a], workingCopy: dump, library: LightCraft.library(in: root), settings: settings, running: false,
                                        runner: recorder.runner, exists: { $0 != "/opt/homebrew/bin/lightcraft-cli" })
        XCTAssertEqual(problem, "lightcraft-cli isn't at /opt/homebrew/bin/lightcraft-cli. Set where it is in Settings › Photoshoots.")
        XCTAssertEqual(recorder.commands, [])
    }

    // MARK: Export to Finals

    /// Alpha 44: the sidecar is never passed with --settings (that reads only Adobe `crs:` settings); LightCraft's render
    /// reads `<stem>.xmp` beside the original itself, so the arguments are the same with or without one.
    /// Alpha 45: the highest quality, no sharpening added, metadata kept.
    func testTheRenderIsFullSizeSRGBHighestQualityWithOrWithoutASidecar() throws {
        let dump = try folder("Photo Dump/Wedding")
        let raw = try file(dump.appending(path: "IMG_0001.CR3"))
        let out = root.appending(path: "Finals/IMG_0001.jpg")
        let plain = ["render", raw.path, "-o", out.path, "--quality", "100", "--opt", "colorSpace=srgb", "--opt", "bitDepth=8",
                     "--opt", "sharpen=none", "--opt", "metadata=all"]
        XCTAssertEqual(LightCraft.renderArguments(raw, to: out), plain)
        _ = try file(dump.appending(path: "IMG_0001.xmp"), LightCraftSidecarFixture.edited)
        XCTAssertEqual(LightCraft.renderArguments(raw, to: out), plain)
        XCTAssertFalse(LightCraft.renderArguments(raw, to: out).contains("--size"), "full size")
    }

    /// A fake CLI that writes the -o file it is given, as the real one would.
    private func writingRecorder(_ text: String = "new") -> Recorder {
        let recorder = Recorder()
        recorder.answer = { _, args in
            if let at = args.firstIndex(of: "-o") { try? Data(text.utf8).write(to: URL(fileURLWithPath: args[at + 1])) }
            return ConnectionTest.Output(status: 0)
        }
        return recorder
    }

    func testExportWritesStemNamedJPEGsIntoFinalsOnlyAndNumbersOnReExport() async throws {
        let dump = try folder("Photo Dump/Wedding")
        let finals = try folder("Finals/Wedding/Finals")
        let a = try file(dump.appending(path: "IMG_0001.CR3")), b = try file(try folder("Photo Dump/Wedding/d2").appending(path: "IMG_0002.CR3"))
        _ = try file(dump.appending(path: "IMG_0001.xmp"), LightCraftSidecarFixture.edited)
        _ = try file(finals.appending(path: "IMG_0001.jpg"), "old")
        let dumpBefore = try fm.subpathsOfDirectory(atPath: dump.path).sorted()
        let recorder = writingRecorder()
        let export = FinalsExport()
        await export.run([a, b], finals: finals, settings: settings, runner: recorder.runner, exists: { _ in true })
        XCTAssertEqual(export.summary, "Exported 2, 1 noted")
        XCTAssertEqual(try String(contentsOf: finals.appending(path: "IMG_0001.jpg"), encoding: .utf8), "old", "never overwritten on re-export")
        XCTAssertEqual(try String(contentsOf: finals.appending(path: "IMG_0001-2.jpg"), encoding: .utf8), "new")
        XCTAssertEqual(try String(contentsOf: finals.appending(path: "IMG_0002.jpg"), encoding: .utf8), "new")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path).sorted(), ["IMG_0001-2.jpg", "IMG_0001.jpg", "IMG_0002.jpg"],
                       "no temporary file and no .xmp in Finals")
        XCTAssertEqual(try fm.subpathsOfDirectory(atPath: dump.path).sorted(), dumpBefore, "nothing written beside the originals")
        XCTAssertEqual(recorder.commands.count, 2)
        XCTAssertFalse(recorder.commands.contains { $0.contains("--settings") }, "alpha 44: LightCraft reads the sidecar beside the original itself")
        XCTAssertTrue(recorder.commands.allSatisfy { cmd in
            let out = URL(fileURLWithPath: cmd[cmd.firstIndex(of: "-o")! + 1])
            return out.deletingLastPathComponent() == finals && out.lastPathComponent.hasPrefix(".")
        }, "each render writes a hidden file in Finals, moved over the final once it is complete")
    }

    func testWithNoFinalsFolderNothingIsWritten() async throws {
        let dump = try folder("Photo Dump/Wedding")
        let a = try file(dump.appending(path: "IMG_0001.CR3"))
        let recorder = writingRecorder()
        let export = FinalsExport()
        await export.run([a], finals: root.appending(path: "Finals/Wedding/Finals"), settings: settings, runner: recorder.runner, exists: { _ in true })
        XCTAssertEqual(export.summary, "The Finals folder isn't there: \(root.path)/Finals/Wedding/Finals. Nothing was exported.")
        XCTAssertEqual(recorder.commands, [])
        XCTAssertFalse(fm.fileExists(atPath: root.appending(path: "Finals").path))
    }

    func testAFinalThatLeadsOutsideFinalsOrTwoOriginalsWithOneNameAreRefused() async throws {
        let dump = try folder("Photo Dump/Wedding")
        let finals = try folder("Finals/Wedding/Finals")
        let elsewhere = try folder("Elsewhere")
        try fm.createSymbolicLink(at: finals.appending(path: "IMG_0001.jpg"), withDestinationURL: elsewhere.appending(path: "IMG_0001.jpg"))
        let a = try file(dump.appending(path: "IMG_0001.CR3"))
        let b = try file(dump.appending(path: "IMG_0002.CR3")), c = try file(dump.appending(path: "IMG_0002.DNG"))
        XCTAssertNil(LightCraft.exportTarget(a, finals: finals), "a link out of Finals is never written through")
        XCTAssertEqual(LightCraft.exportTarget(b, finals: finals), finals.appending(path: "IMG_0002.jpg"))
        let recorder = writingRecorder()
        let export = FinalsExport()
        await export.run([a, b, c], finals: finals, settings: settings, runner: recorder.runner, exists: { _ in true })
        XCTAssertEqual(export.summary, "Exported 1, 2 failed")
        XCTAssertEqual(export.failures, [
            .init(name: "IMG_0001.CR3", reason: "its final would be written outside the Finals folder"),
            .init(name: "IMG_0002.DNG", reason: "another checked original is also exported as IMG_0002.jpg"),
        ])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: elsewhere.path), [], "nothing written through the link")
    }

    func testAFailedRenderLeavesTheOldFinalAndSaysWhy() async throws {
        let dump = try folder("Photo Dump/Wedding")
        let finals = try folder("Finals/Wedding/Finals")
        let a = try file(dump.appending(path: "IMG_0001.CR3"))
        _ = try file(finals.appending(path: "IMG_0001.jpg"), "old")
        let recorder = Recorder()
        recorder.answer = { _, args in
            if let at = args.firstIndex(of: "-o") { try? Data("half".utf8).write(to: URL(fileURLWithPath: args[at + 1])) }
            return ConnectionTest.Output(status: 1, stderr: "lightcraft-cli: unsupported raw\n")
        }
        let export = FinalsExport()
        await export.run([a], finals: finals, settings: settings, runner: recorder.runner, exists: { _ in true })
        XCTAssertEqual(export.summary, "Exported 0, 1 failed")
        XCTAssertEqual(export.failures, [.init(name: "IMG_0001.CR3", reason: "lightcraft-cli: unsupported raw")])
        XCTAssertEqual(try String(contentsOf: finals.appending(path: "IMG_0001.jpg"), encoding: .utf8), "old")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path), ["IMG_0001.jpg"], "the half-written file is gone")
    }

    func testStopEndsTheRunAfterTheFileInHand() async throws {
        let dump = try folder("Photo Dump/Wedding")
        let finals = try folder("Finals/Wedding/Finals")
        let files = try (1...4).map { try file(dump.appending(path: "IMG_000\($0).CR3")) }
        let export = FinalsExport()
        let recorder = Recorder()
        recorder.answer = { _, args in
            if let at = args.firstIndex(of: "-o") { try? Data("new".utf8).write(to: URL(fileURLWithPath: args[at + 1])) }
            if args.contains(files[1].path) { Task { @MainActor in export.stop() } ; Thread.sleep(forTimeInterval: 0.2) }
            return ConnectionTest.Output(status: 0)
        }
        await export.run(files, finals: finals, settings: settings, runner: recorder.runner, exists: { _ in true })
        XCTAssertEqual(recorder.commands.count, 2, "one process at a time, none after Stop")
        XCTAssertEqual(export.done, 2)
        XCTAssertEqual(export.summary, "Stopped. Exported 2, 2 not started")
        XCTAssertFalse(export.running)
    }

    func testExportNeedsTheCLI() async throws {
        let dump = try folder("Photo Dump/Wedding")
        let finals = try folder("Finals/Wedding/Finals")
        let a = try file(dump.appending(path: "IMG_0001.CR3"))
        let recorder = writingRecorder()
        let export = FinalsExport()
        await export.run([a], finals: finals, settings: settings, runner: recorder.runner, exists: { _ in false })
        XCTAssertEqual(export.summary, "lightcraft-cli isn't at /opt/homebrew/bin/lightcraft-cli. Set where it is in Settings › Photoshoots.")
        XCTAssertEqual(recorder.commands, [])
    }

    // MARK: The real CLI, headless, on a generated image

    func testTheRealCLIRendersAGeneratedImageToAnSRGB8BitJPEGOfTheSameSize() async throws {
        let cli = LightCraftSettings().cli
        try XCTSkipUnless(fm.isExecutableFile(atPath: cli), "lightcraft-cli is not installed")
        let dump = try folder("Photo Dump/Generated")
        let finals = try folder("Finals/Generated/Finals")
        let original = dump.appending(path: "GEN_0001.jpg")
        try generateJPEG(at: original, width: 320, height: 200)
        let export = FinalsExport()
        await export.run([original], finals: finals, settings: LightCraftSettings(), runner: LightCraft.process, exists: { fm.fileExists(atPath: $0) })
        XCTAssertEqual(export.summary, "Exported 1", "\(export.failures)")
        let out = finals.appending(path: "GEN_0001.jpg")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(out as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.jpeg.identifier)
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, 320)
        XCTAssertEqual(props[kCGImagePropertyPixelHeight] as? Int, 200)
        XCTAssertEqual(props[kCGImagePropertyDepth] as? Int, 8)
        XCTAssertEqual(props[kCGImagePropertyProfileName] as? String, "sRGB", "an sRGB profile, though the original was Display P3")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path), ["GEN_0001.jpg"])
    }

    private func generateJPEG(at url: URL, width: Int, height: Int) throws {
        let space = CGColorSpace(name: CGColorSpace.displayP3)!
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let gradient = CGGradient(colorsSpace: space, colors: [CGColor(red: 0.9, green: 0.4, blue: 0.2, alpha: 1), CGColor(red: 0.1, green: 0.3, blue: 0.8, alpha: 1)] as CFArray, locations: nil)!
        ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    // MARK: The navigation map

    func testTheEditInMenuIsOnThePhotoshootAndStays() {
        XCTAssertEqual(NavigationMap.edges(from: .photoshoot).first { $0.input == .editInMenu }?.outcome, .stays)
        XCTAssertTrue(NavigationMap.Input.editInMenu.opensMenu, "the check sees it and never opens it")
    }
}
