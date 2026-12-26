//
//  AlphaFortySixTests.swift
//  LightTableTests
//
//  Alpha 46: carry-over fixes from the alpha 45 review (the plugin's failure handling, virtual copies, the sidecar a
//  RAW+JPEG pair uses, a corrupt photoshoot.json never overwritten, Unicode paths, true skip notes, Lightroom's
//  RAW+JPEG handling) and Update finals: finals.json records what LightTable exported, each final is current, stale or
//  unknown, and only stale finals LightTable made are exported again. Commands go to a recording runner unless a test
//  says it runs the real lightcraft-cli (never the app). Every folder is a fake one in a temporary folder and every
//  image is generated, except one test that uses a copy of the one approved real CR2 (LT_RAW_SAMPLE, or
//  ~/LightTable-samples/lt-raw-sample/5DM39758.CR2) and is skipped without it. The plugin's Lua runs with the stock `lua`.
//

import XCTest
import ImageIO
import UniformTypeIdentifiers

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var commands: [[String]] = []
    /// Originals whose render fails, by file name.
    var failing: Set<String> = []

    /// Writes the -o file it is given, as the real CLI would; runs nothing.
    var runner: LightCraft.Runner {
        { [self] executable, arguments in
            lock.withLock { commands.append([executable] + arguments) }
            if arguments.count > 1, failing.contains(URL(fileURLWithPath: arguments[1]).lastPathComponent) {
                return ConnectionTest.Output(status: 1, stderr: "render failed")
            }
            if let at = arguments.firstIndex(of: "-o") { try? Data("new".utf8).write(to: URL(fileURLWithPath: arguments[at + 1])) }
            return ConnectionTest.Output(status: 0)
        }
    }

    var rendered: [String] { commands.compactMap { $0.count > 2 && $0[1] == "render" ? URL(fileURLWithPath: $0[2]).lastPathComponent : nil } }
}

