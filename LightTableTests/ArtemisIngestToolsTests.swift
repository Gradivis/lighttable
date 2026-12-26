//
//  ArtemisIngestToolsTests.swift
//  LightTableTests
//
//  MCP slice 1 (lt-mcp1): create_photoshoot, ingest and get_job, behind Settings › Artemis › "Allow Artemis to ingest
//  and back up" (off until the user turns it on). Off, the two write tools only ask (needs_confirmation) and change
//  nothing on disk; on, they run. Fake folders under a unique temporary folder, an in-memory switch and persona
//  store, no Keychain; partial copies an ingest gives up are moved to a stand-in Trash. Nothing is deleted.
//

import XCTest

@MainActor
final class ArtemisIngestToolsTests: XCTestCase {
    private var root: URL!
    private var trash: URL!
    private var values: ArtemisSwitches.Values!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableArtemisIngest/\(UUID().uuidString)", directoryHint: .isDirectory)
        trash = root.appending(path: "Stand-in Trash", directoryHint: .isDirectory)
        for folder in [trash!, root.appending(path: "Photography/Fixture Studio"), root.appending(path: "Photography/Bare Studio"),
                       root.appending(path: "Bench"), root.appending(path: "Elsewhere")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        values = ArtemisSwitches.Values()
        Ingest.chunk = 1 << 20
    }

    override func tearDownWithError() throws {
        Ingest.chunk = 4 << 20
        // Nothing is removed here.
    }

