//
//  AlphaSixtyOneTests.swift
//  LightTableTests
//
//  Alpha 61: the finals watcher and matching finals to their originals. Each final directly
//  in Finals is matched to its original (the same stem, case-insensitive, a raw first; two capture-date folders with the
//  same stem are told apart by capture time); the findings are kept under `matching` in finals.json, written only when
//  they change, and shown from there while the originals can't be reached. The watcher notices a new, changed or removed
//  final once it has settled. Finals, originals and the RAW Workbench are only ever read. Fake photoshoots in a temporary
//  folder of the test's own; nothing is ever deleted or moved to the Trash (a removed final is moved to another
//  temporary folder).
//

import XCTest
import ImageIO
import UniformTypeIdentifiers

@MainActor
final class AlphaSixtyOneTests: XCTestCase {
    private var root: URL!
    private var shootFolder: URL!
    private var finalsFolder: URL!
    private var bench: URL!
    private var away: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha61/\(UUID().uuidString)", directoryHint: .isDirectory)
        shootFolder = root.appending(path: "Photography/Rooftops", directoryHint: .isDirectory)
        finalsFolder = shootFolder.appending(path: "Finals", directoryHint: .isDirectory)
        bench = root.appending(path: "RAW Workbench/Rooftops", directoryHint: .isDirectory)
        away = root.appending(path: "Moved away", directoryHint: .isDirectory)
        for folder in [finalsFolder!, bench!, away!] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
    }

    @discardableResult
    private func file(_ url: URL, _ text: String = "x") throws -> URL {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func jpeg(_ url: URL, taken: String) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = CGContext(data: nil, width: 16, height: 12, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0.4, green: 0.3, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 12))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: taken]] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private func read(record: Bool = true) -> FinalsWatch.Seen {
        FinalsWatch.read(finalsFolder: finalsFolder, workingCopy: bench, shootFolder: shootFolder, photoshoot: "p61", record: record)
    }

    /// Every file under a folder with its bytes, to show nothing in it was written.
    private func contents(_ folder: URL) throws -> [String: Data] {
        var out: [String: Data] = [:]
        let e = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = e?.nextObject() as? URL {
            if (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
                out[String(url.path.dropFirst(folder.path.count))] = try Data(contentsOf: url)
            }
        }
        return out
    }

    private var finalsJSON: URL { shootFolder.appending(path: FinalsRecord.fileName) }

    /// A raw and its camera JPEG, two more raws, and three finals: two with an original, one without.
    private func usual() throws {
        try file(bench.appending(path: "2026-11-14/IMG_0001.CR2"))
        try file(bench.appending(path: "2026-11-14/IMG_0001.JPG"))
        try file(bench.appending(path: "2026-11-14/IMG_0002.CR2"))
        try file(bench.appending(path: "2026-11-14/IMG_0003.CR2"))
        try file(finalsFolder.appending(path: "img_0001.jpg"))
        try file(finalsFolder.appending(path: "IMG_0002.jpg"))
        try file(finalsFolder.appending(path: "Stray.jpg"))
    }

    // MARK: Matching

    func testEachFinalIsMatchedByStemIgnoringCaseARawFirstAndTheCountsAreByPhoto() throws {
        try usual()
        let m = try XCTUnwrap(read().matching)
        XCTAssertEqual(m.matched, ["img_0001.jpg": "2026-11-14/IMG_0001.CR2", "IMG_0002.jpg": "2026-11-14/IMG_0002.CR2"])
        XCTAssertEqual(m.finalsWithoutOriginal, ["Stray.jpg"])
        XCTAssertEqual(m.originalsWithoutFinal, ["2026-11-14/IMG_0003.CR2"], "the camera JPEG beside a raw with a final has one too")
        XCTAssertEqual(m.photosWithoutFinal, 1)
    }

    func testTwoCaptureDateFoldersWithTheSameStemAreToldApartByCaptureTime() throws {
        try jpeg(bench.appending(path: "2026-11-14/IMG_0001.JPG"), taken: "2026:11:14 10:00:00")
        try jpeg(bench.appending(path: "2026-11-15/IMG_0001.JPG"), taken: "2026:11:15 11:00:00")
        try jpeg(finalsFolder.appending(path: "IMG_0001.jpg"), taken: "2026:11:15 11:00:00")
        let m = try XCTUnwrap(read().matching)
        XCTAssertEqual(m.matched, ["IMG_0001.jpg": "2026-11-15/IMG_0001.JPG"])
        XCTAssertEqual(m.originalsWithoutFinal, ["2026-11-14/IMG_0001.JPG"])
    }

    func testACaptureTimeMatchingNoneOfTheSameStemsLeavesTheFinalWithoutAnOriginal() throws {
        try jpeg(bench.appending(path: "2026-11-14/IMG_0001.JPG"), taken: "2026:11:14 10:00:00")
        try jpeg(bench.appending(path: "2026-11-15/IMG_0001.JPG"), taken: "2026:11:15 11:00:00")
        try jpeg(finalsFolder.appending(path: "IMG_0001.jpg"), taken: "2026:11:16 09:00:00")
        let m = try XCTUnwrap(read().matching)
        XCTAssertEqual(m.matched, [:])
        XCTAssertEqual(m.finalsWithoutOriginal, ["IMG_0001.jpg"])
        XCTAssertEqual(m.photosWithoutFinal, 2)
    }

    // MARK: The record

    func testTheMatchingIsKeptInFinalsJsonBesideTheFinalsRecordsAndRewrittenOnlyWhenItChanges() throws {
        try usual()
        let entry = FinalRecord(original: "2026-11-14/IMG_0002.CR2", originalStamp: FileStamp(size: 1, modified: 1), sidecar: nil, sidecarStamp: nil,
                                edits: .none, exported: .now, engine: "lightcraft-cli", finalStamp: FileStamp(size: 1, modified: 1), source: .lightTable)
        try FinalsRecord.write(["IMG_0002.jpg": entry], in: shootFolder, photoshoot: "p61")
        let before = try XCTUnwrap(JSONFile.read(finalsJSON)?["finals"] as? [String: Any])

        _ = read()
        let json = try XCTUnwrap(JSONFile.read(finalsJSON))
        XCTAssertEqual(json["version"] as? Int, 1)
        XCTAssertTrue((json["finals"] as? NSDictionary)?.isEqual(to: before) == true, "every finals record kept as it was")
        XCTAssertEqual(FinalsRecord.read(in: shootFolder).matching?.finalsWithoutOriginal, ["Stray.jpg"])
        let written = try Data(contentsOf: finalsJSON)

        _ = read()
        XCTAssertEqual(try Data(contentsOf: finalsJSON), written, "the same findings are not written again")

        try file(finalsFolder.appending(path: "IMG_0003.jpg"))
        _ = read()
        XCTAssertEqual(FinalsRecord.read(in: shootFolder).matching?.originalsWithoutFinal, [], "a new final is recorded")
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: shootFolder.path).contains { $0.hasSuffix(".bak") })
    }

    func testWithTheOriginalsUnreachableTheLastRecordedMatchingIsShownAndNothingIsWritten() throws {
        try usual()
        let live = try XCTUnwrap(read().matching)
        let written = try Data(contentsOf: finalsJSON)
        try fm.moveItem(at: bench, to: away.appending(path: "Rooftops"))
        let seen = read()
        XCTAssertTrue(seen.fromRecord)
        XCTAssertEqual(seen.matching?.matched, live.matched)
        XCTAssertEqual(seen.matching?.photosWithoutFinal, 1)
        XCTAssertEqual(try Data(contentsOf: finalsJSON), written)
    }

    func testAPartlyCleanedRAWWorkbenchKeepsEachRecordedMatchWhoseOriginalIsGone() throws {
        try usual()
        let live = try XCTUnwrap(read().matching)
        // Clean Up moved the raws away and skipped the camera JPEG, so the RAW Workbench still has originals.
        for name in ["IMG_0001.CR2", "IMG_0002.CR2"] {
            try fm.moveItem(at: bench.appending(path: "2026-11-14/\(name)"), to: away.appending(path: name))
        }
        let seen = read()
        XCTAssertEqual(seen.matching?.matched, live.matched, "matched before, original gone: still matched")
        XCTAssertEqual(seen.matching?.finalsWithoutOriginal, ["Stray.jpg"])
        XCTAssertEqual(seen.keptFromRecord, 1, "IMG_0002.jpg is kept as last found; img_0001.jpg matches the camera JPEG")
        XCTAssertEqual(FinalsRecord.read(in: shootFolder).matching?.matched, live.matched, "the record keeps every match")
        XCTAssertTrue(FinalsMatchWords.lines(seen.matching, fromRecord: false, kept: seen.keptFromRecord).last?.contains("1 as last found") == true)

        try file(finalsFolder.appending(path: "IMG_0003.jpg"))
        let later = read()
        XCTAssertEqual(later.matching?.matched["IMG_0003.jpg"], "2026-11-14/IMG_0003.CR2", "a new final is still recorded")
        XCTAssertEqual(FinalsRecord.read(in: shootFolder).matching?.matched.count, 3)
    }

    func testNoRAWWorkbenchRecordedReadsTheRecordAndNeverAnEmptyPath() throws {
        try usual()
        _ = read()
        let seen = FinalsWatch.read(finalsPath: finalsFolder.path, photoDumpPath: "", shootFolder: shootFolder, photoshoot: "p61", record: true)
        XCTAssertTrue(seen.fromRecord)
        XCTAssertEqual(seen.matching?.finalsWithoutOriginal, ["Stray.jpg"])
        let none = FinalsWatch.read(finalsPath: finalsFolder.path, photoDumpPath: "", shootFolder: away, photoshoot: "p61", record: true)
        XCTAssertNil(none.matching)
        XCTAssertFalse(fm.fileExists(atPath: away.appending(path: FinalsRecord.fileName).path))
    }

    func testAnEmptiedRAWWorkbenchIsNotTakenAsEveryFinalLosingItsOriginal() throws {
        try usual()
        let live = try XCTUnwrap(read().matching)
        for name in try fm.contentsOfDirectory(atPath: bench.path) {
            try fm.moveItem(at: bench.appending(path: name), to: away.appending(path: name))
        }
        let seen = read()
        XCTAssertTrue(seen.fromRecord)
        XCTAssertEqual(seen.matching?.matched, live.matched)
    }

    func testAPhotoshootWithNoFinalsAndNoRecordGetsNoFinalsJson() throws {
        try file(bench.appending(path: "2026-11-14/IMG_0001.CR2"))
        let seen = read()
        XCTAssertEqual(seen.matching?.photosWithoutFinal, 1)
        XCTAssertFalse(fm.fileExists(atPath: finalsJSON.path))
    }

    func testNotRecordingAnArchivedPhotoshootWritesNothing() throws {
        try usual()
        XCTAssertEqual(read(record: false).matching?.finalsWithoutOriginal, ["Stray.jpg"])
        XCTAssertFalse(fm.fileExists(atPath: finalsJSON.path))
    }

    func testARemovedFinalIsRecordedAsGone() throws {
        try usual()
        _ = read()
        try fm.moveItem(at: finalsFolder.appending(path: "Stray.jpg"), to: away.appending(path: "Stray.jpg"))
        _ = read()
        XCTAssertEqual(FinalsRecord.read(in: shootFolder).matching?.finalsWithoutOriginal, [])
    }

    func testFinalsJsonFromANewerLightTableIsNeverWrittenOver() throws {
        try usual()
        try Data(#"{"version": 9, "finals": {}}"#.utf8).write(to: finalsJSON)
        let before = try Data(contentsOf: finalsJSON)
        XCTAssertNotNil(read().matching, "still shown, from the folders")
        XCTAssertEqual(try Data(contentsOf: finalsJSON), before)
    }

    func testMatchingNeverWritesInFinalsOrTheRAWWorkbench() throws {
        try usual()
        let (finals, originals) = (try contents(finalsFolder), try contents(bench))
        _ = read()
        try file(finalsFolder.appending(path: "IMG_0003.jpg"))
        _ = read()
        var expected = finals
        expected["/IMG_0003.jpg"] = Data("x".utf8)
        XCTAssertEqual(try contents(finalsFolder), expected)
        XCTAssertEqual(try contents(bench), originals)
    }

    // MARK: The watcher

    func testTheWatcherNoticesANewAChangedAndARemovedFinalOnceItHasSettled() throws {
        try file(finalsFolder.appending(path: "IMG_0001.jpg"))
        var settle = FinalsWatch.Settle()
        func look() -> Bool { settle.changed(FinalsWatch.look(finalsFolder)) }
        XCTAssertFalse(look(), "the first look is where it starts")
        XCTAssertFalse(look(), "nothing changed")

        try file(finalsFolder.appending(path: "IMG_0002.jpg"))
        XCTAssertFalse(look(), "a new final is waited on once, in case it is still being written")
        XCTAssertTrue(look(), "then noticed")
        XCTAssertFalse(look())

        try file(finalsFolder.appending(path: "IMG_0002.jpg"), "exported again, longer")
        XCTAssertFalse(look())
        XCTAssertTrue(look(), "a changed final")

        try fm.moveItem(at: finalsFolder.appending(path: "IMG_0001.jpg"), to: away.appending(path: "IMG_0001.jpg"))
        XCTAssertFalse(look())
        XCTAssertTrue(look(), "a removed final")
        XCTAssertFalse(look())
    }

    func testTheWatcherLooksOnlyAtImagesWhereTheFinalsSideListsThem() throws {
        try file(finalsFolder.appending(path: "IMG_0001.jpg"))
        let first = FinalsWatch.look(finalsFolder)
        try file(finalsFolder.appending(path: "gallery.json"), "{}")
        try file(finalsFolder.appending(path: ".lighttable-export-1/IMG_9.jpg"))
        XCTAssertEqual(FinalsWatch.look(finalsFolder), first, "gallery.json and a hidden export folder are not finals")
        try file(finalsFolder.appending(path: "Set A/IMG_0004.jpg"))
        XCTAssertNotEqual(FinalsWatch.look(finalsFolder), first, "a set folder one level down is")
    }

    // MARK: On screen

    // Alpha 62 (the user's course change): the Without a final / Without an original filter is gone.

    func testTheWordsKeepTheVocabulary() throws {
        try usual()
        let m = try XCTUnwrap(read().matching)
        var words = FinalsMatchWords.lines(m, fromRecord: true) + FinalsMatchWords.lines(nil, fromRecord: false)
        words += [FinalsMatchWords.title, FinalsMatchWords.help, FinalsMatchWords.unknown]
        words = words.filter { !$0.isEmpty }
        words += [FinalsMatchWords.detail(original: "2026-11-14/IMG_0003.CR2", m), FinalsMatchWords.detail(final: "Stray.jpg", m)]
        XCTAssertEqual(FinalsMatchWords.lines(m, fromRecord: false).count, FinalsMatchWords.lines(nil, fromRecord: false).count, "a fixed number of lines")
        for text in words {
            XCTAssertFalse(text.isEmpty)
            XCTAssertFalse(text.contains("\u{2014}"), text)
            for banned in ["project", "session", "import", "catalogue"] { XCTAssertFalse(text.lowercased().contains(banned), text) }
            XCTAssertNil(text.range(of: #"\bshoot\b"#, options: [.regularExpression, .caseInsensitive]), text)
        }
    }

    // MARK: Artemis

    func testArtemisListFinalsMatchingReadsAndWritesNothing() async throws {
        let settings = root.appending(path: "Settings")
        let registry = PersonaRegistry(folder: settings, keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(root.appending(path: "Photography"))
        p.photoDumpFolder = FolderRef(root.appending(path: "RAW Workbench"))
        registry.update(p)
        let library = Library(persist: false, showDemo: false, personas: registry, places: StoragePlaces(folder: settings))
        let persona = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Skyline", kind: .portfolio, persona: persona, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        try file(URL(fileURLWithPath: shoot.record.photoDumpPath).appending(path: "IMG_0007.CR2"))
        try file(URL(fileURLWithPath: shoot.record.finalsPath).appending(path: "IMG_0007.jpg"))
        try file(URL(fileURLWithPath: shoot.record.finalsPath).appending(path: "Odd.jpg"))
        let tools = ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: .init()), underSheet: { false })
        let tool = try XCTUnwrap(try tools.makeRegistry().tools["list_finals_matching"])
        guard case let .ok(content) = try await tool.run(["photoshoot": .string(ArtemisTools.id(of: shoot))]) else { return XCTFail("needs confirmation") }
        let text = "\(content)"
        // Alpha 62: the screen's numbers and the finals no original matched, no longer every match by name.
        guard case let .object(out) = content else { return XCTFail(text) }
        XCTAssertEqual(out["originals_exported"], .number(1), text)
        XCTAssertEqual(out["originals"], .number(1), text)
        XCTAssertEqual(out["finals_not_matched"], .array([.string("Odd.jpg")]), text)
        XCTAssertFalse(fm.fileExists(atPath: shoot.folder.appending(path: FinalsRecord.fileName).path), "read only")
        XCTAssertTrue(ArtemisTools.readTools.contains("list_finals_matching"))
    }

    // MARK: 207-A: a recorded Finals folder that is the photoshoot folder itself

    private func record(finalsPath: String) -> PhotoshootRecord {
        PhotoshootRecord(id: "p207", name: "Rooftops", kind: .portfolio, persona: "fx", client: nil, created: .now,
                         finalsPath: finalsPath, photoDumpPath: bench.path, backups: [], galleries: [])
    }

    func testAPhotoshootFolderRecordedAsItsFinalsReadsItsFinalsSubfolderAndKeepsTheRecordedPath() throws {
        let resolved = record(finalsPath: shootFolder.path).resolvingFinals(in: shootFolder)
        XCTAssertEqual(resolved.finalsPath, finalsFolder.path)
        XCTAssertEqual(resolved.recordedFinalsPath, shootFolder.path)
        XCTAssertEqual(resolved.json["finalsPath"] as? String, shootFolder.path, "never migrated")
        var moved = resolved
        moved.finalsPath = root.appending(path: "Elsewhere").path
        XCTAssertEqual(moved.json["finalsPath"] as? String, moved.finalsPath, "a new path set on purpose is written")

        let usual = record(finalsPath: finalsFolder.path)
        XCTAssertEqual(usual.resolvingFinals(in: shootFolder), usual, "a Finals path is left as it is")
        let other = root.appending(path: "No Finals Inside", directoryHint: .isDirectory)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        let bare = record(finalsPath: other.path)
        XCTAssertEqual(bare.resolvingFinals(in: other), bare, "no Finals subfolder: the folder itself, as before")
    }

    func testOnlyTheFinalsSubfolderIsMatchedCountedAndListedInFinalsMeta() throws {
        try file(bench.appending(path: "IMG_0001.CR2"))
        try file(bench.appending(path: "IMG_0002.CR2"))
        try file(finalsFolder.appending(path: "IMG_0001.png"))
        try file(shootFolder.appending(path: "Historical Edits/IMG_0002.jpg"))
        let resolved = record(finalsPath: shootFolder.path).resolvingFinals(in: shootFolder)

        let seen = FinalsWatch.read(finalsPath: resolved.finalsPath, photoDumpPath: resolved.photoDumpPath, shootFolder: shootFolder,
                                    photoshoot: "p207", record: false)
        XCTAssertEqual(Set(seen.statuses.keys), ["IMG_0001.png"])
        XCTAssertEqual(seen.matching?.photosExported, 1)
        XCTAssertEqual(FinalMeta.finals(of: resolved, shoot: shootFolder).map(\.name), ["IMG_0001.png"], "Historical Edits is not a final")
    }

    /// 207 integration: the Finals view's count and sync list (207-B) and the Vault report (207-B) all read the in-memory
    /// Finals folder 207-A resolves, so a photoshoot recorded with its own folder as Finals shows only the Finals subfolder.
    func testFinalsCountSyncListAndVaultReportAllFollowTheResolvedFinalsFolder() throws {
        try file(bench.appending(path: "IMG_0001.CR2"))
        try file(finalsFolder.appending(path: "IMG_0001.png"))
        try file(shootFolder.appending(path: "Historical Edits/IMG_0002.jpg"))
        let resolved = record(finalsPath: shootFolder.path).resolvingFinals(in: shootFolder)
        let seen = FinalsWatch.read(finalsPath: resolved.finalsPath, photoDumpPath: resolved.photoDumpPath, shootFolder: shootFolder,
                                    photoshoot: "p207", record: false)
        XCTAssertEqual(seen.statuses.count, 1, "the subtitle's finals count")
        XCTAssertEqual(FinalsSync.staleKeys(seen.statuses, only: nil).filter { !seen.statuses.keys.contains($0) }, [], "only listed finals are ever stale")
        let report = VaultReport.read(VaultReport.Input(shoot: Photoshoot(folder: shootFolder, record: resolved), destinations: [],
                                                        vaultSetUp: false, vaultOnline: false))
        XCTAssertEqual(report.finals, 1, "the Vault report counts the Finals subfolder only")
        XCTAssertTrue(report.staleFinals.allSatisfy { seen.statuses.keys.contains($0) })
    }

    /// 210-A: with the photoshoot folder recorded as Finals, the Edits view lists only what is in its Finals subfolder (not
    /// Collages or Stock beside it), and the Vault copy takes no photoshoot.json or other LightTable record, also when
    /// there is no Finals subfolder (a portfolio photoshoot, whose finals are loose in its folder).
    func testTheEditsViewAndTheVaultCopyTakeOnlyGenuineFinals() throws {
        try file(finalsFolder.appending(path: "IMG_0001.png"))
        try file(finalsFolder.appending(path: "Sub/IMG_0002.png"))
        try file(shootFolder.appending(path: "Collages/Diptych.jpg"))
        try file(shootFolder.appending(path: "Stock/IMG_0001-stock.png"))
        try file(shootFolder.appending(path: PhotoshootRecord.fileName), "{}")
        let resolved = record(finalsPath: shootFolder.path).resolvingFinals(in: shootFolder)
        XCTAssertEqual(PhotoshootSide.finals.listing(of: resolved).files.map { Originals.key($0, in: finalsFolder) }, ["IMG_0001.png", "Sub/IMG_0002.png"])
        XCTAssertEqual(VaultCopy.finalsFiles(resolved).map(\.label), ["Finals/IMG_0001.png"])

        let portfolio = root.appending(path: "Photography/Portfolio", directoryHint: .isDirectory)
        try file(portfolio.appending(path: "Look.jpg"))
        try file(portfolio.appending(path: "Look.xmp"))
        for name in [PhotoshootRecord.fileName, PhotoshootPicks.fileName, FinalsRecord.fileName, FinalMeta.fileName] { try file(portfolio.appending(path: name), "{}") }
        let loose = record(finalsPath: portfolio.path).resolvingFinals(in: portfolio)
        XCTAssertEqual(VaultCopy.finalsFiles(loose).map(\.label), ["Finals/Look.jpg", "Finals/Look.xmp"], "the photo and its sidecar, no records")
    }

    func testTheWatcherSeesFinalsJsonChangeAndKeepsUpWithAFolderThatKeepsChanging() throws {
        var settle = FinalsWatch.Settle()
        func look() -> Bool { settle.changed(FinalsWatch.look(finalsFolder, shootFolder: shootFolder)) }
        XCTAssertFalse(look())
        try file(shootFolder.appending(path: FinalsRecord.fileName), "{}")
        XCTAssertFalse(look(), "waited on once")
        XCTAssertTrue(look(), "finals.json written: read again")

        var reads = 0
        for index in 0..<12 {
            try file(finalsFolder.appending(path: "Export-\(index).png"))
            if look() { reads += 1 }
        }
        XCTAssertGreaterThanOrEqual(reads, 2, "an export writing a final every look is still read now and then")
    }
}