@MainActor
final class AlphaFortySixTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    private var plugin: URL { repo.appending(path: "tools/lightroom/LightTable.lrdevplugin", directoryHint: .isDirectory) }

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha46-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        guard let root else { return }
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
    private func file(_ url: URL, _ text: String = "x", modified: TimeInterval? = nil) throws -> URL {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        if let modified { try touch(url, modified) }
        return url
    }

    private func touch(_ url: URL, _ seconds: TimeInterval) throws {
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: seconds)], ofItemAtPath: url.path)
    }

    private let adobe = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
        <rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" crs:Version="15.0" \
        crs:Exposure2012="+0.50"/></rdf:RDF></x:xmpmeta>
        """
    private let metadataOnly = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
        <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/"><xmp:Rating>3</xmp:Rating></rdf:Description></rdf:RDF></x:xmpmeta>
        """

    // MARK: Part 1, item 3: the sidecar of the file that makes the final

    func testTheRawsOwnSidecarIsUsedAndTheResultSaysWhichWhenThereAreSeveral() async throws {
        let dump = try folder("Photo Dump/Neon/2026-11-14"), finals = try folder("Finals/Neon/Finals")
        let jpeg = try file(dump.appending(path: "IMG_1.JPG")), raw = try file(dump.appending(path: "IMG_1.CR2"))
        // As LightCraft writes them for a pair: the raw owns IMG_1.xmp, the JPEG writes IMG_1.JPG.xmp. The JPEG's own is
        // unreadable here, to show it is not the one checked for the raw's final.
        try file(dump.appending(path: "IMG_1.xmp"), LightCraftSidecarFixture.edited)
        try file(dump.appending(path: "IMG_1.JPG.xmp"), "not xmp at all")
        let recorder = Recorder()
        let export = FinalsExport()
        await export.run([jpeg, raw], finals: finals, settings: LightCraftSettings(), runner: recorder.runner, exists: { _ in true })
        XCTAssertEqual(export.failures, [])
        XCTAssertEqual(recorder.rendered, ["IMG_1.CR2"])
        XCTAssertEqual(LightCraft.sidecar(of: raw)?.lastPathComponent, "IMG_1.xmp", "what LightCraft's render reads for the raw")
        XCTAssertEqual(export.notes, ["IMG_1.CR2: edits from IMG_1.xmp, IMG_1.JPG.xmp not used",
                                      "IMG_1.JPG skipped: IMG_1.CR2 makes the final"])
        XCTAssertEqual(export.summary, "Exported 1, 2 noted")
        // Bytes no render writes, so a re-export that replaced IMG_1.jpg would show.
        let first = finals.appending(path: "IMG_1.jpg")
        try file(first, "the first final")

        // Only the JPEG's own sidecar there: the raw has no edits, and the result says the JPEG's was not used.
        try fm.removeItem(at: dump.appending(path: "IMG_1.xmp"))
        try file(dump.appending(path: "IMG_1.JPG.xmp"), LightCraftSidecarFixture.edited)
        await export.run([raw], finals: finals, settings: LightCraftSettings(), runner: recorder.runner, exists: { _ in true })
        // No-overwrite: each re-export lands on the next free number, and says so.
        XCTAssertEqual(export.notes, ["IMG_1.CR2: no sidecar of its own, IMG_1.JPG.xmp not used",
                                      "IMG_1.CR2 was exported as IMG_1-2.jpg: IMG_1.jpg was taken"])
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "the first final")

        // One sidecar alone says nothing extra about sidecars.
        try fm.removeItem(at: dump.appending(path: "IMG_1.JPG.xmp"))
        try file(dump.appending(path: "IMG_1.xmp"), LightCraftSidecarFixture.edited)
        await export.run([raw], finals: finals, settings: LightCraftSettings(), runner: recorder.runner, exists: { _ in true })
        XCTAssertEqual(export.notes, ["IMG_1.CR2 was exported as IMG_1-3.jpg: IMG_1.jpg was taken"])
        XCTAssertEqual(export.summary, "Exported 1, 1 noted")
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "the first final")
    }

    // MARK: Part 1, item 4: an unreadable record is never overwritten

    func testACorruptPhotoshootJSONIsNeverOverwrittenByLinkingACatalog() throws {
        let shootFolder = try folder("Finals/Neon")
        let url = try file(shootFolder.appending(path: PhotoshootRecord.fileName), "{ \"name\": \"Neon\", broken")
        let before = try Data(contentsOf: url)
        XCTAssertEqual(PhotoshootRecord.linkLightroomCatalog("/Users/me/Neon.lrcat", in: shootFolder),
                       "The Lightroom catalog couldn't be recorded: photoshoot.json can't be read, so it was left as it is.")
        XCTAssertEqual(try Data(contentsOf: url), before, "byte for byte as it was")
        XCTAssertEqual(PhotoshootRecord.linkLightroomCatalog(nil, in: shootFolder),
                       "The Lightroom catalog couldn't be recorded: photoshoot.json can't be read, so it was left as it is.")
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    func testEveryReadMergeWriteRefusesAnUnreadableFileAndStillWritesAMissingOrEmptyOne() throws {
        let shootFolder = try folder("Finals/Neon")
        let picks = try file(shootFolder.appending(path: PhotoshootPicks.fileName), "not json")
        XCTAssertThrowsError(try PhotoshootPicks.set(["a.jpg"], picked: true, stage: .editing, in: shootFolder, photoshoot: "id", originals: "/d")) {
            XCTAssertEqual($0.localizedDescription, "picks.json can't be read, so it was left as it is")
        }
        XCTAssertEqual(try String(contentsOf: picks, encoding: .utf8), "not json")
        try file(picks, "")
        XCTAssertNoThrow(try PhotoshootPicks.set(["a.jpg"], picked: true, stage: .editing, in: shootFolder, photoshoot: "id", originals: "/d"),
                         "an empty file holds nothing to lose")
        let fresh = try folder("Finals/Other")
        XCTAssertNoThrow(try PhotoshootPicks.set(["a.jpg"], picked: true, stage: .editing, in: fresh, photoshoot: "id", originals: "/d"))
    }

    // MARK: Part 1, item 5: Unicode paths

    func testTheHandOffCarriesTheCatalogComposedAndDecomposed() async throws {
        let shootFolder = try folder("Finals/Neon"), dump = try folder("Photo Dump/Neon")
        let raw = try file(dump.appending(path: "IMG_1.CR2"))
        let pointer = root.appending(path: "Application Support/LightTable/lightroom-handoff.txt")
        let decomposed = "/Users/me/Pictures/Cafe\u{301}/Cafe\u{301}.lrcat"
        let record = Lightroom.Photoshoot(name: "Neon", id: "ID", finals: shootFolder.path, folder: shootFolder, catalog: decomposed)
        _ = await Lightroom.send([raw], workingCopy: dump, photoshoot: record, pointer: pointer, app: "Adobe Lightroom Classic",
                                 runner: Recorder().runner, exists: { _ in true })
        let lines = try String(contentsOf: pointer, encoding: .utf8).components(separatedBy: "\n")
        XCTAssertTrue(lines.contains("catalog=/Users/me/Pictures/Caf\u{e9}/Caf\u{e9}.lrcat"), "composed (NFC) \(lines)")
        XCTAssertTrue(lines.contains { $0.unicodeScalars.elementsEqual("catalogNFD=\(decomposed)".unicodeScalars) }, "and decomposed (NFD)")
        XCTAssertTrue(lines.contains("version=2"), "an alpha 45 plugin still reads it")
    }

    // MARK: Part 1, item 6: a true note for a JPEG skipped for its raw

    func testTheSkippedJPEGsNoteIsTrueWhenItsRawDidNotExport() async throws {
        let dump = try folder("Photo Dump/Neon/2026-11-14"), finals = try folder("Finals/Neon/Finals")
        let jpeg = try file(dump.appending(path: "IMG_1.JPG")), raw = try file(dump.appending(path: "IMG_1.CR2"))
        let recorder = Recorder()
        recorder.failing = ["IMG_1.CR2"]
        let export = FinalsExport()
        await export.run([jpeg, raw], finals: finals, settings: LightCraftSettings(), runner: recorder.runner, exists: { _ in true })
        XCTAssertEqual(export.notes, ["IMG_1.JPG skipped with IMG_1.CR2, which did not export"])
        XCTAssertEqual(export.failures, [.init(name: "IMG_1.CR2", reason: "render failed")])
        XCTAssertEqual(export.summary, "Exported 0, 1 noted, 1 failed")

        // Stopped before the raw was reached: it did not export either.
        let other = try file(dump.appending(path: "IMG_2.JPG"))
        let stopping = FinalsExport()
        let plain = Recorder().runner
        let stopper: LightCraft.Runner = { executable, arguments in
            await MainActor.run { stopping.stop() }
            return await plain(executable, arguments)
        }
        await stopping.run([jpeg, other, raw], finals: finals, settings: LightCraftSettings(), runner: stopper, exists: { _ in true })
        XCTAssertEqual(stopping.notes, ["IMG_1.JPG skipped with IMG_1.CR2, which did not export"])
        XCTAssertEqual(stopping.summary, "Stopped. Exported 1, 1 noted, 1 not started")
    }

    // MARK: Part 2: finals.json

    func testFinalsJSONRoundTripsKeepingUnknownKeysAndItsVersion() throws {
        let shootFolder = try folder("Finals/Neon")
        let url = try file(shootFolder.appending(path: FinalsRecord.fileName), """
            {"version": 1, "photoshoot": "id-1", "future": {"x": 1},
             "finals": {"IMG_9.jpg": {"original": "2026-11-14/IMG_9.JPG", "kept": true, "originalSize": 1, "originalModified": 2,
             "edits": "none", "exported": "2026-11-16T10:00:00Z", "engine": "lightcraft-cli", "finalSize": 3, "finalModified": 4,
             "source": "lighttable"}}}
            """)
        let record = FinalRecord(original: "2026-11-14/IMG_1.CR2", originalStamp: FileStamp(size: 25_000_000, modified: 1_700_000_000.25),
                                 sidecar: "2026-11-14/IMG_1.xmp", sidecarStamp: FileStamp(size: 4825, modified: 1_700_000_100.5),
                                 edits: .lightCraft, exported: Date(timeIntervalSince1970: 1_700_000_200), engine: "lightcraft-cli",
                                 finalStamp: FileStamp(size: 9_000_000, modified: 1_700_000_200.125), source: .lightTable)
        try FinalsRecord.write(["IMG_1.jpg": record], in: shootFolder, photoshoot: "id-1")
        let read = FinalsRecord.read(in: shootFolder)
        XCTAssertFalse(read.newer)
        XCTAssertEqual(read.records["IMG_1.jpg"], record)
        XCTAssertEqual(read.records["IMG_9.jpg"]?.original, "2026-11-14/IMG_9.JPG", "the earlier entry kept")
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(json["version"] as? Int, 1)
        XCTAssertNotNil(json["future"], "unknown top-level keys kept")
        XCTAssertEqual(((json["finals"] as? [String: Any])?["IMG_9.jpg"] as? [String: Any])?["kept"] as? Bool, true, "unknown entry keys kept")

        // Rewriting an entry keeps that entry's own unknown keys.
        var again = record
        again.engine = "lightcraft-cli 2"
        var raw = try XCTUnwrap(json["finals"] as? [String: Any])
        raw["IMG_1.jpg"] = (raw["IMG_1.jpg"] as? [String: Any] ?? [:]).merging(["note": "mine"]) { $1 }
        var whole = json
        whole["finals"] = raw
        try JSONSerialization.data(withJSONObject: whole).write(to: url)
        try FinalsRecord.write(["IMG_1.jpg": again], in: shootFolder, photoshoot: "id-1")
        let after = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(((after["finals"] as? [String: Any])?["IMG_1.jpg"] as? [String: Any])?["note"] as? String, "mine")
        XCTAssertEqual(FinalsRecord.read(in: shootFolder).records["IMG_1.jpg"]?.engine, "lightcraft-cli 2")
    }

    func testAFinalsJSONFromANewerLightTableIsReadAsNothingAndNeverRewritten() throws {
        let shootFolder = try folder("Finals/Neon")
        let url = try file(shootFolder.appending(path: FinalsRecord.fileName), #"{"version": 2, "finals": {}}"#)
        XCTAssertTrue(FinalsRecord.read(in: shootFolder).newer)
        XCTAssertThrowsError(try FinalsRecord.write([:], in: shootFolder, photoshoot: "id"))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), #"{"version": 2, "finals": {}}"#)
    }

    // MARK: Part 2: which app holds the edits (read only)

    func testWhichAppHoldsTheEdits() throws {
        let dump = try folder("Photo Dump/Neon")
        let lc = try file(dump.appending(path: "A.xmp"), LightCraftSidecarFixture.edited)
        let crs = try file(dump.appending(path: "B.xmp"), adobe)
        let both = try file(dump.appending(path: "C.xmp"), LightCraftSidecarFixture.edited.replacingOccurrences(
            of: "<lc:flag>none</lc:flag>", with: "<lc:flag>none</lc:flag><crs:Exposure2012 xmlns:crs=\"http://ns.adobe.com/camera-raw-settings/1.0/\">+1.0</crs:Exposure2012>"))
        let plain = try file(dump.appending(path: "D.xmp"), metadataOnly)
        let broken = try file(dump.appending(path: "E.xmp"), "not xmp")
        let bytes = try [lc, crs, both, plain, broken].map { try Data(contentsOf: $0) }
        XCTAssertEqual(LightCraft.editApp(lc), .lightCraft)
        XCTAssertEqual(LightCraft.editApp(crs), .lightroom)
        XCTAssertEqual(LightCraft.editApp(both), .lightCraft, "LightCraft's own settings first, as LightCraft reads them")
        XCTAssertEqual(LightCraft.editApp(plain), .none)
        XCTAssertEqual(LightCraft.editApp(nil), .none)
        XCTAssertEqual(LightCraft.editApp(broken), .lightCraft, "exported through LightCraft, which then refuses it with its sentence")
        XCTAssertEqual(try [lc, crs, both, plain, broken].map { try Data(contentsOf: $0) }, bytes, "never written")
    }

    // MARK: Part 2: current, stale, unknown

    private struct Shoot {
        let folder: URL
        let dump: URL
        let finals: URL
        var place: FinalsExport.Place { .init(shootFolder: folder, workingCopy: dump, photoshoot: "id-1") }
    }

    private func shoot() throws -> Shoot {
        Shoot(folder: try folder("Finals/Neon"), dump: try folder("Photo Dump/Neon"), finals: try folder("Finals/Neon/Finals"))
    }

    private func statuses(_ s: Shoot) -> [String: FinalStatus] {
        FinalsSync.statuses(finalsFolder: s.finals, workingCopy: s.dump, records: FinalsRecord.read(in: s.folder).records)
    }

    func testAFinalIsCurrentUntilItsOriginalOrEditsChange() async throws {
        let s = try shoot()
        let a = try file(s.dump.appending(path: "2026-11-14/IMG_1.JPG"), "a", modified: 1000)
        let b = try file(s.dump.appending(path: "2026-11-14/IMG_2.JPG"), "b", modified: 1000)
        let c = try file(s.dump.appending(path: "2026-11-14/IMG_3.JPG"), "c", modified: 1000)
        try file(s.dump.appending(path: "2026-11-14/IMG_2.xmp"), LightCraftSidecarFixture.edited, modified: 1000)
        let export = FinalsExport()
        await export.run([a, b, c], finals: s.finals, settings: LightCraftSettings(), runner: Recorder().runner, exists: { _ in true },
                         record: s.place)
        XCTAssertEqual(statuses(s).mapValues(\.state), ["IMG_1.jpg": .current, "IMG_2.jpg": .current, "IMG_3.jpg": .current])
        XCTAssertEqual(FinalsRecord.read(in: s.folder).records["IMG_2.jpg"]?.edits, .lightCraft)
        XCTAssertEqual(FinalsRecord.read(in: s.folder).records["IMG_2.jpg"]?.sidecar, "2026-11-14/IMG_2.xmp")

        try touch(a, 2000)                                                                 // the original changed
        try touch(s.dump.appending(path: "2026-11-14/IMG_2.xmp"), 2000)                     // S2: re-saved, same settings: still current
        try file(s.dump.appending(path: "2026-11-14/IMG_3.xmp"), LightCraftSidecarFixture.edited)  // edits made since
        XCTAssertEqual(statuses(s).mapValues(\.state), ["IMG_1.jpg": .stale, "IMG_2.jpg": .current, "IMG_3.jpg": .stale])
        XCTAssertEqual(statuses(s)["IMG_1.jpg"]?.original, a)
        XCTAssertTrue(statuses(s).values.allSatisfy(\.madeByLightTable))

        // A final replaced by something else since is no longer LightTable's.
        try file(s.finals.appending(path: "IMG_1.jpg"), "made elsewhere", modified: 3000)
        XCTAssertEqual(statuses(s)["IMG_1.jpg"]?.madeByLightTable, false)
        XCTAssertEqual(statuses(s)["IMG_1.jpg"]?.state, .unknown, "newer than its original and edits: not judged")
    }

    func testAFinalNotMadeByLightTableIsUnknownOrStaleByTime() throws {
        let s = try shoot()
        try file(s.dump.appending(path: "2026-11-14/IMG_1.CR2"), "raw", modified: 1000)
        try file(s.dump.appending(path: "2026-11-14/IMG_1.JPG"), "jpeg", modified: 1000)
        try file(s.dump.appending(path: "2026-11-14/IMG_1.xmp"), adobe, modified: 1000)
        try file(s.dump.appending(path: "2026-11-14/IMG_2.JPG"), "b", modified: 1000)
        try file(s.finals.appending(path: "IMG_1.jpg"), "from Lightroom", modified: 1500)
        try file(s.finals.appending(path: "IMG_2.jpg"), "from somewhere", modified: 1500)
        try file(s.finals.appending(path: "Cover.jpg"), "no original", modified: 1500)
        var found = statuses(s)
        XCTAssertEqual(found.mapValues(\.state), ["IMG_1.jpg": .unknown, "IMG_2.jpg": .unknown, "Cover.jpg": .unknown])
        XCTAssertEqual(found["IMG_1.jpg"]?.original?.lastPathComponent, "IMG_1.CR2", "the raw of a pair")
        XCTAssertNil(found["Cover.jpg"]?.original)
        try touch(s.dump.appending(path: "2026-11-14/IMG_1.xmp"), 2000)   // edited in Lightroom after its export
        found = statuses(s)
        XCTAssertEqual(found["IMG_1.jpg"]?.state, .stale)
        XCTAssertEqual(found["IMG_1.jpg"]?.madeByLightTable, false)
        XCTAssertEqual(found["IMG_2.jpg"]?.state, .unknown)
    }

    // MARK: Part 2: Update finals

    func testUpdateFinalsReExportsOnlyStaleFinalsAndLeavesOthersAlone() async throws {
        let s = try shoot()
        let day = s.dump.appending(path: "2026-11-14")
        let originals = try (1...4).map { try file(day.appending(path: "IMG_\($0).JPG"), "\($0)", modified: 1000) }
        try file(day.appending(path: "IMG_5.CR2"), "raw", modified: 1000)
        try file(day.appending(path: "IMG_5.xmp"), adobe, modified: 1000)
        try file(day.appending(path: "IMG_6.JPG"), "6", modified: 1000)
        let recorder = Recorder()
        let first = FinalsExport()
        await first.run(originals, finals: s.finals, settings: LightCraftSettings(), runner: recorder.runner, exists: { _ in true }, record: s.place)
        XCTAssertEqual(first.summary, "Exported 4")
        try file(s.finals.appending(path: "IMG_5.jpg"), "from Lightroom", modified: 1500)    // made by the plugin
        try file(s.finals.appending(path: "IMG_6.jpg"), "from elsewhere", modified: 1500)    // made by hand
        let before = try fm.contentsOfDirectory(atPath: s.finals.path).sorted()
        let untouched = try ["IMG_2.jpg", "IMG_5.jpg", "IMG_6.jpg"].map { try Data(contentsOf: s.finals.appending(path: $0)) }

        try file(day.appending(path: "IMG_1.xmp"), LightCraftSidecarFixture.edited)  // IMG_1 edited in LightCraft since
        try touch(originals[2], 2000)                                              // IMG_3's original changed
        try file(day.appending(path: "IMG_4.xmp"), metadataOnly)                   // IMG_4: a sidecar with no edits
        try touch(day.appending(path: "IMG_5.xmp"), 2000)                           // IMG_5 edited in Lightroom since
        try touch(day.appending(path: "IMG_6.JPG"), 2000)                           // IMG_6's original newer than its final

        let update = FinalsExport()
        let count = recorder.rendered.count
        await update.update(finals: s.finals, place: s.place, only: nil, settings: LightCraftSettings(), runner: recorder.runner, exists: { _ in true })
        XCTAssertEqual(Array(recorder.rendered.dropFirst(count)), ["IMG_1.JPG", "IMG_3.JPG"], "only the stale finals LightTable made (S2: IMG_4's sidecar has no settings, so it is no change)")
        XCTAssertEqual(update.failures, [])
        XCTAssertEqual(update.notes, [
            "1 final made in Lightroom is out of date: in Lightroom choose Library › Plug-in Extras › Export LightTable collection to Finals",
            "IMG_6.jpg wasn't made by LightTable, so it was left as it is",
        ])
        XCTAssertEqual(update.summary, "Exported 2, 2 noted")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: s.finals.path).sorted(), (before + ["IMG_1.jpg.bak", "IMG_3.jpg.bak"]).sorted(),
                       "nothing removed; only the two replaced finals' .bak copies added")
        XCTAssertEqual(try ["IMG_2.jpg", "IMG_5.jpg", "IMG_6.jpg"].map { try Data(contentsOf: s.finals.appending(path: $0)) }, untouched)
        XCTAssertEqual(statuses(s).filter { $0.value.madeByLightTable }.mapValues(\.state),
                       ["IMG_1.jpg": .current, "IMG_2.jpg": .current, "IMG_3.jpg": .current, "IMG_4.jpg": .current])
        let records = FinalsRecord.read(in: s.folder).records
        XCTAssertEqual(records["IMG_5.jpg"]?.source, .unknown, "finals LightTable did not make are recorded as such")
        XCTAssertEqual(records["IMG_5.jpg"]?.edits, .lightroom)
        XCTAssertEqual(records["IMG_6.jpg"]?.source, .unknown)

        // Nothing stale now but the two it may not touch; with only a checked final, only that one is looked at.
        let again = FinalsExport()
        let mark = recorder.rendered.count
        await again.update(finals: s.finals, place: s.place, only: ["IMG_2.jpg"], settings: LightCraftSettings(), runner: recorder.runner,
                           exists: { _ in true })
        XCTAssertEqual(recorder.rendered.count, mark)
        XCTAssertEqual(again.summary, "Every final is up to date.")
        XCTAssertEqual(FinalsSync.staleCount(statuses(s), only: nil), 2)
        XCTAssertEqual(FinalsSync.staleCount(statuses(s), only: ["IMG_2.jpg"]), 0)
    }

    func testStopPressedWhileUpdateFinalsPlansExportsNothing() async throws {
        let s = try shoot()
        let day = s.dump.appending(path: "2026-11-14")
        let originals = [try file(day.appending(path: "IMG_1.JPG"), "1", modified: 1000)]
        let recorder = Recorder()
        let first = FinalsExport()
        await first.run(originals, finals: s.finals, settings: LightCraftSettings(), runner: recorder.runner, exists: { _ in true }, record: s.place)
        try touch(originals[0], 2000)   // stale now
        let count = recorder.rendered.count
        let update = FinalsExport()
        let run = Task { await update.update(finals: s.finals, place: s.place, only: nil, settings: LightCraftSettings(), runner: recorder.runner, exists: { _ in true }) }
        await Task.yield()   // update() starts and awaits its plan
        update.stop()   // the plan has not come back yet: the main actor is ours until the next await
        await run.value
        XCTAssertEqual(recorder.rendered.count, count, "a Stop during planning means nothing is replaced")
        XCTAssertEqual(update.summary, "Stopped. Nothing was exported.")
        XCTAssertFalse(update.running)
    }

    func testUpdateFinalsSaysSoWhenThereIsNoFinalsFolderOrCLI() async throws {
        let s = try shoot()
        let update = FinalsExport()
        await update.update(finals: nil, place: s.place, only: nil, settings: LightCraftSettings(), runner: Recorder().runner, exists: { _ in true })
        XCTAssertEqual(update.summary, "This photoshoot names no Finals folder. Nothing was exported.")
        await update.update(finals: s.finals, place: s.place, only: nil, settings: LightCraftSettings(), runner: Recorder().runner, exists: { _ in false })
        XCTAssertEqual(update.summary, LightCraft.missing("lightcraft-cli", at: LightCraftSettings().cli))
    }

    // MARK: Part 2: the real CLI (headless, generated images, copies in the temporary folder)

    func testTheRealCLIUpdatesAStaleFinalAndLeavesACurrentOneAlone() async throws {
        let cli = LightCraftSettings().cli
        try XCTSkipUnless(fm.isExecutableFile(atPath: cli), "lightcraft-cli is not installed")
        let s = try shoot()
        let day = s.dump.appending(path: "2026-11-14")
        try fm.createDirectory(at: day, withIntermediateDirectories: true)
        let a = day.appending(path: "IMG_1.JPG"), b = day.appending(path: "IMG_2.JPG")
        try generateJPEG(at: a, width: 96, height: 64)
        try generateJPEG(at: b, width: 96, height: 64)
        let real = { (path: String) in FileManager.default.fileExists(atPath: path) }
        let first = FinalsExport()
        await first.run([a, b], finals: s.finals, settings: LightCraftSettings(), runner: LightCraft.process, exists: real, record: s.place)
        XCTAssertEqual(first.summary, "Exported 2", "\(first.failures)")
        let inode = { (name: String) in try self.fm.attributesOfItem(atPath: s.finals.appending(path: name).path)[.systemFileNumber] as? Int }
        let (oneBefore, twoBefore) = (try inode("IMG_1.jpg"), try inode("IMG_2.jpg"))
        let unedited = try meanBrightness(s.finals.appending(path: "IMG_1.jpg"))

        try file(day.appending(path: "IMG_1.xmp"), LightCraftSidecarFixture.edited)
        XCTAssertEqual(statuses(s).mapValues(\.state), ["IMG_1.jpg": .stale, "IMG_2.jpg": .current])
        let update = FinalsExport()
        await update.update(finals: s.finals, place: s.place, only: nil, settings: LightCraftSettings(), runner: LightCraft.process, exists: real)
        XCTAssertEqual(update.summary, "Exported 1", "\(update.failures)")
        XCTAssertNotEqual(try inode("IMG_1.jpg"), oneBefore, "the stale final replaced")
        XCTAssertEqual(try inode("IMG_2.jpg"), twoBefore, "the current final untouched")
        XCTAssertGreaterThan(abs(try meanBrightness(s.finals.appending(path: "IMG_1.jpg")) - unedited), 1, "now with the LightCraft edit")
        XCTAssertEqual(statuses(s).mapValues(\.state), ["IMG_1.jpg": .current, "IMG_2.jpg": .current])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: s.finals.path).sorted(), ["IMG_1.jpg", "IMG_1.jpg.bak", "IMG_2.jpg"],
                       "no hidden file left; the replaced final kept as a .bak")
    }

    func testTheRealCLIUpdatesAStaleFinalFromARealCR2() async throws {
        let cli = LightCraftSettings().cli
        try XCTSkipUnless(fm.isExecutableFile(atPath: cli), "lightcraft-cli is not installed")
        let s = try shoot()
        let day = try folder("Photo Dump/Neon/2026-06-25")
        let raw = try rawSample(named: "IMG_1.CR2", in: day)
        let real = { (path: String) in FileManager.default.fileExists(atPath: path) }
        let first = FinalsExport()
        await first.run([raw], finals: s.finals, settings: LightCraftSettings(), runner: LightCraft.process, exists: real, record: s.place)
        XCTAssertEqual(first.summary, "Exported 1", "\(first.failures)")
        try file(day.appending(path: "IMG_1.xmp"), LightCraftSidecarFixture.edited)
        XCTAssertEqual(statuses(s)["IMG_1.jpg"]?.state, .stale)
        let update = FinalsExport()
        await update.update(finals: s.finals, place: s.place, only: nil, settings: LightCraftSettings(), runner: LightCraft.process, exists: real)
        XCTAssertEqual(update.summary, "Exported 1", "\(update.failures)")
        XCTAssertEqual(statuses(s)["IMG_1.jpg"]?.state, .current)
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(try XCTUnwrap(CGImageSourceCreateWithURL(s.finals.appending(path: "IMG_1.jpg") as CFURL, nil)), 0, nil) as? [CFString: Any])
        XCTAssertEqual([(props[kCGImagePropertyPixelWidth] as? Int) ?? 0, (props[kCGImagePropertyPixelHeight] as? Int) ?? 0].max(), 5760, "full size")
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

    // Item 1
    func testThePluginEndsAThrowInOneSentenceAndCatchesARenderThrow() throws {
        let add = try String(contentsOf: plugin.appending(path: "AddSelection.lua"), encoding: .utf8)
        let export = try String(contentsOf: plugin.appending(path: "ExportToFinals.lua"), encoding: .utf8)
        for text in [add, export] {
            XCTAssertFalse(text.contains("LrTasks.startAsyncTask("), "never a bare task with no failure handler")
            XCTAssertTrue(text.contains("LrFunctionContext.postAsyncTaskWithContext(title"))
            XCTAssertTrue(text.contains("context:addFailureHandler("))
            XCTAssertTrue(text.contains("Finals.stopped("))
        }
        XCTAssertTrue(export.contains("LrTasks.pcall(function() return rendition:waitForRender() end)"), "not plain pcall: it yields")
        XCTAssertTrue(export.contains("if temporary then Finals.removeFolder(temporary) end"), "its own empty folder cleaned on a throw")
        for text in [add, export] {
            let lines = text.components(separatedBy: "\n")
            for call in ["postAsyncTaskWithContext", "LrTasks.pcall", "isVirtualCopy"] {
                for (at, line) in lines.enumerated() where line.contains(call) && !line.trimmingCharacters(in: .whitespaces).hasPrefix("--") {
                    XCTAssertTrue(lines[max(0, at - 4)..<at].contains { $0.contains("-- VERIFY:") }, "\(call) has a VERIFY note above it")
                }
            }
        }
        let out = try lua("""
            local Finals = require 'Finals'
            print(Finals.stopped('The export', 'Disk full.  '))
            print(Finals.stopped('Adding the selection', nil))
            """)
        XCTAssertEqual(out, """
            The export stopped because Lightroom reported a problem: Disk full.
            Adding the selection stopped because Lightroom reported a problem: no reason given.

            """)
    }

    // Item 2
    func testAMasterAndItsVirtualCopyMakeOneFinalTheSameWayEveryTime() throws {
        let out = try lua("""
            local Finals = require 'Finals'
            local function show(paths, copies)
              local plan = Finals.plan(paths, copies)
              local parts = {}
              for _, i in ipairs(plan.export) do parts[#parts + 1] = 'export ' .. i .. ' ' .. (copies[i].name or '') end
              for _, n in ipairs(plan.notes) do parts[#parts + 1] = 'note ' .. n end
              for _, r in ipairs(plan.refused) do parts[#parts + 1] = 'refused ' .. r end
              print(table.concat(parts, ' | '))
            end
            local p = '/d/2026-11-14/IMG_1.CR2'
            show({ p, p, p }, { { virtual = false, name = '' }, { virtual = true, name = 'Copy 2' }, { virtual = true, name = 'Copy 1' } })
            show({ p, p, p }, { { virtual = true, name = 'Copy 1' }, { virtual = true, name = 'Copy 2' }, { virtual = false, name = '' } })
            show({ p, p }, { { virtual = false, name = '' }, { virtual = false, name = '' } })
            """)
        XCTAssertEqual(out, """
            export 3 Copy 1 | note IMG_1.CR2 (virtual copy "Copy 2") skipped: IMG_1.CR2 (virtual copy "Copy 1") makes the final | note IMG_1.CR2 (master) skipped: IMG_1.CR2 (virtual copy "Copy 1") makes the final
            export 1 Copy 1 | note IMG_1.CR2 (virtual copy "Copy 2") skipped: IMG_1.CR2 (virtual copy "Copy 1") makes the final | note IMG_1.CR2 (master) skipped: IMG_1.CR2 (virtual copy "Copy 1") makes the final
            export 1  | note IMG_1.CR2 (master) skipped: IMG_1.CR2 (master) makes the final

            """)
    }

    // Items 5 and 7
    /// A Lua string literal of the exact UTF-8 bytes: process arguments are normalised on the way, which would hide
    /// the difference between the two forms.
    private func luaBytes(_ text: String) -> String {
        "\"" + text.utf8.map { "\\\($0)" }.joined() + "\""
    }

    func testThePluginMatchesACatalogAndAnExportFolderWrittenInEitherUnicodeForm() throws {
        let finals = try folder("Finals/Caf\u{e9}")
        let (nfc, nfd) = ("/Users/me/Caf\u{e9}.lrcat", "/Users/me/Cafe\u{301}.lrcat")
        XCTAssertNotEqual(Array(nfc.utf8), Array(nfd.utf8))
        let finalsNFC = finals.path.precomposedStringWithCanonicalMapping, finalsNFD = finals.path.decomposedStringWithCanonicalMapping
        XCTAssertNotEqual(Array(finalsNFC.utf8), Array(finalsNFD.utf8))
        let out = try lua("""
            local Handoff = require 'Handoff'
            local Finals = require 'Finals'
            local nfc, nfd = \(luaBytes(nfc)), \(luaBytes(nfd))
            local h = Handoff.parse('version=2\\ncollection=A (LightTable)\\ncatalog=' .. nfc .. '\\ncatalogNFD=' .. nfd .. '\\nfile=/x\\n')
            print(Handoff.catalogProblem(h, nfd))
            print(Handoff.catalogProblem(h, nfc))
            print(Handoff.catalogProblem(h, '/Users/me/Other.lrcat') ~= nil)
            local old = Handoff.parse('version=2\\ncollection=A (LightTable)\\ncatalog=' .. nfc .. '\\nfile=/x\\n')
            print(Handoff.catalogProblem(old, nfc))
            -- Lightroom hands back the rendered path with the folder name decomposed.
            local finalsNFC, finalsNFD = \(luaBytes(finalsNFC)), \(luaBytes(finalsNFD))
            local temporary = Finals.temporaryFolder(finalsNFC, '1-2')
            os.execute("mkdir '" .. temporary .. "'")
            local f = io.open(temporary .. '/IMG_1.jpg', 'w') f:write('new') f:close()
            print(Finals.place(Finals.temporaryFolder(finalsNFD, '1-2') .. '/IMG_1.jpg', temporary, finalsNFC) ~= nil)
            print(Finals.place('/elsewhere/.lighttable-export-9-9/IMG_2.jpg', temporary, finalsNFC))
            print(Finals.removeFolder(temporary))
            print(Finals.jpegQuality == 1)
            """)
        XCTAssertEqual(out, """
            nil
            nil
            true
            nil
            true
            nil\tIMG_2.jpg was written outside LightTable's export folder, so it was left there
            true
            true

            """)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path), ["IMG_1.jpg"])
    }

    // Item 7
    func testANonEmptyHiddenExportFolderIsKept() throws {
        let finals = try folder("Finals")
        let out = try lua("""
            local Finals = require 'Finals'
            local temporary = Finals.temporaryFolder(arg[2], 'left')
            os.execute("mkdir '" .. temporary .. "'")
            local f = io.open(temporary .. '/IMG_1.jpg', 'w') f:write('unplaced') f:close()
            print(Finals.removeFolder(temporary))
            """, [finals.path])
        XCTAssertEqual(out, "false\n")
        XCTAssertEqual(try String(contentsOf: finals.appending(path: ".lighttable-export-left/IMG_1.jpg"), encoding: .utf8), "unplaced")
    }

    // Item 6 (plugin side)
    func testThePluginsSkipNoteIsTrueEitherWay() throws {
        let out = try lua("""
            local Finals = require 'Finals'
            local plan = Finals.plan({ '/d/IMG_1.JPG', '/d/IMG_1.CR2' })
            for _, s in ipairs(plan.skipped) do
              print(s.rawPath, Finals.skipNote(s.name, s.raw, true))
              print(Finals.skipNote(s.name, s.raw, false))
            end
            print(#plan.notes, #plan.export)
            """)
        XCTAssertEqual(out, """
            /d/IMG_1.CR2\tIMG_1.JPG skipped: IMG_1.CR2 makes the final
            IMG_1.JPG skipped with IMG_1.CR2, which did not export
            0\t1

            """)
    }

    // Item 8
    func testAddingARawAndItsCameraJPEGAddsOnlyTheRawWithANote() throws {
        let day = try folder("Photo Dump/2026-11-14")
        try file(day.appending(path: "IMG_7.CR2"))
        let out = try lua("""
            local Finals = require 'Finals'
            local plan = Finals.addPlan({ '/d/IMG_1.JPG', '/d/IMG_1.CR2', '/d/IMG_2.JPG', '/e/IMG_1.JPG' })
            for _, p in ipairs(plan.add) do print('add', p) end
            for _, n in ipairs(plan.notes) do print('note', n) end
            local exists = function(p) local f = io.open(p, 'r') if f then f:close() return true end return false end
            print(Finals.rawSibling(arg[2] .. '/IMG_7.JPG', exists), Finals.rawSibling(arg[2] .. '/IMG_8.JPG', exists))
            """, [day.path])
        XCTAssertEqual(out, """
            add\t/d/IMG_1.CR2
            add\t/d/IMG_2.JPG
            add\t/e/IMG_1.JPG
            note\tIMG_1.JPG left out: Lightroom keeps it with IMG_1.CR2, which makes the final
            IMG_7.CR2\tnil

            """)
        let add = try String(contentsOf: plugin.appending(path: "AddSelection.lua"), encoding: .utf8)
        XCTAssertTrue(add.contains("Finals.addPlan(present)"))
        XCTAssertTrue(add.contains("for _, path in ipairs(plan.add) do"))
        XCTAssertTrue(add.contains("Finals.rawSibling(path, isFile)"), "a JPEG Lightroom refuses beside its raw is a note")
    }

    // MARK: Helpers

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

    private func meanBrightness(_ url: URL) throws -> Double {
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil)), 0, nil))
        let (w, h) = (64, 64)
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try XCTUnwrap(CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sum = 0
        for i in stride(from: 0, to: pixels.count, by: 4) { sum += Int(pixels[i]) + Int(pixels[i + 1]) + Int(pixels[i + 2]) }
        return Double(sum) / Double(w * h * 3)
    }
}