    // MARK: Set-up

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(root.appending(path: "Photography/Fixture Studio"))
        p.photoDumpFolder = FolderRef(root.appending(path: "Bench"))
        registry.update(p)
        // A persona with no RAW Workbench folder, and no RAW Workbench location set.
        var bare = registry.add(name: "Bare Studio", id: "bare")
        bare.finalsFolder = FolderRef(root.appending(path: "Photography/Bare Studio"))
        registry.update(bare)
        return Library(persist: false, showDemo: false, personas: registry,
                       places: StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)")))
    }

    private var seams: IngestSeams {
        var s = IngestSeams()
        s.freeSpace = { _ in nil }
        s.discard = { [trash] url in try? FileManager.default.moveItem(at: url, to: trash!.appending(path: UUID().uuidString + "-" + url.lastPathComponent)) }
        return s
    }

    private func registry(_ library: Library, seams: IngestSeams? = nil) throws -> ToolRegistry {
        // Review fix: on the Library, so Do It's ingest uses them too.
        library.artemisIngestSeams = seams ?? self.seams
        let tools = ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: values))
        return try tools.makeRegistry()
    }

    private func ok(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async throws -> [String: JSON] {
        guard case let .ok(out) = try await registry.tools[name]!.run(a) else { throw ToolError("\(name) asked instead of running") }
        return try XCTUnwrap(out.objectValue)
    }

    private func asks(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async throws -> PendingItem? {
        guard case let .needsConfirmation(pending) = try await registry.tools[name]!.run(a) else { return nil }
        return pending
    }

    private func refused(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async -> String? {
        do { _ = try await registry.tools[name]!.run(a); return nil } catch let error as ToolError { return error.message } catch { return "\(error)" }
    }

    /// Every file and folder under the fake Mac's folder with its bytes, to show nothing changed.
    private func disk() throws -> [String: Data] {
        var out: [String: Data] = [:]
        for case let path as String in fm.enumerator(atPath: root.path) ?? NSEnumerator() {
            let url = root.appending(path: path)
            var dir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &dir), !dir.boolValue { out[path] = try Data(contentsOf: url) } else { out[path] = Data() }
        }
        return out
    }

    private func bytes(_ n: Int, seed: Int) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ seed) }) }

    @discardableResult
    private func card(_ name: String, _ files: [String: Data]) throws -> URL {
        let card = root.appending(path: name, directoryHint: .isDirectory)
        for (path, data) in files {
            let url = card.appending(path: path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        return card
    }

    private func create(_ registry: ToolRegistry, _ name: String = "Rooftops", persona: String = "fx-studio", kind: String = "portfolio",
                        originals: String? = nil) async throws -> [String: JSON] {
        var a: [String: JSON] = ["persona": .string(persona), "name": .string(name), "kind": .string(kind)]
        if let originals { a["originals_folder"] = .string(originals) }
        return try await ok(registry, "create_photoshoot", a)
    }

    private func shoot(_ library: Library, _ id: JSON?) throws -> Photoshoot {
        try XCTUnwrap(library.photoshoots.first { .string(ArtemisTools.id(of: $0)) == id })
    }

    private func number(_ json: JSON?) -> Double? { if case let .number(n)? = json { return n }; return nil }

    // MARK: The switch

    func testTheIngestSwitchIsOffUntilTurnedOn() {
        XCTAssertTrue(PreferencesStore.keys.contains(ArtemisSwitches.ingestKey), "kept in preferences.json beside the other two")
        XCTAssertFalse(ArtemisSwitches(preferences: PreferencesStore(folder: nil)).ingest, "a fresh store reads off")
        let switches = ArtemisSwitches(values: values)
        XCTAssertFalse(switches.ingest)
        values.set[ArtemisSwitches.ingestKey] = true
        XCTAssertTrue(switches.ingest, "positive control: read again on every call")
        let store = PreferencesStore(folder: nil)
        store.set(true, forKey: ArtemisSwitches.ingestKey)
        XCTAssertFalse(ArtemisSwitches(preferences: store).ingest, "dormant in the app: no setting turns it on")
    }

    func testTheCatalogueHasTheThreeToolsAndOnlyTheWritesMayAsk() throws {
        let tools = try registry(library()).tools
        for name in ArtemisTools.ingestToolNames { XCTAssertNotNil(tools[name], name) }
        XCTAssertEqual(tools["create_photoshoot"]?.mayNeedConfirmation, true)
        XCTAssertEqual(tools["ingest"]?.mayNeedConfirmation, true)
        XCTAssertEqual(tools["get_job"]?.mayNeedConfirmation, false)
    }

    func testSwitchOffCreateAsksAndChangesNothingThenDoItMakesIt() async throws {
        let library = library()
        let registry = try registry(library)
        let before = try disk()
        let pending = try await asks(registry, "create_photoshoot", ["persona": "fx-studio", "name": "Rooftops", "kind": "portfolio"])
        XCTAssertNotNil(pending, "switch off: it asks")
        XCTAssertEqual(library.artemisRequest?.id, pending?.id)
        XCTAssertEqual(try disk(), before, "nothing written while it waits")
        XCTAssertTrue(library.photoshoots.isEmpty)

        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        let made = try XCTUnwrap(library.photoshoots.first)
        XCTAssertEqual(made.record.photoDumpPath, root.appending(path: "Bench/Rooftops").path)
        XCTAssertNotEqual(try disk(), before, "positive control: the same comparison sees Do It's folders")
    }

    func testDoItRefusesWhenTheFoldersChangedSinceTheQuestion() async throws {
        let library = library()
        let registry = try registry(library)
        let pending = try await asks(registry, "create_photoshoot", ["persona": "fx-studio", "name": "Rooftops", "kind": "portfolio"])
        XCTAssertTrue(pending?.summary.contains("Bench/Rooftops") == true, pending?.summary ?? "ran")
        var persona = try XCTUnwrap(library.personas.persona("fx-studio"))
        persona.photoDumpFolder = FolderRef(root.appending(path: "Elsewhere"))
        library.personas.update(persona)
        let before = try disk()
        let problem = await library.confirmArtemisRequest()
        XCTAssertTrue(problem?.contains("have changed since the assistant asked") == true, problem ?? "made")
        XCTAssertEqual(try disk(), before, "nothing made where the question did not say")
        XCTAssertTrue(library.photoshoots.isEmpty)
    }

    func testDoItChecksTheOriginalsFolderPlaceAgain() async throws {
        let library = library()
        let registry = try registry(library)
        let elsewhere = root.appending(path: "Elsewhere")
        // A stand-in for RawWorkbench.refusal (no real iCloud or network folder): Elsewhere is fine when Artemis asks.
        var synced = false
        library.artemisWorkbenchPlace = { synced && $0.lastPathComponent == "Elsewhere" ? RawWorkbench.iCloudRefusal : nil }
        let pending = try await asks(registry, "create_photoshoot", ["persona": "fx-studio", "name": "Rooftops", "kind": "portfolio",
                                                                     "originals_folder": .string(elsewhere.appending(path: "Rooftops RAW").path)])
        XCTAssertNotNil(pending)
        // Between the question and Do It, the folder starts syncing to iCloud.
        synced = true
        let before = try disk()
        let problem = await library.confirmArtemisRequest()
        XCTAssertTrue(problem?.contains(RawWorkbench.iCloudRefusal) == true, problem ?? "made")
        XCTAssertEqual(try disk(), before, "nothing made")
        XCTAssertTrue(library.photoshoots.isEmpty)
        // And at ask time too.
        let asked = await refused(registry, "create_photoshoot", ["persona": "fx-studio", "name": "Dunes", "kind": "portfolio",
                                                                   "originals_folder": .string(elsewhere.appending(path: "Dunes RAW").path)])
        XCTAssertTrue(asked?.contains(RawWorkbench.iCloudRefusal) == true, asked ?? "asked")
        // Positive control: once it is not synced, the same Do It makes it.
        synced = false
        _ = try await asks(registry, "create_photoshoot", ["persona": "fx-studio", "name": "Rooftops", "kind": "portfolio",
                                                           "originals_folder": .string(elsewhere.appending(path: "Rooftops RAW").path)])
        let made = await library.confirmArtemisRequest()
        XCTAssertNil(made)
        XCTAssertEqual(library.photoshoots.first?.record.photoDumpPath, elsewhere.appending(path: "Rooftops RAW").path)
    }

    func testDoItTakesOnlyTheRequestWhoseQuestionWasShown() {
        let library = library()
        var first = ArtemisRequest(id: "A", summary: "Assistant asks A.", action: .removeBackupDestination(id: "a"))
        first.asked = Date().addingTimeInterval(-ArtemisRequest.lifetime - 1)
        XCTAssertNil(library.ask(first))
        let second = ArtemisRequest(id: "B", summary: "Assistant asks B.", action: .removeBackupDestination(id: "b"))
        XCTAssertNil(library.ask(second), "an expired request may be replaced")
        XCTAssertNil(library.takeArtemisRequest(id: "A"), "Do It on A's text does not take B")
        XCTAssertEqual(library.artemisRequest?.id, "B", "B still waits, to be asked about with its own text")
        XCTAssertEqual(library.takeArtemisRequest(id: "B")?.id, "B", "positive control: B's own Do It takes it")
        XCTAssertNil(library.artemisRequest)
    }

    func testSwitchOnCreateRunsWithoutAsking() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let out = try await create(try registry(library))
        XCTAssertNil(library.artemisRequest, "nothing asked")
        XCTAssertEqual(out["name"], "Rooftops")
        XCTAssertEqual(try shoot(library, out["photoshoot"]).record.name, "Rooftops")
    }

    func testSwitchOffIngestAsksAndCopiesNothingThenDoItCopies() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let opened = Counter()
        var counted = seams
        counted.opened = { _ in opened.add() }
        let registry = try registry(library, seams: counted)
        let id = try await create(registry)["photoshoot"]
        let source = try card("Card", ["DCIM/IMG_0001.CR2": bytes(200_001, seed: 1), "DCIM/IMG_0002.CR2": bytes(200_002, seed: 2)])
        values.set[ArtemisSwitches.ingestKey] = false
        let before = try disk()

        let pending = try await asks(registry, "ingest", ["photoshoot": id!, "source_path": .string(source.path)])
        XCTAssertNotNil(pending, "switch off: it asks")
        XCTAssertNil(library.ingestJob(for: try shoot(library, id)), "no job while it waits")
        XCTAssertEqual(try disk(), before, "nothing copied while it waits")

        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        let job = try XCTUnwrap(library.ingestJob(for: try shoot(library, id)))
        await job.finished()
        XCTAssertEqual(job.result?.copied.count, 2)
        XCTAssertGreaterThan(opened.count, 0, "Do It's ingest ran through the test's seams, not the real ones")
        XCTAssertNotEqual(try disk(), before, "positive control: the same comparison sees Do It's copies")
    }

    // MARK: create_photoshoot

    func testCreateSetsOriginalsAtCreationAndMakesTheWorkbenchFolder() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let out = try await create(try registry(library))
        let bench = root.appending(path: "Bench/Rooftops")
        XCTAssertTrue(PhotoshootPlan.isFolder(bench), "the RAW Workbench folder is made with it")
        XCTAssertEqual(out["originals_folder"], .string(bench.path))
        let made = try shoot(library, out["photoshoot"])
        let record = try XCTUnwrap(PhotoshootRecord.read(made.folder.appending(path: PhotoshootRecord.fileName)))
        XCTAssertEqual(record.photoDumpPath, bench.path, "Originals set at creation, in photoshoot.json")
        XCTAssertFalse(record.photoDumpPath.isEmpty)
        // FIN3: no gallery is made or linked at creation.
        XCTAssertEqual(record.galleries, [])
        XCTAssertTrue(library.galleries.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: URL(fileURLWithPath: record.finalsPath).appending(path: Gallery.sidecarName).path))
        XCTAssertTrue(try XCTUnwrap(try registry(library).tools["create_photoshoot"]).description.contains("No gallery is made or linked"))
    }

    func testCreateTakesAnOriginalsFolderAndMakesIt() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let chosen = root.appending(path: "Elsewhere/Rooftops RAW")
        let out = try await create(try registry(library), originals: chosen.path)
        XCTAssertTrue(PhotoshootPlan.isFolder(chosen))
        XCTAssertEqual(try shoot(library, out["photoshoot"]).record.photoDumpPath, chosen.path)
        XCTAssertFalse(PhotoshootPlan.isFolder(root.appending(path: "Bench/Rooftops")), "the default is not made as well")
    }

    func testCreateRefusesAPortfolioWithNoOriginalsAndWritesNothing() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let registry = try registry(library)
        let before = try disk()
        let refusal = await refused(registry, "create_photoshoot", ["persona": "bare", "name": "Dunes", "kind": "portfolio"])
        XCTAssertTrue(refusal?.contains("Bare Studio's RAW Workbench folder") == true, refusal ?? "made")
        XCTAssertEqual(try disk(), before, "nothing written: no photoshoot.json with an empty photoDumpPath")
        XCTAssertTrue(library.photoshoots.isEmpty)
        // Positive control: the same persona with an originals folder is made, and the comparison sees it.
        _ = try await create(registry, "Dunes", persona: "bare", originals: root.appending(path: "Elsewhere/Dunes").path)
        XCTAssertNotEqual(try disk(), before)
    }

    func testAnOriginalsFolderIsRefusedInsideProtectedPlacesAndOnACard() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let registry = try registry(library)
        _ = try await create(registry)
        let backup = root.appending(path: "Backup Drive", directoryHint: .isDirectory)
        try fm.createDirectory(at: backup, withIntermediateDirectories: false)
        _ = library.places.addBackup(name: "Backup Drive", root: FolderRef(backup))
        let card = root.appending(path: "Card", directoryHint: .isDirectory)
        try fm.createDirectory(at: card, withIntermediateDirectories: false)
        library.artemisIsRemovable = { [card] in Library.isInside($0.path, card.path) }
        let before = try disk()
        for (path, reason) in [("Photography/Fixture Studio/Rooftops/RAW", "inside the photoshoot \u{201C}Rooftops\u{201D}'s own folder"),
                               ("Photography/Bare Studio/RAW", "inside a Finals folder"),
                               ("Bench/Rooftops/RAW", "inside the photoshoot \u{201C}Rooftops\u{201D}'s RAW Workbench folder"),
                               ("Backup Drive/RAW", "inside the backup destination \u{201C}Backup Drive\u{201D}"),
                               ("Card/RAW", "on a card or other removable disk")] {
            let refusal = await refused(registry, "create_photoshoot", ["persona": "fx-studio", "name": "Second", "kind": "portfolio",
                                                                        "originals_folder": .string(root.appending(path: path).path)])
            XCTAssertTrue(refusal?.contains(reason) == true, "\(path): \(refusal ?? "made")")
        }
        XCTAssertEqual(try disk(), before, "nothing made")
        // Positive control: a place outside all of them is taken.
        _ = try await create(registry, "Second", originals: root.appending(path: "Elsewhere/Second RAW").path)
        XCTAssertNotEqual(try disk(), before)
    }

    func testADanglingLinkWhereTheWorkbenchFolderGoesMakesNothing() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let registry = try registry(library)
        try fm.createSymbolicLink(at: root.appending(path: "Bench/Rooftops"), withDestinationURL: root.appending(path: "Nowhere/Rooftops"))
        let before = try disk()
        let refusal = await refused(registry, "create_photoshoot", ["persona": "fx-studio", "name": "Rooftops", "kind": "portfolio"])
        XCTAssertTrue(refusal?.contains("Something is already at") == true, refusal ?? "made")
        XCTAssertEqual(try disk(), before, "nothing made: no half-made photoshoot")
        XCTAssertFalse(fm.fileExists(atPath: root.appending(path: "Photography/Fixture Studio/Rooftops").path))
        // Positive control: another name, with nothing in its way, is made.
        _ = try await create(registry, "Dunes")
        XCTAssertNotEqual(try disk(), before)
    }

    func testCreateRefusesAFolderThatIsThere() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let registry = try registry(library)
        try fm.createDirectory(at: root.appending(path: "Photography/Fixture Studio/Taken"), withIntermediateDirectories: false)
        let before = try disk()
        let taken = await refused(registry, "create_photoshoot", ["persona": "fx-studio", "name": "Taken", "kind": "portfolio"])
        XCTAssertTrue(taken?.contains("\"Taken\" is already there") == true, taken ?? "made")
        try fm.createDirectory(at: root.appending(path: "Elsewhere/Used"), withIntermediateDirectories: false)
        let before2 = try disk()
        let used = await refused(registry, "create_photoshoot", ["persona": "fx-studio", "name": "Fresh", "kind": "portfolio",
                                                                 "originals_folder": .string(root.appending(path: "Elsewhere/Used").path)])
        XCTAssertTrue(used?.contains("is already there") == true, used ?? "made")
        XCTAssertEqual(try disk(), before2)
        XCTAssertNotEqual(before, before2, "positive control: the comparison sees a new folder")
        XCTAssertTrue(library.photoshoots.isEmpty)
    }

    // MARK: ingest

    func testIngestRefusesASourceInsideTheWorkingCopy() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let registry = try registry(library)
        let id = try await create(registry)["photoshoot"]
        let inside = root.appending(path: "Bench/Rooftops/Loose", directoryHint: .isDirectory)
        try fm.createDirectory(at: inside, withIntermediateDirectories: false)
        try bytes(1000, seed: 9).write(to: inside.appending(path: "IMG_0009.CR2"))
        let before = try disk()
        let refusal = await refused(registry, "ingest", ["photoshoot": id!, "source_path": .string(inside.path)])
        XCTAssertTrue(refusal?.contains("inside the photoshoot's RAW Workbench folder") == true, refusal ?? "started")
        let whole = await refused(registry, "ingest", ["photoshoot": id!, "source_path": .string(root.path)])
        XCTAssertTrue(whole?.contains("or holds it") == true, whole ?? "started")
        XCTAssertEqual(try disk(), before)
        XCTAssertNil(library.ingestJob(for: try shoot(library, id)))
        // Positive control: a card outside it starts.
        let source = try card("Card", ["IMG_0001.CR2": bytes(1000, seed: 1)])
        let out = try await ok(registry, "ingest", ["photoshoot": id!, "source_path": .string(source.path)])
        XCTAssertEqual(out["started"], true)
        await library.ingestJob(for: try shoot(library, id))?.finished()
    }

    func testIngestRefusesProtectedSourcesAndAHugeListing() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let registry = try registry(library)
        let id = try await create(registry)["photoshoot"]!
        _ = try await create(registry, "Dunes")
        let backup = root.appending(path: "Backup Drive", directoryHint: .isDirectory)
        try fm.createDirectory(at: backup, withIntermediateDirectories: false)
        _ = library.places.addBackup(name: "Backup Drive", root: FolderRef(backup))
        let big = try card("Big Card", Dictionary(uniqueKeysWithValues: (1...5).map { ("IMG_000\($0).CR2", bytes(100 + $0, seed: $0)) }))
        library.artemisSourceLimit = 3
        let before = try disk()
        for (path, reason) in [("Photography/Fixture Studio/Rooftops/Finals", "the photoshoot's own folder"),
                               ("Bench/Dunes", "the photoshoot \u{201C}Dunes\u{201D}'s RAW Workbench folder"),
                               ("Backup Drive", "the backup destination \u{201C}Backup Drive\u{201D}"),
                               ("Big Card", "holds more than 3 files and folders")] {
            let refusal = await refused(registry, "ingest", ["photoshoot": id, "source_path": .string(root.appending(path: path).path)])
            XCTAssertTrue(refusal?.contains(reason) == true, "\(path): \(refusal ?? "started")")
        }
        XCTAssertEqual(try disk(), before, "nothing copied")
        // Positive control: the same card within the limit starts.
        library.artemisSourceLimit = Library.maxSourceEntries
        let result = try await ingested(registry, library, id, big)
        XCTAssertEqual(number(result["copied"]), 5)
    }

    func testAStoppedRunFromAnotherCardKeepsItsResume() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let registry = try registry(library)
        let id = try await create(registry)["photoshoot"]!
        let folder = try shoot(library, id).folder
        var stopped = IngestJournal.Run(photoshoot: "x", card: "Other Card", source: root.appending(path: "Other Card").path, status: .stopped)
        stopped.rows = ["DCIM/IMG_0100.CR2": .init(state: .planned, card: "Other Card", size: 10, mtime: 0)]
        try IngestJournal.write(stopped, in: folder)
        let journal = try Data(contentsOf: IngestJournal.url(in: folder))
        let source = try card("Card", ["IMG_0001.CR2": bytes(6000, seed: 1)])
        let refusal = await refused(registry, "ingest", ["photoshoot": id, "source_path": .string(source.path)])
        XCTAssertTrue(refusal?.contains("An import from Other Card stopped") == true, refusal ?? "started")
        XCTAssertEqual(try Data(contentsOf: IngestJournal.url(in: folder)), journal, "its journal, and so its Resume, is kept")
        // Positive control: once that run is ended in LightTable, the same ingest starts.
        try IngestJournal.mark(.cancelled, message: nil, in: folder)
        XCTAssertNotEqual(try Data(contentsOf: IngestJournal.url(in: folder)), journal)
        let result = try await ingested(registry, library, id, source)
        XCTAssertEqual(number(result["copied"]), 1)
    }

    func testAStoppedRunFromAnotherCardOfTheSameNameAndPathKeepsItsResume() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        var cardB = seams
        cardB.volumeID = { _ in "CARD-B" }
        let registry = try registry(library, seams: cardB)
        let id = try await create(registry)["photoshoot"]!
        let folder = try shoot(library, id).folder
        let source = try card("EOS_DIGITAL", ["DCIM/IMG_0001.CR2": bytes(6000, seed: 1)])
        // Card A: the same label and path as card B, another volume UUID, stopped part way.
        var stopped = IngestJournal.Run(photoshoot: "x", card: Ingest.label(of: source), source: source.standardizedFileURL.path,
                                        status: .stopped, volume: "CARD-A")
        stopped.rows = ["DCIM/IMG_0100.CR2": .init(state: .planned, card: Ingest.label(of: source), size: 10, mtime: 0)]
        try IngestJournal.write(stopped, in: folder)
        let journal = try Data(contentsOf: IngestJournal.url(in: folder))
        let refusal = await refused(registry, "ingest", ["photoshoot": id, "source_path": .string(source.path)])
        XCTAssertTrue(refusal?.contains("An import from \(Ingest.label(of: source)) stopped") == true, refusal ?? "started")
        XCTAssertEqual(try Data(contentsOf: IngestJournal.url(in: folder)), journal, "card A's journal, and so its Resume, is kept")
        // Positive control: card A itself (its own UUID) is taken as the same card and starts.
        var cardA = seams
        cardA.volumeID = { _ in "CARD-A" }
        library.artemisIngestSeams = cardA
        let result = try await ingested(registry, library, id, source)
        XCTAssertEqual(number(result["copied"]), 1)
    }

    func testIngestStartsSaysFilesPlannedAndRefusesASecondStart() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let gate = Gate()
        defer { gate.open() } // a throw before the open below must not leave the copy thread waiting
        var paused = seams
        paused.beforeWrite = { _ in gate.wait() }
        let registry = try registry(library, seams: paused)
        let id = try await create(registry)["photoshoot"]
        let source = try card("Card", ["DCIM/IMG_0001.CR2": bytes(200_001, seed: 1), "DCIM/IMG_0002.CR2": bytes(200_002, seed: 2),
                                       "DCIM/IMG_0003.CR2": bytes(200_003, seed: 3), "DCIM/notes.txt": Data("not a photo".utf8)])
        let out = try await ok(registry, "ingest", ["photoshoot": id!, "source_path": .string(source.path)])
        XCTAssertEqual(out["started"], true)
        XCTAssertEqual(number(out["files_planned"]), 3, "photos only")
        XCTAssertEqual(out["photoshoot"], id)
        let again = await refused(registry, "ingest", ["photoshoot": id!, "source_path": .string(source.path)])
        XCTAssertTrue(again?.contains("An ingest into this photoshoot is running") == true, again ?? "started")
        gate.open()
        let job = try XCTUnwrap(library.ingestJob(for: try shoot(library, id)))
        await job.finished()
        XCTAssertEqual(job.result?.copied.count, 3)
    }

    // MARK: Dedupe

    func testSameNameSameBytesIsAlreadyThereAndSameNameOtherBytesIsAConflict() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let registry = try registry(library)
        let id = try await create(registry)["photoshoot"]
        let a = bytes(200_001, seed: 1), b = bytes(200_002, seed: 2), otherB = bytes(200_002, seed: 7)
        let first = try card("Round 1", ["DCIM/5DM04409.CR2": a, "DCIM/5DM04410.CR2": b])
        _ = try await ok(registry, "ingest", ["photoshoot": id!, "source_path": .string(first.path)])
        let shootNow = try shoot(library, id)
        await library.ingestJob(for: shootNow)?.finished()
        let index = OriginalsIndex.read(in: shootNow.folder)
        let kept = try XCTUnwrap(index.values.first { $0.name == "5DM04410.CR2" })
        let keptURL = URL(fileURLWithPath: shootNow.record.photoDumpPath).appending(path: kept.path)
        XCTAssertEqual(try Data(contentsOf: keptURL), b)

        // Round 2: one the same, one the same name with other bytes (same size), one new.
        let second = try card("Round 2", ["DCIM/5DM04409.CR2": a, "DCIM/5DM04410.CR2": otherB, "DCIM/5DM04411.CR2": bytes(200_003, seed: 3)])
        _ = try await ok(registry, "ingest", ["photoshoot": id!, "source_path": .string(second.path)])
        await library.ingestJob(for: shootNow)?.finished()
        let out = try await ok(registry, "get_job", ["photoshoot": id!])
        let result = try XCTUnwrap(out["result"]?.objectValue)
        XCTAssertEqual(number(result["copied"]), 1, "only the new file counts as copied")
        XCTAssertEqual(number(result["already_there"]?["count"]), 1)
        XCTAssertEqual(result["already_there"]?["names"], ["5DM04409.CR2"])
        XCTAssertEqual(number(result["conflicts"]?["count"]), 1, "same name, other bytes: a conflict, counted apart")
        XCTAssertEqual(result["conflicts"]?["names"]?.arrayValue?.first?["name"], "5DM04410.CR2")
        XCTAssertEqual(number(result["failed"]?["count"]), 0)
        XCTAssertEqual(number(result["not_reached"]), 0)
        XCTAssertEqual(try Data(contentsOf: keptURL), b, "the file in the shoot is unchanged, byte for byte")
        let keptAs = try XCTUnwrap(result["conflicts"]?["names"]?.arrayValue?.first?["kept_as"]?.stringValue)
        XCTAssertNotEqual(keptAs, kept.path)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: shootNow.record.photoDumpPath).appending(path: keptAs)), otherB,
                       "the card's file is copied beside it, with the card's bytes")
        XCTAssertNotEqual(otherB, b, "positive control: the card's file really is other bytes, so the check above could fail")
        let total = ["copied", "not_reached"].compactMap { number(result[$0]) }.reduce(0, +)
            + ["already_there", "deleted_earlier", "conflicts", "failed"].compactMap { number(result[$0]?["count"]) }.reduce(0, +)
        XCTAssertEqual(total, 3, "every file of the run is counted once")
    }

    /// Starts an ingest through the tool and waits for it; get_job's result.
    private func ingested(_ registry: ToolRegistry, _ library: Library, _ id: JSON, _ source: URL) async throws -> [String: JSON] {
        _ = try await ok(registry, "ingest", ["photoshoot": id, "source_path": .string(source.path)])
        await library.ingestJob(for: try shoot(library, id))?.finished()
        let job = try await ok(registry, "get_job", ["photoshoot": id])
        return try XCTUnwrap(job["result"]?.objectValue)
    }

    func testEachRunsResultIsItsOwnAcrossThreeJobs() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let registry = try registry(library)
        let id = try await create(registry)["photoshoot"]!
        for (round, count) in [(1, 1), (2, 3), (3, 2)] {
            var files: [String: Data] = [:]
            for n in 0..<count { files["IMG_\(round)\(n).CR2"] = bytes(3000 + n, seed: round * 10 + n) }
            let result = try await ingested(registry, library, id, try card("Round \(round)", files))
            XCTAssertEqual(number(result["copied"]), Double(count), "round \(round) reports its own run")
            XCTAssertEqual(number(result["already_there"]?["count"]), 0, "round \(round)")
        }
    }

    func testNamesEndingInDashDigitsAreNoConflict() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let registry = try registry(library)
        let id = try await create(registry)["photoshoot"]!
        let first = try card("Day 1", ["Rooftops-001.CR2": bytes(1001, seed: 1), "Rooftops-002.CR2": bytes(1002, seed: 2)])
        _ = try await ingested(registry, library, id, first)
        let second = try card("Day 2", ["Rooftops-051.CR2": bytes(1051, seed: 51), "Rooftops-052.CR2": bytes(1052, seed: 52)])
        let result = try await ingested(registry, library, id, second)
        XCTAssertEqual(number(result["copied"]), 2)
        XCTAssertEqual(number(result["conflicts"]?["count"]), 0, "Rooftops-051 is not Rooftops-001")
    }

    func testTheSameBytesUnderAMissingCopyInAnotherDayFolderAreNoConflict() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let registry = try registry(library)
        let id = try await create(registry)["photoshoot"]!
        let same = bytes(4001, seed: 1), first2 = bytes(4002, seed: 2), other2 = bytes(4002, seed: 9)
        func dated(_ card: URL, _ day: String) throws {
            let date = try XCTUnwrap(ISO8601DateFormatter().date(from: day + "T12:00:00Z"))
            for name in ["IMG_0001.CR2", "IMG_0002.CR2"] { try fm.setAttributes([.modificationDate: date], ofItemAtPath: card.appending(path: name).path) }
        }
        let day1 = try card("Day 1", ["IMG_0001.CR2": same, "IMG_0002.CR2": first2])
        try dated(day1, "2020-01-01")
        _ = try await ingested(registry, library, id, day1)
        // Both copies go missing from the RAW Workbench folder (moved aside); their rows stay in originals.json.
        let dump = URL(fileURLWithPath: try shoot(library, id).record.photoDumpPath)
        for row in OriginalsIndex.read(in: try shoot(library, id).folder).values {
            try fm.moveItem(at: dump.appending(path: row.path), to: trash.appending(path: UUID().uuidString + "-" + row.name))
        }
        // The same names under another day: IMG_0001 with the same bytes, IMG_0002 with other bytes.
        let day2 = try card("Day 2", ["IMG_0001.CR2": same, "IMG_0002.CR2": other2])
        try dated(day2, "2021-06-01")
        let result = try await ingested(registry, library, id, day2)
        XCTAssertEqual(number(result["copied"]), 1)
        XCTAssertEqual(number(result["conflicts"]?["count"]), 1, "only the other bytes are a conflict")
        XCTAssertEqual(result["conflicts"]?["names"]?.arrayValue?.first?["name"], "IMG_0002.CR2",
                       "positive control: a same-named file of other bytes is still reported")
    }

    func testTwoFilesOfOneNameOnOneCardAreReported() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let registry = try registry(library)
        let id = try await create(registry)["photoshoot"]!
        let first = bytes(2001, seed: 1), rolled = bytes(2001, seed: 9)
        let source = try card("Card", ["DCIM/100CANON/IMG_0001.CR2": first, "DCIM/101CANON/IMG_0001.CR2": rolled])
        let result = try await ingested(registry, library, id, source)
        XCTAssertEqual(number(result["copied"]), 1)
        XCTAssertEqual(number(result["conflicts"]?["count"]), 1, "the counter rolled over: reported")
        let conflict = try XCTUnwrap(result["conflicts"]?["names"]?.arrayValue?.first)
        XCTAssertEqual(conflict["name"], "IMG_0001.CR2")
        let keptAs = try XCTUnwrap(conflict["kept_as"]?.stringValue)
        XCTAssertTrue(keptAs.hasSuffix("/IMG_0001-2.CR2"), keptAs)
        let dump = URL(fileURLWithPath: try shoot(library, id).record.photoDumpPath)
        XCTAssertEqual(try Data(contentsOf: dump.appending(path: keptAs)), rolled)
        XCTAssertEqual(try Data(contentsOf: dump.appending(path: keptAs.replacingOccurrences(of: "IMG_0001-2", with: "IMG_0001"))), first)
    }

    // MARK: Never beside a Vault backup of the same photoshoot

    func testIngestIsRefusedWhileTheSamePhotoshootIsBackingUpToTheVault() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let volumes = root.appending(path: "Volumes", directoryHint: .isDirectory)
        let vault = volumes.appending(path: "Test Vault", directoryHint: .isDirectory)
        try fm.createDirectory(at: vault.appending(path: "Fixture Studio"), withIntermediateDirectories: true)
        let facts = [root.appending(path: "boot").path: VolumeFacts(mountPoint: "/", uuid: "BOOT", isLocal: true),
                     vault.path: VolumeFacts(mountPoint: vault.path, uuid: "VAULT-1", isLocal: true)]
        let probe = VolumeProbe(volumesRoot: volumes, bootRoot: root.appending(path: "boot"), facts: { facts[$0.path] })
        let library = library()
        library.volumeProbe = probe
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        var off = try XCTUnwrap(library.places.backups.first { $0.id == PhotographyVault.destinationID })
        off.enabled = false
        library.places.updateBackup(off)
        let registry = try registry(library)
        let id = try await create(registry)["photoshoot"]!
        _ = try await ingested(registry, library, id, try card("Card", ["IMG_0001.CR2": bytes(4000, seed: 1)]))
        var backupSeams = BackupSeams()
        backupSeams.copy.discard = { [trash] url in try? FileManager.default.moveItem(at: url, to: trash!.appending(path: UUID().uuidString + "-" + url.lastPathComponent)) }
        // Held at its first write until the refusal is checked, so a small backup can't finish first.
        let gate = Gate()
        defer { gate.open() } // a throw before the open below must not leave the backup thread waiting
        let wrote = Counter()
        backupSeams.copy.beforeWrite = { _ in wrote.add(); gate.wait() }
        let shootNow = try shoot(library, id)
        // Switched on only for the backup this test starts, with its seams (no automatic one after an ingest).
        func vaultOn(_ on: Bool) throws {
            var d = try XCTUnwrap(library.places.backups.first { $0.id == PhotographyVault.destinationID })
            d.enabled = on
            library.places.updateBackup(d)
        }
        try vaultOn(true)
        XCTAssertNil(library.startBackup(shootNow, only: PhotographyVault.destinationID, seams: backupSeams))
        try vaultOn(false)
        XCTAssertEqual(library.backupJob(for: shootNow)?.running, true)
        let refusal = await refused(registry, "ingest", ["photoshoot": id, "source_path": .string(try card("Card 2", ["IMG_0002.CR2": bytes(4001, seed: 2)]).path)])
        XCTAssertTrue(refusal?.contains(PhotoshootIngestWords.vaultBackupRunning) == true, refusal ?? "started")
        XCTAssertEqual(library.backupJob(for: shootNow)?.running, true, "still running when refused: the gate held it")
        gate.open()
        await library.backupJob(for: shootNow)?.finished()
        XCTAssertGreaterThan(wrote.count, 0, "positive control: the held backup really wrote through the gate")
        // Positive control: once the backup is done, the same ingest starts.
        let after = try await ingested(registry, library, id, root.appending(path: "Card 2"))
        XCTAssertEqual(number(after["copied"]), 1)
    }

    // MARK: get_job

    func testGetJobAfterARelaunchSaysThereIsNoJobAndGivesTheJournal() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let registry = try registry(library)
        let id = try await create(registry)["photoshoot"]!
        _ = try await ingested(registry, library, id, try card("Card", ["IMG_0001.CR2": bytes(5000, seed: 1)]))
        // The relaunch: a fresh Library over the same settings, taking in the photoshoot's folder as launch does.
        let relaunched = Library(persist: false, showDemo: false, personas: library.personas, places: library.places)
        await relaunched.launch(galleries: [], photoshoots: [try shoot(library, id).folder])
        let again = try self.registry(relaunched)
        XCTAssertNotNil(relaunched.photoshoots.first { .string(ArtemisTools.id(of: $0)) == id }, "the photoshoot is listed after the relaunch")
        let out = try await ok(again, "get_job", ["photoshoot": id])
        XCTAssertEqual(out["job"], "none_since_launch")
        XCTAssertNil(out["files_done"], "no zeroed counters")
        XCTAssertEqual(out["journal_status"], "finished")
        XCTAssertEqual(number(out["journal_files_verified"]), 1)
        XCTAssertEqual(number(out["journal_files_total"]), 1)
        XCTAssertEqual(out["result"], .null)
    }

    func testGetJobKeepsAFinishedRunsResultOnceDoneIsClicked() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let registry = try registry(library)
        let id = try await create(registry)["photoshoot"]!
        let a = bytes(3001, seed: 1), other = bytes(3001, seed: 8)
        _ = try await ingested(registry, library, id, try card("Round 1", ["IMG_0001.CR2": a]))
        _ = try await ingested(registry, library, id, try card("Round 2", ["IMG_0001.CR2": other, "IMG_0002.CR2": bytes(3002, seed: 2)]))
        library.forgetIngest(try shoot(library, id)) // Done in the sheet
        XCTAssertNil(library.ingestJob(for: try shoot(library, id)), "the job itself is put away")
        let out = try await ok(registry, "get_job", ["photoshoot": id])
        XCTAssertEqual(out["job"], "finished_earlier_this_session")
        XCTAssertEqual(out["running"], false)
        XCTAssertFalse(out["note"]?.stringValue?.contains("No ingest has run") ?? true, out["note"]?.stringValue ?? "no note")
        XCTAssertEqual(out["journal_status"], "finished")
        let result = try XCTUnwrap(out["result"]?.objectValue, "the last run's result, conflicts included, is kept")
        XCTAssertEqual(number(result["copied"]), 1)
        XCTAssertEqual(number(result["conflicts"]?["count"]), 1)
        XCTAssertEqual(result["conflicts"]?["names"]?.arrayValue?.first?["name"], "IMG_0001.CR2")
        // A new run is shown as itself, not the kept one.
        let third = try await ingested(registry, library, id, try card("Round 3", ["IMG_0003.CR2": bytes(3003, seed: 3)]))
        XCTAssertEqual(number(third["conflicts"]?["count"]), 0)
        let now = try await ok(registry, "get_job", ["photoshoot": id])
        XCTAssertEqual(now["job"], "since_launch")
    }

    func testGetJobWhileRunningAndAtTheEndAndCountersNeverGoBack() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let gate = Gate()
        defer { gate.open() } // a throw before the open below must not leave the copy thread waiting
        var paused = seams
        paused.beforeWrite = { _ in gate.wait() }
        let registry = try registry(library, seams: paused)
        let id = try await create(registry)["photoshoot"]
        let idle = try await ok(registry, "get_job", ["photoshoot": id!])
        XCTAssertEqual(idle["running"], false, "no job yet")
        let source = try card("Card", ["DCIM/IMG_0001.CR2": bytes(200_001, seed: 1), "DCIM/IMG_0002.CR2": bytes(200_002, seed: 2)])
        _ = try await ok(registry, "ingest", ["photoshoot": id!, "source_path": .string(source.path)])

        let running = try await ok(registry, "get_job", ["photoshoot": id!])
        for key in ["running", "stopping", "files_done", "files_total", "bytes_done", "bytes_total", "eta", "current_file", "journal_status", "resumable"] {
            XCTAssertNotNil(running[key], key)
        }
        XCTAssertEqual(running["running"], true)
        XCTAssertEqual(running["result"], .null, "no result while running")
        XCTAssertEqual(number(running["files_total"]), 2)
        var last = (files: number(running["files_done"]) ?? -1, bytes: number(running["bytes_done"]) ?? -1)
        gate.open()
        for _ in 0..<5 {
            let poll = try await ok(registry, "get_job", ["photoshoot": id!])
            let now = (files: number(poll["files_done"]) ?? -1, bytes: number(poll["bytes_done"]) ?? -1)
            XCTAssertGreaterThanOrEqual(now.files, last.files)
            XCTAssertGreaterThanOrEqual(now.bytes, last.bytes)
            last = now
            await Task.yield()
        }
        await library.ingestJob(for: try shoot(library, id))?.finished()
        let end = try await ok(registry, "get_job", ["photoshoot": id!])
        XCTAssertEqual(end["running"], false)
        XCTAssertEqual(number(end["files_done"]), 2)
        XCTAssertGreaterThanOrEqual(number(end["files_done"]) ?? -1, last.files)
        XCTAssertGreaterThanOrEqual(number(end["bytes_done"]) ?? -1, last.bytes)
        XCTAssertEqual(end["journal_status"], "finished")
        XCTAssertEqual(end["resumable"], false)
        XCTAssertEqual(number(end["result"]?["copied"]), 2)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() { lock.withLock { n += 1 } }
    var count: Int { lock.withLock { n } }
}

/// Holds the ingest's copy thread at its first write until the test opens it.
private final class Gate: @unchecked Sendable {
    private let condition = NSCondition()
    private var isOpen = false

    func wait() {
        condition.lock()
        while !isOpen { condition.wait() }
        condition.unlock()
    }

    func open() {
        condition.lock()
        isOpen = true
        condition.broadcast()
        condition.unlock()
    }
}
