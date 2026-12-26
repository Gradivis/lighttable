//
//  AlphaFortyFiveTests.swift
//  LightTableTests
//
//  Alpha 45: RAW through the whole flow, notes where nothing is at risk, a photoshoot linked to a Lightroom catalog,
//  and finals at the highest quality. Commands go to a recording runner unless a test says it runs the real
//  lightcraft-cli (never the app). Every folder is a fake one in a temporary folder and every image is generated, except
//  the tests that need a real camera raw file: they use a copy of the one approved sample (LT_RAW_SAMPLE, or
//  ~/LightTable-samples/lt-raw-sample/5DM39758.CR2) made in the temporary folder, and are skipped when it is not there. The
//  sample is never committed. The plugin's Lua runs with the stock `lua` (never Lightroom).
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

    var rendered: [String] { commands.compactMap { $0.count > 2 && $0[1] == "render" ? URL(fileURLWithPath: $0[2]).lastPathComponent : nil } }
}

@MainActor
final class AlphaFortyFiveTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    private var plugin: URL { repo.appending(path: "tools/lightroom/LightTable.lrdevplugin", directoryHint: .isDirectory) }

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha45-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        guard let root else { return }
        // Read-only copies (0444) need their folder writable to be removed; the test's own folder only.
        if let walk = fm.enumerator(at: root, includingPropertiesForKeys: nil) {
            for case let url as URL in walk { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
        }
        try? fm.removeItem(at: root)
    }

    private func folder(_ path: String) throws -> URL {
        let url = root.appending(path: path, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    private func file(_ url: URL, _ text: String = "x") throws -> URL {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    /// A copy of the one approved real CR2 in this test's folder, or a skip saying how to provide it.
    private func rawSample(named name: String, in folder: URL) throws -> URL {
        let candidates = [ProcessInfo.processInfo.environment["LT_RAW_SAMPLE"],
                          URL(fileURLWithPath: TestSamples.folder + "/lt-raw-sample/5DM39758.CR2").path].compactMap { $0 }
        guard let sample = candidates.first(where: { fm.isReadableFile(atPath: $0) }) else {
            throw XCTSkip("No real RAW sample: set LT_RAW_SAMPLE to a camera raw file (never committed) to run this test")
        }
        let copy = folder.appending(path: name)
        try fm.copyItem(at: URL(fileURLWithPath: sample), to: copy)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: copy.path)
        return copy
    }

    private let metadataOnly = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
        <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/"><xmp:Rating>3</xmp:Rating></rdf:Description></rdf:RDF></x:xmpmeta>
        """

    // MARK: 1. A sidecar with no edits exports unedited, with a note

    func testASidecarWithNoEditsExportsTheOriginalUneditedWithANote() async throws {
        let dump = try folder("Photo Dump/Wedding"), finals = try folder("Finals/Wedding/Finals")
        let a = try file(dump.appending(path: "IMG_0001.JPG"))
        try file(dump.appending(path: "IMG_0001.xmp"), metadataOnly)
        let recorder = Recorder()
        let export = FinalsExport()
        await export.run([a], finals: finals, settings: LightCraftSettings(), runner: recorder.runner, exists: { _ in true })
        XCTAssertEqual(export.summary, "Exported 1, 1 noted")
        XCTAssertEqual(export.notes, ["IMG_0001.JPG: no edits in IMG_0001.xmp, exported unedited"])
        XCTAssertEqual(export.failures, [])
        XCTAssertEqual(recorder.rendered, ["IMG_0001.JPG"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path), ["IMG_0001.jpg"])
    }

    func testOnlyAnUnreadableSidecarStillFails() async throws {
        let dump = try folder("Photo Dump/Wedding"), finals = try folder("Finals/Wedding/Finals")
        let a = try file(dump.appending(path: "IMG_0001.JPG")), b = try file(dump.appending(path: "IMG_0002.JPG"))
        try file(dump.appending(path: "IMG_0001.xmp"), "not xmp at all")
        let export = FinalsExport()
        await export.run([a, b], finals: finals, settings: LightCraftSettings(), runner: Recorder().runner, exists: { _ in true })
        XCTAssertEqual(export.summary, "Exported 1, 1 failed", "no zero counts")
        XCTAssertEqual(export.notes, [])
    }

    func testTheSummaryNamesOnlyWhatHappened() {
        XCTAssertEqual(FinalsExport.counts(exported: 3, noted: 0, failed: 0), "Exported 3")
        XCTAssertEqual(FinalsExport.counts(exported: 2, noted: 1, failed: 0), "Exported 2, 1 noted")
        XCTAssertEqual(FinalsExport.counts(exported: 0, noted: 1, failed: 2), "Exported 0, 1 noted, 2 failed")
    }

    // MARK: 2. RAW wins on a same-stem pair

    func testRawExtensionsAreKnownInAnyCase() {
        for ext in ["cr2", "CR3", "crw", "NEF", "nrw", "arw", "srf", "sr2", "RAF", "orf", "rw2", "pef", "DNG"] {
            XCTAssertTrue(LightCraft.isRaw(URL(fileURLWithPath: "/x/IMG_1.\(ext)")), ext)
        }
        for ext in ["jpg", "JPEG", "heic", "tif", "png", "xmp"] {
            XCTAssertFalse(LightCraft.isRaw(URL(fileURLWithPath: "/x/IMG_1.\(ext)")), ext)
        }
    }

    func testTheRawMakesTheFinalAndItsCameraJPEGIsSkippedWithANote() async throws {
        let dump = try folder("Photo Dump/Wedding/2026-11-14"), finals = try folder("Finals/Wedding/Finals")
        let jpeg = try file(dump.appending(path: "IMG_1.JPG")), raw = try file(dump.appending(path: "IMG_1.CR2"))
        let other = try file(dump.appending(path: "IMG_2.JPG"))
        let recorder = Recorder()
        let export = FinalsExport()
        // The JPEG first: the RAW still wins, whatever the order.
        await export.run([jpeg, raw, other], finals: finals, settings: LightCraftSettings(), runner: recorder.runner, exists: { _ in true })
        XCTAssertEqual(export.summary, "Exported 2, 1 noted")
        XCTAssertEqual(export.notes, ["IMG_1.JPG skipped: IMG_1.CR2 makes the final"])
        XCTAssertEqual(export.failures, [])
        XCTAssertEqual(recorder.rendered, ["IMG_1.CR2", "IMG_2.JPG"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path).sorted(), ["IMG_1.jpg", "IMG_2.jpg"])
    }

    func testTwoRawsOrTwoNonRawsWithOneStemAreStillRefused() async throws {
        let dump = try folder("Photo Dump/Wedding"), finals = try folder("Finals/Wedding/Finals")
        let cr2 = try file(dump.appending(path: "IMG_1.CR2")), dng = try file(dump.appending(path: "IMG_1.DNG"))
        let jpg = try file(dump.appending(path: "IMG_2.JPG")), png = try file(dump.appending(path: "IMG_2.PNG"))
        let export = FinalsExport()
        await export.run([cr2, dng, jpg, png], finals: finals, settings: LightCraftSettings(), runner: Recorder().runner, exists: { _ in true })
        XCTAssertEqual(export.summary, "Exported 2, 2 failed")
        XCTAssertEqual(export.failures, [.init(name: "IMG_1.DNG", reason: "another checked original is also exported as IMG_1.jpg"),
                                         .init(name: "IMG_2.PNG", reason: "another checked original is also exported as IMG_2.jpg")])
    }

    func testARawAndAJPEGInDifferentCaptureFoldersAreNotAPair() async throws {
        let dump = try folder("Photo Dump/Wedding"), finals = try folder("Finals/Wedding/Finals")
        let raw = try file(dump.appending(path: "2026-11-14/IMG_1.CR2")), jpeg = try file(dump.appending(path: "2026-11-15/IMG_1.JPG"))
        let export = FinalsExport()
        await export.run([raw, jpeg], finals: finals, settings: LightCraftSettings(), runner: Recorder().runner, exists: { _ in true })
        XCTAssertEqual(export.summary, "Exported 1, 1 failed", "different photos, one name: still refused")
        XCTAssertEqual(export.notes, [])
    }

    // MARK: 5. Highest quality, from the original, full size

    func testTheRenderIsTheOriginalAtFullSizeAndTheHighestQuality() {
        XCTAssertEqual(LightCraft.jpegQuality, 100, "LightCraft's highest JPEG quality (its CLI takes 1..100)")
        let raw = URL(fileURLWithPath: "/dump/IMG_1.CR2"), out = URL(fileURLWithPath: "/finals/.IMG_1-lighttable-1.jpg")
        XCTAssertEqual(LightCraft.renderArguments(raw, to: out),
                       ["render", "/dump/IMG_1.CR2", "-o", out.path, "--quality", "100", "--opt", "colorSpace=srgb", "--opt", "bitDepth=8",
                        "--opt", "sharpen=none", "--opt", "metadata=all"])
    }

    // MARK: 3. RAW through the whole flow

    func testEveryCommonRawIsAnImageToLightTable() {
        for ext in LightCraft.rawExtensions {
            XCTAssertTrue(Originals.isImage(URL(fileURLWithPath: "/card/IMG_0001.\(ext.uppercased())")), ext)
        }
    }

    func testARealCR2IsAddedFromACardWithItsCaptureDateNumberAndPreview() throws {
        let card = try folder("Fake Card/DCIM/100CANON")
        let raw = try rawSample(named: "5DM39758.CR2", in: card)
        let facts = CaptureFacts.read(raw)
        let day = try XCTUnwrap(facts.day, "EXIF DateTimeOriginal read from the CR2")
        let shootFolder = try folder("Finals/Neon"), dump = try folder("Photo Dump/Neon")
        let record = PhotoshootRecord(id: "test-id", name: "Neon", kind: .portfolio, persona: "p", client: nil, created: .now,
                                      finalsPath: shootFolder.appending(path: "Finals").path, photoDumpPath: dump.path, backups: [], galleries: [])
        let result = Ingest.run(Ingest.candidates(in: try folder("Fake Card")), from: root.appending(path: "Fake Card"),
                                into: Photoshoot(folder: shootFolder, record: record))
        XCTAssertEqual(result.copied, ["\(day)/5DM39758.CR2"], "\(result.failed)")
        // Alpha 50: the copy makes no previews; one is made afterwards, from the verified copy.
        XCTAssertNotNil(PreviewCache.make(.originals, key: "\(day)/5DM39758.CR2", source: dump.appending(path: "\(day)/5DM39758.CR2"),
                                          shoot: Photoshoot(folder: shootFolder, record: record)))
        let entry = try XCTUnwrap(OriginalsIndex.read(in: shootFolder)["\(day)/5DM39758.CR2"])
        XCTAssertEqual(entry.fileNumber, 9758)
        XCTAssertNotNil(entry.captured)
        let copy = dump.appending(path: "\(day)/5DM39758.CR2")
        XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: raw), "the verified copy is the card's file")
        let preview = try XCTUnwrap(PreviewCache.cached(.originals, entry.path, file: copy, shoot: Photoshoot(folder: shootFolder, record: record), index: [:]),
                                    "alpha 49: in the cache")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(preview as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.webP.identifier)
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(max(image.width, image.height), Previews.pixelSize)
        // Picks key a raw by its path like any other original.
        XCTAssertEqual(Originals.key(copy, in: dump), "\(day)/5DM39758.CR2")
    }

    func testTheSystemDecodesARealCR2ItselfNotOnlyItsEmbeddedJPEG() throws {
        let raw = try rawSample(named: "IMG_1.CR2", in: root)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(raw as CFURL, nil))
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: Previews.pixelSize]
        let full = try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary), "ImageIO develops the CR2")
        XCTAssertEqual(max(full.width, full.height), Previews.pixelSize)
    }

    func testEditInLightroomSendsARawAndItsCatalog() async throws {
        let shootFolder = try folder("Finals/Neon"), dump = try folder("Photo Dump/Neon")
        let raw = try file(dump.appending(path: "2026-11-14/IMG_1.CR2"))
        let pointer = root.appending(path: "Application Support/LightTable/lightroom-handoff.txt")
        let record = Lightroom.Photoshoot(name: "Neon", id: "ID", finals: shootFolder.path, folder: shootFolder,
                                          catalog: "/Users/me/Pictures/Lightroom/Neon.lrcat")
        let outcome = await Lightroom.send([raw], workingCopy: dump, photoshoot: record, pointer: pointer, app: "Adobe Lightroom Classic",
                                           runner: Recorder().runner, exists: { _ in true })
        XCTAssertEqual(outcome, .sent("Sent 1 file to Lightroom Classic. In Lightroom: Library › Plug-in Extras › Add LightTable selection."))
        XCTAssertEqual(try String(contentsOf: pointer, encoding: .utf8), """
            version=2
            photoshoot=Neon
            id=ID
            collection=Neon (LightTable)
            finals=\(shootFolder.path)
            catalog=/Users/me/Pictures/Lightroom/Neon.lrcat
            catalogNFD=/Users/me/Pictures/Lightroom/Neon.lrcat
            file=\(raw.path)

            """)
    }

    // MARK: The real CLI on a real CR2 (headless, a copy in the temporary folder)

    func testTheRealCLIMakesAFullSizeFinalFromARealCR2AndSkipsItsJPEG() async throws {
        let cli = LightCraftSettings().cli
        try XCTSkipUnless(fm.isExecutableFile(atPath: cli), "lightcraft-cli is not installed")
        let dump = try folder("Photo Dump/Neon/2026-11-14"), finals = try folder("Finals/Neon/Finals")
        let raw = try rawSample(named: "IMG_1.CR2", in: dump)
        let jpeg = dump.appending(path: "IMG_1.JPG")
        try generateJPEG(at: jpeg, width: 320, height: 240)
        let export = FinalsExport()
        let real = { (path: String) in FileManager.default.fileExists(atPath: path) }
        await export.run([jpeg, raw], finals: finals, settings: LightCraftSettings(), runner: LightCraft.process, exists: real)
        XCTAssertEqual(export.summary, "Exported 1, 1 noted", "\(export.failures)")
        XCTAssertEqual(export.notes, ["IMG_1.JPG skipped: IMG_1.CR2 makes the final"])
        let final = finals.appending(path: "IMG_1.jpg")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(final as CFURL, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let rawProps = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(try XCTUnwrap(CGImageSourceCreateWithURL(raw as CFURL, nil)), 0, nil) as? [CFString: Any])
        let size = { (p: [CFString: Any]) in [(p[kCGImagePropertyPixelWidth] as? Int) ?? 0, (p[kCGImagePropertyPixelHeight] as? Int) ?? 0].sorted() }
        XCTAssertEqual(size(props), size(rawProps), "full size, from the original")
        XCTAssertEqual(props[kCGImagePropertyDepth] as? Int, 8)
        XCTAssertEqual(props[kCGImagePropertyProfileName] as? String, "sRGB")
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let rawExif = rawProps[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        XCTAssertEqual(exif[kCGImagePropertyExifDateTimeOriginal] as? String, rawExif[kCGImagePropertyExifDateTimeOriginal] as? String, "EXIF kept")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path), ["IMG_1.jpg"])

        // A second Export to Finals never replaces: the new final is numbered, and says so.
        let before = try fm.attributesOfItem(atPath: final.path)[.systemFileNumber] as? Int
        await export.run([raw], finals: finals, settings: LightCraftSettings(), runner: LightCraft.process, exists: real)
        XCTAssertEqual(export.summary, "Exported 1, 1 noted")
        XCTAssertEqual(export.notes, ["IMG_1.CR2 was exported as IMG_1-2.jpg: IMG_1.jpg was taken"])
        XCTAssertEqual(try fm.attributesOfItem(atPath: final.path)[.systemFileNumber] as? Int, before, "the first final is untouched")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path).sorted(), ["IMG_1-2.jpg", "IMG_1.jpg"], "no hidden file left behind")
    }

    func testTheRealCLIExportsAPhotoWhoseSidecarHasNoEditsUnedited() async throws {
        let cli = LightCraftSettings().cli
        try XCTSkipUnless(fm.isExecutableFile(atPath: cli), "lightcraft-cli is not installed")
        let dump = try folder("Photo Dump/Plain"), finals = try folder("Finals/Plain")
        let original = dump.appending(path: "IMG_0003.JPG")
        try generateJPEG(at: original, width: 64, height: 48)
        try file(dump.appending(path: "IMG_0003.xmp"), metadataOnly)
        let export = FinalsExport()
        await export.run([original], finals: finals, settings: LightCraftSettings(), runner: LightCraft.process,
                         exists: { FileManager.default.fileExists(atPath: $0) })
        XCTAssertEqual(export.summary, "Exported 1, 1 noted", "\(export.failures)")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path), ["IMG_0003.jpg"])
    }

    // MARK: 4. A photoshoot linked to a Lightroom catalog

    private func record(in shootFolder: URL) -> PhotoshootRecord {
        PhotoshootRecord(id: "id-1", name: "Neon", kind: .portfolio, persona: "p", client: nil, created: Date(timeIntervalSince1970: 0),
                         finalsPath: shootFolder.appending(path: "Finals").path, photoDumpPath: "/dump", backups: [], galleries: [])
    }

    func testTheCatalogIsAnOptionalPathInPhotoshootJSONThatSurvivesRewrites() throws {
        let shootFolder = try folder("Finals/Neon")
        let url = shootFolder.appending(path: PhotoshootRecord.fileName)
        try record(in: shootFolder).write(in: shootFolder)
        XCTAssertNil(PhotoshootRecord.read(url)?.lightroomCatalog, "none recorded")
        XCTAssertNil((try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])?["lightroom"], "nothing written when none is linked")

        let catalog = "/Users/me/Pictures/Lightroom/Neon Catalog/Neon.lrcat"
        XCTAssertNil(PhotoshootRecord.linkLightroomCatalog(catalog, in: shootFolder))
        XCTAssertEqual(PhotoshootRecord.read(url)?.lightroomCatalog, catalog)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual((json["lightroom"] as? [String: Any])?["catalog"] as? String, catalog)

        try record(in: shootFolder).write(in: shootFolder)
        XCTAssertEqual(PhotoshootRecord.read(url)?.lightroomCatalog, catalog, "a rewrite of the record keeps it")

        XCTAssertNil(PhotoshootRecord.linkLightroomCatalog(nil, in: shootFolder))
        XCTAssertNil(PhotoshootRecord.read(url)?.lightroomCatalog, "unlinked")
        XCTAssertEqual(PhotoshootRecord.read(url)?.name, "Neon", "nothing else changed")
    }

    func testOnlyALightroomCatalogPathIsRecorded() throws {
        let shootFolder = try folder("Finals/Neon")
        try record(in: shootFolder).write(in: shootFolder)
        XCTAssertEqual(PhotoshootRecord.linkLightroomCatalog("/Users/me/Neon.jpg", in: shootFolder),
                       "Neon.jpg isn't a Lightroom catalog (a file ending .lrcat), so nothing was linked.")
        XCTAssertEqual(PhotoshootRecord.linkLightroomCatalog("Neon.lrcat", in: shootFolder),
                       "Neon.lrcat isn't a Lightroom catalog (a file ending .lrcat), so nothing was linked.")
        XCTAssertEqual(PhotoshootRecord.linkLightroomCatalog("/Users/me/a\nb.lrcat", in: shootFolder),
                       "a\nb.lrcat has a line break in its name, so nothing was linked.")
        XCTAssertNil(PhotoshootRecord.read(shootFolder.appending(path: PhotoshootRecord.fileName))?.lightroomCatalog)
        XCTAssertNil(PhotoshootRecord.linkLightroomCatalog("/Users/me/NEON.LRCAT", in: shootFolder), "any case")
    }

    func testANewPhotoshootSettingsMenuIsSeenNeverOpenedAndHoldsItsPlace() {
        // Alpha 48: the menu became the photoshoot's Settings tab, in the gallery's place for its own.
        XCTAssertEqual(NavigationMap.edges(from: .photoshoot).first { $0.input == .photoshootSettingsTab }?.outcome, .to(.photoshootSettings))
        XCTAssertTrue(PhotoshootSettingsContent.actions.contains("Link a Lightroom catalog\u{2026}"))
    }

    // MARK: The plugin (plain Lua with the stock interpreter)

    private func tool(_ name: String) throws -> String {
        let path = "/opt/homebrew/bin/\(name)"
        guard fm.isExecutableFile(atPath: path) else { throw XCTSkip("\(name) is not installed") }
        return path
    }

    private func lua(_ script: String, _ arguments: [String] = []) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: try tool("lua"))
        process.arguments = ["-", plugin.path] + arguments
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = output
        try process.run()
        input.fileHandleForWriting.write(Data(("package.path = arg[1] .. '/?.lua;' .. package.path\n" + script).utf8))
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertEqual(process.terminationStatus, 0, text)
        return text
    }

    func testThePluginPlansFinalsWithTheRawWinningAndClashesRefused() throws {
        let out = try lua("""
            local Finals = require 'Finals'
            local plan = Finals.plan({
              '/d/2026-11-14/IMG_1.JPG', '/d/2026-11-14/IMG_1.CR2', '/d/2026-11-14/IMG_2.jpg',
              '/d/2026-11-14/IMG_3.CR2', '/d/2026-11-14/IMG_3.NEF', '/d/2026-11-15/IMG_2.JPG' })
            for _, i in ipairs(plan.export) do print('export', i) end
            -- Alpha 46: a pair's skip note is written after the export, true either way (Finals.skipNote).
            for _, s in ipairs(plan.skipped) do print('note', Finals.skipNote(s.name, s.raw, true)) end
            for _, r in ipairs(plan.refused) do print('refused', r) end
            print(Finals.isRaw('a.cr3'), Finals.isRaw('a.DNG'), Finals.isRaw('a.jpg'), Finals.isRaw('noext'))
            print(Finals.counts(3, 0, 0)); print(Finals.counts(2, 1, 0)); print(Finals.counts(0, 1, 2))
            -- Alpha 46: compared, so Lua 5.1 (prints 1) and 5.3+ (prints 1.0) agree.
            print(Finals.jpegQuality == 1)
            """)
        XCTAssertEqual(out, """
            export\t2
            export\t3
            export\t4
            note\tIMG_1.JPG skipped: IMG_1.CR2 makes the final
            refused\tIMG_3.NEF: another photo is also exported as IMG_3.jpg
            refused\tIMG_2.JPG: another photo is also exported as IMG_2.jpg
            true\ttrue\tfalse\tfalse
            Exported 3
            Exported 2, 1 noted
            Exported 0, 1 noted, 2 failed
            true

            """)
    }

    /// No-overwrite B: a final already there is never replaced; the new one is numbered as the app's exporter does.
    func testThePluginNeverReplacesAFinalAndNumbersTheNewOne() throws {
        let finals = try folder("Finals")
        let old = Data([0x6F, 0x6C, 0x64, 0x00, 0xFF])
        try old.write(to: finals.appending(path: "IMG_1.jpg"))
        try file(finals.appending(path: "IMG_1-2.jpg"), "second")
        try fm.createDirectory(at: finals.appending(path: "IMG_1-3.jpg"), withIntermediateDirectories: false)
        let out = try lua("""
            local Finals = require 'Finals'
            local finals = arg[2]
            local temporary = Finals.temporaryFolder(finals, 'abc')
            print(temporary == finals .. '/.lighttable-export-abc')
            os.execute("mkdir '" .. temporary .. "'")
            local f = io.open(temporary .. '/IMG_1.jpg', 'w') f:write('new') f:close()
            local g = io.open(temporary .. '/IMG_2.jpg', 'w') g:write('two') g:close()
            print(Finals.place(temporary .. '/IMG_1.jpg', temporary, finals))
            print(Finals.place(temporary .. '/IMG_2.jpg', temporary, finals))
            print(Finals.place('/elsewhere/IMG_2.jpg', temporary, finals))
            print(Finals.removeFolder(temporary))
            """, [finals.path])
        XCTAssertEqual(out, """
            true
            \(finals.path)/IMG_1-4.jpg
            \(finals.path)/IMG_2.jpg
            nil\tIMG_2.jpg was written outside LightTable's export folder, so it was left there
            true

            """)
        XCTAssertEqual(try Data(contentsOf: finals.appending(path: "IMG_1.jpg")), old, "the old final's bytes are unchanged")
        XCTAssertEqual(try String(contentsOf: finals.appending(path: "IMG_1-2.jpg"), encoding: .utf8), "second")
        XCTAssertEqual(try String(contentsOf: finals.appending(path: "IMG_1-4.jpg"), encoding: .utf8), "new")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path).sorted(),
                       ["IMG_1-2.jpg", "IMG_1-3.jpg", "IMG_1-4.jpg", "IMG_1.jpg", "IMG_2.jpg"], "the temporary folder is gone")
    }

    /// L3: the number goes before the last dot only, a name without a dot gets it at the end, and a final whose name
    /// differs only in the extension's case is taken (the Finals folder's disk ignores case, as macOS disks do by default).
    func testThePluginNumbersDottedBareAndCaseDifferentNamesWithoutReplacingAny() throws {
        let finals = try folder("Finals")
        let olds = ["IMG.1.final.jpg": "dots", "Shot": "bare", "IMG_3.JPG": "upper", "IMG_4.jpg": "lower"]
        for (name, text) in olds { try file(finals.appending(path: name), text) }
        let out = try lua("""
            local Finals = require 'Finals'
            local finals = arg[2]
            local temporary = Finals.temporaryFolder(finals, 'l3')
            os.execute("mkdir '" .. temporary .. "'")
            for _, name in ipairs({ 'IMG.1.final.jpg', 'Shot', 'IMG_3.jpg', 'IMG_4.JPG' }) do
                local f = io.open(temporary .. '/' .. name, 'w') f:write('new ' .. name) f:close()
                print(Finals.place(temporary .. '/' .. name, temporary, finals))
            end
            print(Finals.removeFolder(temporary))
            """, [finals.path])
        XCTAssertEqual(out, """
            \(finals.path)/IMG.1.final-2.jpg
            \(finals.path)/Shot-2
            \(finals.path)/IMG_3-2.jpg
            \(finals.path)/IMG_4-2.JPG
            true

            """)
        for (name, text) in olds {
            XCTAssertEqual(try String(contentsOf: finals.appending(path: name), encoding: .utf8), text, "\(name) is unchanged")
        }
        XCTAssertEqual(try String(contentsOf: finals.appending(path: "IMG.1.final-2.jpg"), encoding: .utf8), "new IMG.1.final.jpg")
        XCTAssertEqual(try String(contentsOf: finals.appending(path: "Shot-2"), encoding: .utf8), "new Shot")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path).sorted(),
                       ["IMG.1.final-2.jpg", "IMG.1.final.jpg", "IMG_3-2.jpg", "IMG_3.JPG", "IMG_4-2.JPG", "IMG_4.jpg", "Shot", "Shot-2"])
    }

    func testThePluginReadsVersionsOneAndTwoAndChecksTheCatalog() throws {
        let out = try lua("""
            local Handoff = require 'Handoff'
            local one = Handoff.parse('version=1\\ncollection=A (LightTable)\\nfile=/x\\n')
            print(one.version, Handoff.catalogProblem(one, '/Users/me/Other.lrcat'))
            local two = Handoff.parse('version=2\\ncollection=A (LightTable)\\ncatalog=/Users/me/Pictures/Neon.lrcat\\nfile=/x\\n')
            print(Handoff.catalogProblem(two, '/Users/me/Pictures/Neon.lrcat'))
            print(Handoff.catalogProblem(two, '/users/me/pictures/neon.LRCAT'))
            print(Handoff.catalogProblem(two, '/Users/me/Pictures/Other.lrcat'))
            local none = Handoff.parse('version=2\\ncollection=A (LightTable)\\ncatalog=\\nfile=/x\\n')
            print(Handoff.catalogProblem(none, '/Users/me/Other.lrcat'))
            local _, three = Handoff.parse('version=3\\ncollection=A\\n')
            print(three)
            print(Handoff.collectionSet)
            """)
        XCTAssertEqual(out, """
            1\tnil
            nil
            nil
            This photoshoot belongs to Neon.lrcat, but Other.lrcat is open. Open the right catalog in Lightroom, then try again.
            nil
            This selection was sent by a newer LightTable (hand-off version 3). Update the LightTable plugin.
            LightTable

            """)
    }

    func testThePluginUsesTheCatalogCheckACollectionSetAndTheHighestQuality() throws {
        let add = try String(contentsOf: plugin.appending(path: "AddSelection.lua"), encoding: .utf8)
        let export = try String(contentsOf: plugin.appending(path: "ExportToFinals.lua"), encoding: .utf8)
        for text in [add, export] {
            XCTAssertTrue(text.contains("catalog:getPath()"), "compares the open catalog")
            XCTAssertTrue(text.contains("Handoff.catalogProblem"))
            XCTAssertFalse(text.contains("setActiveCatalog") || text.contains("openCatalog"), "never switches catalogs")
        }
        XCTAssertTrue(add.contains("createCollectionSet(Handoff.collectionSet"), "collections go in a set named LightTable")
        XCTAssertTrue(add.contains("createCollection(handoff.collection, set, true)"))
        XCTAssertTrue(export.contains("LR_jpeg_quality = Finals.jpegQuality"))
        XCTAssertTrue(export.contains("Finals.plan("))
        XCTAssertTrue(export.contains("LR_outputSharpeningOn = false"), "no sharpening added")
        XCTAssertTrue(export.contains("LR_export_destinationPathPrefix = temporary"), "rendered beside, then moved over")
        XCTAssertFalse(export.contains("withWriteAccessDo"), "exporting changes nothing in Lightroom's records")
        // Every new SDK assumption is marked for checking in Lightroom.
        for text in [add, export] {
            let lines = text.components(separatedBy: "\n")
            for call in ["getPath()", "createCollectionSet", "getChildCollectionSets", "LrFileUtils.createDirectory"] {
                for (at, line) in lines.enumerated() where line.contains(call) && !line.trimmingCharacters(in: .whitespaces).hasPrefix("--") {
                    XCTAssertTrue(lines[max(0, at - 4)..<at].contains { $0.contains("-- VERIFY:") }, "\(call) has a VERIFY note above it")
                }
            }
        }
    }

    // MARK: Helpers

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
}
