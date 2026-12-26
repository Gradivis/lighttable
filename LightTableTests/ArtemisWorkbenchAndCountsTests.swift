//
//  ArtemisWorkbenchAndCountsTests.swift
//  LightTableTests
//
//  MCP-RAWWB (set_raw_workbench) and MCP-COUNTS (get_library_counts), from Artemis's side of the bridge. Fake folders
//  under a unique temporary folder, an in-memory switch and persona store, no Keychain. Nothing is deleted.
//

import XCTest

@MainActor
final class ArtemisWorkbenchAndCountsTests: XCTestCase {
    private var root: URL!
    private var values: ArtemisSwitches.Values!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableArtemisWorkbench/\(UUID().uuidString)", directoryHint: .isDirectory)
        for folder in [root.appending(path: "Photography/Fixture Studio"), root.appending(path: "Bench"), root.appending(path: "Elsewhere/Neon 04")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        values = ArtemisSwitches.Values()
    }

    // MARK: Set-up

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(root.appending(path: "Photography/Fixture Studio"))
        p.photoDumpFolder = FolderRef(root.appending(path: "Bench"))
        registry.update(p)
        let library = Library(persist: false, showDemo: false, personas: registry,
                              places: StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)")))
        library.artemisWorkbenchPlace = { _ in nil }
        return library
    }

    @discardableResult
    private func make(_ library: Library, _ name: String, workbench: Bool = true) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: name, kind: .portfolio, persona: p, client: nil, places: library.places))
        var shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        if !workbench {
            // As an older photoshoot that was never given one.
            try JSONFile.write(RecordStore.url(PhotoshootRecord.fileName, in: shoot.folder), version: PhotoshootRecord.currentVersion) { old in
                var out = old
                out["photoDumpPath"] = ""
                return out
            }
            library.reloadPhotoshoots()
            shoot = try XCTUnwrap(library.photoshoot(shoot.id))
            XCTAssertEqual(shoot.record.photoDumpPath, "")
        }
        return shoot
    }

    private func registry(_ library: Library) throws -> ToolRegistry {
        try ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: values)).makeRegistry()
    }

    private func run(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async throws -> ToolResult { try await registry.tools[name]!.run(a) }

    private func refused(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async -> String? {
        do { _ = try await run(registry, name, a); return nil } catch let error as ToolError { return error.message } catch { return "\(error)" }
    }

    private func args(_ shoot: Photoshoot, _ folder: URL) -> [String: JSON] {
        ["photoshoot": .string(ArtemisTools.id(of: shoot)), "folder": .string(folder.path)]
    }

    private var neon: URL { root.appending(path: "Elsewhere/Neon 04", directoryHint: .isDirectory) }

    // MARK: set_raw_workbench

    func testCataloguedAsAWriteThatMayAskBehindTheIngestSwitch() throws {
        let tools = try registry(library()).tools
        XCTAssertEqual(tools["set_raw_workbench"]?.mayNeedConfirmation, true)
        XCTAssertTrue(ArtemisTools.ingestToolNames.contains("set_raw_workbench"))
    }

    func testSwitchOffAsksAndChangesNothingThenDoItSetsItAndIngestNoLongerRefuses() async throws {
        let library = library()
        let shoot = try make(library, "Nova Nights 04", workbench: false)
        let registry = try registry(library)
        let record = RecordStore.url(PhotoshootRecord.fileName, in: shoot.folder)
        let before = try Data(contentsOf: record)
        guard case let .needsConfirmation(pending) = try await run(registry, "set_raw_workbench", args(shoot, neon)) else { return XCTFail("ran without asking") }
        XCTAssertTrue(pending.summary.contains("Nova Nights 04"), pending.summary)
        XCTAssertEqual(try Data(contentsOf: record), before)
        XCTAssertEqual(library.photoshoot(shoot.id)?.record.photoDumpPath, "")
        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        XCTAssertEqual(library.photoshoot(shoot.id)?.record.photoDumpPath, neon.standardizedFileURL.path)
        // A copy of the record was kept, and the folder itself was neither made nor touched.
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: shoot.folder.path).contains { $0.hasPrefix("photoshoot.json.before-raw-workbench-") })
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: neon.path), [])
        let card = root.appending(path: "Card")
        try fm.createDirectory(at: card, withIntermediateDirectories: true)
        XCTAssertNoThrow(try library.artemisIngestCheck(try XCTUnwrap(library.photoshoot(shoot.id)), from: card))
    }

    func testSwitchOnSetsItAtOnce() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let shoot = try make(library, "Bay Red", workbench: false)
        guard case let .ok(out) = try await run(try registry(library), "set_raw_workbench", args(shoot, neon)) else { return XCTFail("asked") }
        XCTAssertEqual(out["originals_folder"]?.stringValue, neon.standardizedFileURL.path)
        XCTAssertEqual(library.photoshoot(shoot.id)?.record.photoDumpPath, neon.standardizedFileURL.path)
    }

    func testRefusals() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let has = try make(library, "Has One")
        let bare = try make(library, "Randoms", workbench: false)
        let registry = try registry(library)
        let hasOne = await refused(registry, "set_raw_workbench", args(has, neon))
        XCTAssertTrue(hasOne?.contains("already") == true, hasOne ?? "ran")
        let missing = await refused(registry, "set_raw_workbench", args(bare, root.appending(path: "Nowhere")))
        XCTAssertTrue(missing?.contains("no folder") == true, missing ?? "ran")
        // Inside a photoshoot's own folder, and holding another photoshoot's RAW Workbench folder.
        let inside = await refused(registry, "set_raw_workbench", args(bare, has.folder.appending(path: "Finals")))
        XCTAssertNotNil(inside)
        let holding = await refused(registry, "set_raw_workbench", args(bare, root.appending(path: "Bench")))
        XCTAssertTrue(holding?.contains("Has One") == true, holding ?? "ran")
        let relative = await refused(registry, "set_raw_workbench", ["photoshoot": .string(ArtemisTools.id(of: bare)), "folder": "Elsewhere/Neon 04"])
        XCTAssertNotNil(relative)
        XCTAssertEqual(library.photoshoot(bare.id)?.record.photoDumpPath, "")
    }

    func testDoItRefusesWhenOneWasSetSince() async throws {
        let library = library()
        let shoot = try make(library, "Red Lamp Detail", workbench: false)
        let registry = try registry(library)
        _ = try await run(registry, "set_raw_workbench", args(shoot, neon))
        let other = root.appending(path: "Elsewhere/Other")
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        try library.artemisSetWorkbench(shoot, other)
        let problem = await library.confirmArtemisRequest()
        XCTAssertTrue(problem?.contains("already") == true, problem ?? "done")
        XCTAssertEqual(library.photoshoot(shoot.id)?.record.photoDumpPath, other.standardizedFileURL.path)
    }

    // MARK: AUTO-RAWWB (an ingest makes the missing RAW Workbench folder)

    /// A photoshoot with no RAW Workbench folder and nothing where New Photoshoot would put one: the folder it was made
    /// with is moved aside (never deleted) and photoshoot.json's record of it cleared.
    private func bare(_ library: Library, _ name: String) throws -> Photoshoot {
        let shoot = try make(library, name)
        let made = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        let aside = root.appending(path: "Aside/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: aside, withIntermediateDirectories: true)
        try fm.moveItem(at: made, to: aside.appending(path: made.lastPathComponent))
        try JSONFile.write(RecordStore.url(PhotoshootRecord.fileName, in: shoot.folder), version: PhotoshootRecord.currentVersion) { old in
            var out = old
            out["photoDumpPath"] = ""
            return out
        }
        library.reloadPhotoshoots()
        return try XCTUnwrap(library.photoshoot(shoot.id))
    }

    /// The persona has no folder of its own: its photoshoots go in <location>/<persona name>.
    private func locationLibrary() throws -> (Library, URL) {
        let library = library()
        var p = try XCTUnwrap(library.personas.persona("fx-studio"))
        p.photoDumpFolder = nil
        library.personas.update(p)
        let drive = root.appending(path: "Volumes/RAW Workbench", directoryHint: .isDirectory)
        try fm.createDirectory(at: drive, withIntermediateDirectories: true)
        XCTAssertNil(library.places.setRawWorkbench(drive, isNetwork: { _ in false }))
        return (library, drive)
    }

    private func card() throws -> (URL, [URL]) {
        let card = root.appending(path: "Card-\(UUID().uuidString)", directoryHint: .isDirectory)
        var files: [URL] = []
        for n in 1...2 {
            let url = card.appending(path: String(format: "DCIM/100TEST/IMG_%04d.CR2", n))
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((0..<(20_000 + n)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ n) }).write(to: url)
            files.append(url)
        }
        return (card, files)
    }

    func testIngestMakesTheMissingFolderRecordsItAndCopiesWithNoQuestion() async throws {
        let library = library()
        let shoot = try bare(library, "Nova Nights 04")
        let expected = root.appending(path: "Bench/Nova Nights 04", directoryHint: .isDirectory)
        let (card, files) = try card()
        XCTAssertNoThrow(try library.artemisIngestCheck(shoot, from: card))
        XCTAssertFalse(fm.fileExists(atPath: expected.path), "the check makes nothing")
        let job = try XCTUnwrap(library.startIngest(files, from: card, into: shoot), library.ingestRefusal ?? "refused")
        XCTAssertTrue(PhotoshootPlan.isFolder(expected))
        XCTAssertEqual(library.photoshoot(shoot.id)?.record.photoDumpPath, expected.standardizedFileURL.path)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: shoot.folder.path).contains { $0.hasPrefix("photoshoot.json.before-raw-workbench-") })
        await job.finished()
        XCTAssertEqual(job.result?.copied.count, 2)
    }

    func testArtemisIngestMakesItToo() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let shoot = try bare(library, "Bay Red")
        let (card, _) = try card()
        guard case .ok = try await run(try registry(library), "ingest", ["photoshoot": .string(ArtemisTools.id(of: shoot)), "source_path": .string(card.path)]) else {
            return XCTFail("asked")
        }
        XCTAssertEqual(library.photoshoot(shoot.id)?.record.photoDumpPath, root.appending(path: "Bench/Bay Red").standardizedFileURL.path)
        await library.ingestJob(for: shoot)?.finished()
    }

    func testOnTheLocationThePersonaFolderIsMadeToo() throws {
        let (library, drive) = try locationLibrary()
        let shoot = try bare(library, "Rooftops")
        let persona = drive.appending(path: "Fixture Studio", directoryHint: .isDirectory)
        try fm.moveItem(at: persona, to: root.appending(path: "Aside/Fixture Studio \(UUID().uuidString)"))
        let after = try library.makeWorkbench(for: shoot)
        XCTAssertEqual(after.record.photoDumpPath, persona.appending(path: "Rooftops").standardizedFileURL.path)
        XCTAssertTrue(PhotoshootPlan.isFolder(persona.appending(path: "Rooftops")))
    }

    func testDriveNotAttachedIsSaidPlainlyAndNothingIsMade() throws {
        let library = library()
        let shoot = try bare(library, "Harbour")
        // As a drive that is not attached: a path with no folder, and no bookmark to find it elsewhere.
        let drive = root.appending(path: "Volumes/RAW Workbench", directoryHint: .isDirectory)
        var p = try XCTUnwrap(library.personas.persona("fx-studio"))
        var missing = FolderRef(drive.appending(path: "Fixture Studio"))
        missing.bookmark = nil
        p.photoDumpFolder = missing
        library.personas.update(p)
        let (card, files) = try card()
        XCTAssertNil(library.startIngest(files, from: card, into: shoot))
        let refusal = try XCTUnwrap(library.ingestRefusal)
        XCTAssertTrue(refusal.contains("Attach it"), refusal)
        XCTAssertTrue(refusal.contains("Nothing was copied"), refusal)
        XCTAssertFalse(fm.fileExists(atPath: drive.path), "nothing made where the drive would be")
        XCTAssertEqual(library.photoshoot(shoot.id)?.record.photoDumpPath, "")
        XCTAssertThrowsError(try library.artemisIngestCheck(shoot, from: card))
    }

    func testAFolderOfThatNameBelongingToAnotherPhotoshootIsNeverTaken() throws {
        let library = library()
        let shoot = try bare(library, "Nova Nights")
        let holder = try bare(library, "Holder")
        let taken = root.appending(path: "Bench/Nova Nights", directoryHint: .isDirectory)
        try fm.createDirectory(at: taken, withIntermediateDirectories: false)
        try library.artemisSetWorkbench(holder, taken)
        let before = try fm.contentsOfDirectory(atPath: taken.path)
        let (card, files) = try card()
        XCTAssertNil(library.startIngest(files, from: card, into: shoot))
        let refusal = try XCTUnwrap(library.ingestRefusal)
        XCTAssertTrue(refusal.contains("Holder"), refusal)
        XCTAssertEqual(library.photoshoot(shoot.id)?.record.photoDumpPath, "")
        XCTAssertEqual(library.photoshoot(holder.id)?.record.photoDumpPath, taken.standardizedFileURL.path)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: taken.path), before)
    }

    func testAnUnclaimedFolderOfThatNameIsNotTakenOverEither() throws {
        let library = library()
        let shoot = try make(library, "Randoms", workbench: false)
        let (card, files) = try card()
        XCTAssertNil(library.startIngest(files, from: card, into: shoot))
        XCTAssertTrue(library.ingestRefusal?.contains("already there") == true, library.ingestRefusal ?? "ran")
        XCTAssertEqual(library.photoshoot(shoot.id)?.record.photoDumpPath, "")
    }

    // MARK: get_library_counts

    func testCountsComeFromTheRecordsAndFolderListings() async throws {
        let library = library()
        let a = try make(library, "Neon A")
        _ = try make(library, "Neon B")
        // Two originals (a raw and a JPEG) and one removed; a video; two finals; a collage and its recipe.
        let stamp = "2026-12-09T10:00:00Z"
        func row(_ removed: Bool = false) -> [String: Any] {
            var r: [String: Any] = ["sha256": "x", "size": 1, "mtime": stamp, "ingested": stamp]
            if removed { r["removed"] = stamp }
            return r
        }
        try JSONFile.write(RecordStore.url(OriginalsIndex.fileName, in: a.folder), version: 1) { _ in
            ["photoshoot": a.record.id, "originals": ["d/A.RAF": row(), "d/A.JPG": row(), "d/B.RAF": row(true)]]
        }
        try JSONFile.write(VideosIndex.url(in: a.folder), version: 1) { _ in ["photoshoot": a.record.id, "videos": ["Videos/c.mov": row()]] }
        let finals = URL(fileURLWithPath: a.record.finalsPath)
        for name in ["A.jpg", "C.jpg"] { try Data([1]).write(to: finals.appending(path: name)) }
        try Data([1]).write(to: Collages.folder(in: a.folder).appending(path: "pair.jpg"))
        try Data([1]).write(to: Collages.folder(in: a.folder).appending(path: "pair.jpg" + CollageFiles.recipeSuffix))

        guard case let .ok(out) = try await run(try registry(library), "get_library_counts", [:]) else { return XCTFail("asked") }
        XCTAssertEqual(out["photoshoots"]?["total"], 2)
        XCTAssertEqual(out["photoshoots"]?["archived"], 0)
        XCTAssertEqual(out["originals"]?["total"], 2)
        XCTAssertEqual(out["originals"]?["raws"], 1)
        XCTAssertEqual(out["videos"], 1)
        XCTAssertEqual(out["finals"]?["total"], 2)
        XCTAssertEqual(out["finals"]?["finals"], 2)
        XCTAssertEqual(out["collages"], 1)
        XCTAssertEqual(out["not_counted"], .object([:]))
        XCTAssertEqual(try registry(library).tools["get_library_counts"]?.mayNeedConfirmation, false)
    }

    func testAnUnchangedIndexIsNotReadAgain() throws {
        let cache = LibraryCounts.Cache()
        let url = root.appending(path: "index.json")
        try Data("{}".utf8).write(to: url)
        var reads = 0
        let read: (URL) -> [String: OriginalEntry]? = { _ in reads += 1; return [:] }
        _ = cache.rows(url, read: read)
        _ = cache.rows(url, read: read)
        XCTAssertEqual(reads, 1)
        try Data("{ }".utf8).write(to: url)
        _ = cache.rows(url, read: read)
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(cache.rows(root.appending(path: "none.json"), read: read), [])
    }
}
