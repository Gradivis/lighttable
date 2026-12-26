//
//  AlphaSixtyTwoTests.swift
//  LightTableTests
//
//  Alpha 62, after the user's course changes: finals named the Lightroom way (a prefix, then
//  the raw's name) are matched; the screen says "N originals, M exported", one line for finals no original matched, and
//  a Not exported yet filter; a new photoshoot gets an empty Collages folder beside Finals, which is listed only, never
//  matched or counted. Finals, Collages, originals and the RAW Workbench are only ever read. Fake photoshoots in a
//  temporary folder of the test's own; nothing is ever deleted.
//

import XCTest

@MainActor
final class AlphaSixtyTwoTests: XCTestCase {
    private var root: URL!
    private var shootFolder: URL!
    private var finalsFolder: URL!
    private var bench: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha62/\(UUID().uuidString)", directoryHint: .isDirectory)
        shootFolder = root.appending(path: "Photography/Rooftops", directoryHint: .isDirectory)
        finalsFolder = shootFolder.appending(path: "Finals", directoryHint: .isDirectory)
        bench = root.appending(path: "RAW Workbench/Rooftops", directoryHint: .isDirectory)
        for folder in [finalsFolder!, bench!] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
    }

    @discardableResult
    private func file(_ url: URL, _ text: String = "x") throws -> URL {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func read(record: Bool = true) -> FinalsWatch.Seen {
        FinalsWatch.read(finalsFolder: finalsFolder, workingCopy: bench, shootFolder: shootFolder, photoshoot: "p62", record: record)
    }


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

    /// Three photos (one with its camera JPEG) and two finals: one by stem, one no original matches.
    private func usual() throws {
        try file(bench.appending(path: "2026-11-14/IMG_0001.CR2"))
        try file(bench.appending(path: "2026-11-14/IMG_0002.CR2"))
        try file(bench.appending(path: "2026-11-14/IMG_0002.JPG"))
        try file(bench.appending(path: "2026-11-14/IMG_0003.CR2"))
        try file(finalsFolder.appending(path: "IMG_0001.jpg"))
        try file(finalsFolder.appending(path: "Rooftops pair.jpg"))
    }

    // MARK: Collages

    private var collages: URL { shootFolder.appending(path: Collages.folderName, directoryHint: .isDirectory) }

    func testCollagesAreListedApartAndNeverMatchedOrCounted() throws {
        try usual()
        try fm.createDirectory(at: collages, withIntermediateDirectories: true)
        try file(collages.appending(path: "IMG_0002 IMG_0003 diptych.jpg"))
        try file(collages.appending(path: "IMG_0003.jpg"), "named like an original")
        try file(collages.appending(path: "Composite.psd"))
        try file(collages.appending(path: "Contact sheet.pdf"))
        try file(collages.appending(path: "Spreads/Spread.tif"))
        try file(collages.appending(path: Gallery.sidecarName), "{}")
        let seen = read()
        XCTAssertEqual(seen.collages, ["Composite.psd", "Contact sheet.pdf", "IMG_0002 IMG_0003 diptych.jpg", "IMG_0003.jpg", "Spreads/Spread.tif"])
        let m = try XCTUnwrap(seen.matching)
        XCTAssertEqual(m.matched, ["IMG_0001.jpg": "2026-11-14/IMG_0001.CR2"], "nothing in Collages is matched")
        XCTAssertEqual(m.finalsWithoutOriginal, ["Rooftops pair.jpg"], "nor counted as a final with no original")
        XCTAssertEqual(FinalsMatchWords.lines(m, fromRecord: false)[0], "3 originals, 1 exported")
    }

    func testAPhotoshootWithNoCollagesFolderListsNone() throws {
        try usual()
        XCTAssertNil(read().collages)
        try fm.createDirectory(at: collages, withIntermediateDirectories: true)
        XCTAssertEqual(read().collages, [])
    }

    func testALayeredMasterInFinalsIsIgnoredByMatching() throws {
        try usual()
        try file(finalsFolder.appending(path: "IMG_0003.psd"))
        try file(finalsFolder.appending(path: "Stray.psd"))
        let m = try XCTUnwrap(read().matching)
        XCTAssertNil(m.matched["IMG_0003.psd"])
        XCTAssertEqual(m.finalsWithoutOriginal, ["Rooftops pair.jpg"])
        XCTAssertEqual(FinalsMatchWords.detail(final: "IMG_0003.psd", m), "A layered master: not matched")
    }

    func testTheWatcherNoticesAFileAddedToCollages() throws {
        try usual()
        try fm.createDirectory(at: collages, withIntermediateDirectories: true)
        var settle = FinalsWatch.Settle()
        XCTAssertFalse(settle.changed(FinalsWatch.look(finalsFolder, shootFolder: shootFolder)))
        try file(collages.appending(path: "Pair.pdf"))
        XCTAssertFalse(settle.changed(FinalsWatch.look(finalsFolder, shootFolder: shootFolder)), "waits one look")
        XCTAssertTrue(settle.changed(FinalsWatch.look(finalsFolder, shootFolder: shootFolder)))
    }

    func testCreateCollagesFolderMakesOnlyThatEmptyFolderAndNeverOneOverAnother() throws {
        try usual()
        let before = try contents(shootFolder)
        try Collages.make(in: shootFolder)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: collages.path), [])
        XCTAssertEqual(try contents(shootFolder), before, "no file written anywhere")
        try file(collages.appending(path: "Pair.jpg"))
        XCTAssertThrowsError(try Collages.make(in: shootFolder))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: collages.path), ["Pair.jpg"])
    }

    func testANewPhotoshootGetsAnEmptyCollagesFolderAndAnExistingOneIsNeverTouched() throws {
        let settings = root.appending(path: "Settings")
        let registry = PersonaRegistry(folder: settings, keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(root.appending(path: "Photography"))
        p.photoDumpFolder = FolderRef(root.appending(path: "RAW Workbench"))
        registry.update(p)
        let library = Library(persist: false, showDemo: false, personas: registry, places: StoragePlaces(folder: settings))
        let persona = try XCTUnwrap(library.personas.persona("fx-studio"))
        let plan = PhotoshootPlan.make(name: "Skyline", kind: .portfolio, persona: persona, client: nil, places: library.places)
        let planned = try XCTUnwrap(plan.creates.firstIndex { $0.lastPathComponent == "Finals" })
        XCTAssertEqual(Array(plan.creates.map(\.lastPathComponent)[planned...].prefix(2)), ["Finals", Collages.folderName],
                       "the New Photoshoot sheet lists exactly what Create makes, Collages after Finals")
        // An existing photoshoot from before alpha 62: its own folders, with no Collages.
        let before = try contents(shootFolder)
        let listing = try fm.contentsOfDirectory(atPath: shootFolder.path).sorted()
        let (record, _) = try library.createPhotoshootWithGallery(plan)
        for url in plan.creates { XCTAssertTrue(fm.fileExists(atPath: url.path), url.path) }
        let made = URL(fileURLWithPath: record.finalsPath).deletingLastPathComponent()
        XCTAssertTrue(PhotoshootPlan.isFolder(made.appending(path: Collages.folderName)))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: made.appending(path: Collages.folderName).path), [], "plain and empty")
        XCTAssertEqual(try contents(shootFolder), before)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: shootFolder.path).sorted(), listing, "no Collages made for an existing photoshoot")
    }

    // MARK: Read only

    func testMatchingListingAndLookingNeverWriteInFinalsCollagesOrTheRAWWorkbench() throws {
        try usual()
        try fm.createDirectory(at: collages, withIntermediateDirectories: true)
        try file(collages.appending(path: "Pair.jpg"))
        let (finalsBefore, collagesBefore, benchBefore) = (try contents(finalsFolder), try contents(collages), try contents(bench))
        _ = read()
        _ = FinalsWatch.look(finalsFolder, shootFolder: shootFolder)
        _ = read(record: false)
        XCTAssertEqual(try contents(finalsFolder), finalsBefore)
        XCTAssertEqual(try contents(collages), collagesBefore)
        XCTAssertEqual(try contents(bench), benchBefore)
    }

    // MARK: Words (simplified after the user's course change)

    func testThreeFixedLinesGiveOriginalsAndExportedAndOnlyThenHowManyFinalsWentUnmatched() throws {
        let m = FinalsMatching(matched: ["IMG_0001.jpg": "a/IMG_0001.CR2", "IMG_0002.jpg": "a/IMG_0002.CR2"],
                               originalsWithoutFinal: ["a/IMG_0004.CR2", "a/IMG_0005.CR2"])
        XCTAssertEqual(FinalsMatchWords.lines(m, fromRecord: false), ["4 originals, 2 exported", "", "Watching the Finals folder"])
        var two = m
        two.finalsWithoutOriginal = ["Stray.jpg", "Other.jpg"]
        XCTAssertEqual(FinalsMatchWords.lines(two, fromRecord: false)[1], "2 finals could not be matched to an original")
        two.finalsWithoutOriginal = ["Stray.jpg"]
        XCTAssertEqual(FinalsMatchWords.lines(two, fromRecord: false)[1], "1 final could not be matched to an original")
        XCTAssertEqual(FinalsMatchWords.lines(nil, fromRecord: false), ["\u{2013} originals, \u{2013} exported", "", "Not known yet"])
        XCTAssertEqual(FinalsMatchWords.detail(original: "a/IMG_0001.CR2", m), "Exported: IMG_0001.jpg")
        XCTAssertEqual(FinalsMatchWords.detail(original: "a/IMG_0004.CR2", m), "Not exported yet")
        XCTAssertEqual(FinalsMatchWords.detail(final: "IMG_0002.jpg", m), "Original: a/IMG_0002.CR2")
    }

    func testTheNotExportedYetFilterShowsTheOriginalsWithNoFinalForSelectAll() throws {
        try usual()
        let m = try XCTUnwrap(read().matching)
        let originals = Originals.list(bench.path).files
        XCTAssertEqual(OriginalsFilter.notExported.apply(originals, in: bench, picks: [], notExported: m.notExported(.originals)).map(\.lastPathComponent),
                       ["IMG_0002.CR2", "IMG_0002.JPG", "IMG_0003.CR2"])
        XCTAssertEqual(m.notExported(.finals), [], "the filter is for originals only")
        XCTAssertEqual(OriginalsFilter.notExported.label(flagged: 0, stage: .editing), "Not exported yet")
        XCTAssertEqual(OriginalsFilter.notExported.label(flagged: 0, stage: .finals), "Not exported yet", "the same segment on both sides")
        XCTAssertEqual(OriginalsFilter.missingShown(.notExported, originals, in: bench, picks: ["Gone.CR2"], flags: []), [])
    }

    // MARK: Matching Lightroom's export names (a prefix, then the raw's name)

    private func match(_ final: String, originals: [String]) throws -> URL? {
        for original in originals { try file(bench.appending(path: original)) }
        return FinalsSync.matcher(originals: Originals.list(bench.path).files, workingCopy: bench)(final)
    }

    func testAFinalNamedWithAPrefixAndTheRawsNameMatchesThatRaw() throws {
        XCTAssertEqual(try match("Nova Nights 5DM39758.jpeg", originals: ["2026-11-14/5DM39758.CR2", "2026-11-14/5DM39759.CR2"])?.lastPathComponent, "5DM39758.CR2")
        XCTAssertEqual(try match("nova nights 5dm39759.JPG", originals: [])?.lastPathComponent, "5DM39759.CR2", "any case")
        XCTAssertEqual(try match("Nova_Nights-5DM39758.jpeg", originals: [])?.lastPathComponent, "5DM39758.CR2", "underscore or hyphen before")
    }

    func testTheRawsNameMustBeAWholeToken() throws {
        XCTAssertNil(try match("Nova Nights5DM39758.jpeg", originals: ["2026-11-14/5DM39758.CR2"]), "no delimiter before")
        XCTAssertNil(try match("Rooftops IMG_100.jpg", originals: ["2026-11-14/IMG_1.CR2", "2026-11-14/IMG_10.CR2"]), "IMG_1 and IMG_10 are not inside IMG_100")
        XCTAssertEqual(try match("Rooftops IMG_1.jpg", originals: [])?.lastPathComponent, "IMG_1.CR2")
        XCTAssertEqual(try match("Rooftops IMG_10.jpg", originals: [])?.lastPathComponent, "IMG_10.CR2", "not IMG_1")
    }

    func testTheLongestRawNameWinsAndTwoDifferentOnesGiveNoMatch() throws {
        XCTAssertEqual(try match("Rooftops B_A_1.jpg", originals: ["2026-11-14/A_1.CR2", "2026-11-14/B_A_1.CR2"])?.lastPathComponent, "B_A_1.CR2")
        XCTAssertNil(try match("Rooftops IMG_0001 IMG_0002.jpg", originals: ["2026-11-14/IMG_0001.CR2", "2026-11-14/IMG_0002.CR2"]),
                     "two photos named: a collage, not a final")
    }

    func testATrailingEditOrCopyNumberAfterTheRawsNameStillMatches() throws {
        XCTAssertEqual(try match("Nova Nights 5DM39758-Edit.jpeg", originals: ["2026-11-14/5DM39758.CR2"])?.lastPathComponent, "5DM39758.CR2")
        XCTAssertEqual(try match("Nova Nights 5DM39758-2.jpeg", originals: [])?.lastPathComponent, "5DM39758.CR2")
    }

    func testAPrefixedFinalIsMatchedOnScreenAndItsOriginalCountsAsExported() throws {
        try file(bench.appending(path: "2026-11-14/5DM39758.CR2"))
        try file(bench.appending(path: "2026-11-14/5DM39759.CR2"))
        try file(finalsFolder.appending(path: "Nova Nights 5DM39758.jpeg"))
        let m = try XCTUnwrap(read().matching)
        XCTAssertEqual(m.matched, ["Nova Nights 5DM39758.jpeg": "2026-11-14/5DM39758.CR2"])
        XCTAssertEqual(FinalsMatchWords.lines(m, fromRecord: false)[0], "2 originals, 1 exported")
    }
}
