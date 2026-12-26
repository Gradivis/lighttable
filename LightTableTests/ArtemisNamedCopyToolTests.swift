//
//  ArtemisNamedCopyToolTests.swift
//  LightTableTests
//
//  MCP-MOVE: copy_originals_named. Chosen files by exact name, stem or number range copied in through the checked
//  ingest; another photoshoot's RAW Workbench folder may be the source (this tool only), the photoshoot's own, the Vault
//  and backup destinations never; a conflict is never replaced and the source is never touched. Tiny fake files under
//  a unique temporary folder, an in-memory switch and persona store. Nothing is deleted.
//

import XCTest

@MainActor
final class ArtemisNamedCopyToolTests: XCTestCase {
    private var root: URL!
    private var values: ArtemisSwitches.Values!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableArtemisNamedCopy/\(UUID().uuidString)", directoryHint: .isDirectory)
        for folder in ["Stand-in Trash", "Photography/Fixture Studio", "Bench"] {
            try fm.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        }
        values = ArtemisSwitches.Values()
        values.set[ArtemisSwitches.ingestKey] = true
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
        var seams = IngestSeams()
        seams.freeSpace = { _ in nil }
        seams.discard = { [root] url in try? FileManager.default.moveItem(at: url, to: root!.appending(path: "Stand-in Trash/\(UUID().uuidString)")) }
        library.artemisIngestSeams = seams
        return library
    }

    private func registry(_ library: Library) throws -> ToolRegistry {
        try ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: values)).makeRegistry()
    }

    private func make(_ library: Library, _ name: String) throws -> Photoshoot {
        let persona = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: name, kind: .portfolio, persona: persona, client: nil, places: library.places))
        return try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
    }

    private func call(_ registry: ToolRegistry, _ shoot: Photoshoot, _ source: URL, _ names: [String]) async throws -> ToolResult {
        try await registry.tools["copy_originals_named"]!.run(["photoshoot": .string(ArtemisTools.id(of: shoot)), "source": .string(source.path),
                                                                "names": .array(names.map(JSON.string))])
    }

    private func ok(_ registry: ToolRegistry, _ shoot: Photoshoot, _ source: URL, _ names: [String]) async throws -> [String: JSON] {
        guard case let .ok(out) = try await call(registry, shoot, source, names) else { throw ToolError("asked instead of running") }
        return try XCTUnwrap(out.objectValue)
    }

    private func refused(_ registry: ToolRegistry, _ shoot: Photoshoot, _ source: URL, _ names: [String]) async -> String? {
        do { _ = try await call(registry, shoot, source, names); return nil } catch let error as ToolError { return error.message } catch { return "\(error)" }
    }

    private func bytes(_ n: Int, seed: Int) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ seed) }) }

    @discardableResult
    private func files(in folder: URL, _ names: [String: Int]) throws -> URL {
        for (name, seed) in names {
            let url = folder.appending(path: name)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes(5_000 + seed, seed: seed).write(to: url)
        }
        return folder
    }

    /// Every file and folder under `folder` with its bytes and modification time: the listing and the bytes.
    private func snapshot(_ folder: URL) throws -> [String: String] {
        var out: [String: String] = [:]
        for case let path as String in fm.enumerator(atPath: folder.path) ?? NSEnumerator() {
            let url = folder.appending(path: path)
            let a = try fm.attributesOfItem(atPath: url.path)
            let mtime = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let data = (a[.type] as? FileAttributeType) == .typeRegular ? try Data(contentsOf: url).base64EncodedString() : "folder"
            out[path] = "\(mtime) \(data)"
        }
        return out
    }

    private func copied(_ library: Library, _ shoot: Photoshoot) async -> IngestResult? {
        let job = library.ingestJob(for: shoot)
        await job?.finished()
        return job?.result
    }

    private func names(in shoot: Photoshoot) -> Set<String> { Set(OriginalsIndex.read(in: shoot.folder).values.map(\.name)) }

    // MARK: Matching

    func testExactNameStemAndRangeMatchAndANameMatchingNothingIsReported() async throws {
        let library = library()
        let target = try make(library, "Target")
        let card = try files(in: root.appending(path: "Card"), ["5DM04150.CR2": 1, "5DM04154.CR2": 2, "DCIM/5DM04200.CR2": 3, "5DM04292.cr2": 4,
                                                                 "5DM04293.CR2": 5, "DCIM/IMG_0001.CR2": 6, "IMG_0002.JPG": 7, "notes.txt": 8])
        let before = try snapshot(card)
        let out = try await ok(try registry(library), target, card, ["img_0001.cr2", "IMG_0002", "5dm04154-5DM04292", "NOPE_1"])
        XCTAssertEqual(out["files_planned"], .number(5))
        XCTAssertEqual(out["not_found"], ["NOPE_1"])
        let matched = out["names"]?.arrayValue?.map { $0["matched"] }
        XCTAssertEqual(matched, [.number(1), .number(1), .number(3), .number(0)])
        XCTAssertEqual(out["names"]?.arrayValue?[2]["kind"], "range")
        let result = await copied(library, target)
        XCTAssertEqual(result?.copied.count, 5)
        XCTAssertEqual(names(in: target), ["IMG_0001.CR2", "IMG_0002.JPG", "5DM04154.CR2", "5DM04200.CR2", "5DM04292.cr2"])
        XCTAssertEqual(try snapshot(card), before, "the source: listing and bytes unchanged")
    }

    func testARangeWithNoPrefixMatchesTheNumbers() async throws {
        let library = library()
        let target = try make(library, "Target")
        let card = try files(in: root.appending(path: "Card"), ["5DM04150.CR2": 1, "5DM04154.CR2": 2, "5DM04200.CR2": 3, "5DM04201.CR2": 4])
        let out = try await ok(try registry(library), target, card, ["04154-04200"])
        XCTAssertEqual(out["files_planned"], .number(2))
        _ = await copied(library, target)
    }

    func testAHyphenatedNameThatIsNoRangeIsNotFoundAndTheOthersGo() async throws {
        let library = library()
        let target = try make(library, "Target")
        let card = try files(in: root.appending(path: "Card"), ["IMG_0001.CR2": 1, "IMG_0002.CR2": 2])
        let out = try await ok(try registry(library), target, card, ["IMG_0001", "IMG_0001-edit2", "2024-12", "IMG_0005-IMG_0002"])
        XCTAssertEqual(out["files_planned"], .number(1))
        XCTAssertEqual(out["not_found"], ["IMG_0001-edit2", "2024-12", "IMG_0005-IMG_0002"])
        let result = await copied(library, target)
        XCTAssertEqual(result?.copied.count, 1)
    }

    func testThePhotographyVaultIsRefusedAsASource() async throws {
        let library = library()
        let registry = try registry(library)
        let target = try make(library, "Target")
        let volumes = root.appending(path: "Volumes", directoryHint: .isDirectory)
        let vault = try files(in: volumes.appending(path: "Vault", directoryHint: .isDirectory), ["Fixture Studio/Old/5DM00001.CR2": 1])
        let facts = [vault.path: VolumeFacts(mountPoint: vault.path, uuid: "VAULT-1", isLocal: true)]
        let probe = VolumeProbe(volumesRoot: volumes, bootRoot: root.appending(path: "boot"), facts: { facts[$0.path] })
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        let before = try snapshot(vault)
        for source in [vault, vault.appending(path: "Fixture Studio/Old")] {
            let refusal = await refused(registry, target, source, ["5DM00001"])
            XCTAssertTrue(refusal?.contains(PhotographyVault.name) == true, "\(source.lastPathComponent): \(refusal ?? "started")")
        }
        XCTAssertNil(library.ingestJob(for: target))
        XCTAssertEqual(try snapshot(vault), before)
    }

    func testLimitsAreRefusedAndNothingIsCopied() async throws {
        let library = library()
        let registry = try registry(library)
        let target = try make(library, "Target")
        let card = try files(in: root.appending(path: "Card"), Dictionary(uniqueKeysWithValues: (1...501).map { (String(format: "IMG_%04d.CR2", $0), $0) }))
        for (names, text) in [(["IMG_0001-IMG_2001"], "spans more than 2000 numbers"),
                              (["IMG_0001-DSC_0005", "2024-12"], "None of the names matches"),
                              (["IMG_0001-IMG_0501"], "at most 500"),
                              (["NOPE_1", "NOPE_2"], "None of the names matches"),
                              (Array(repeating: "IMG_0001", count: 101), "At most 100 names")] {
            let refusal = await refused(registry, target, card, names)
            XCTAssertTrue(refusal?.contains(text) == true, "\(names.first ?? ""): \(refusal ?? "started")")
        }
        XCTAssertNil(library.ingestJob(for: target), "nothing started")
        // Positive control: within the limit it starts.
        let out = try await ok(registry, target, card, ["IMG_0001-IMG_0500"])
        XCTAssertEqual(out["files_planned"], .number(500))
        _ = await copied(library, target)
    }

    // MARK: Where it may read from

    func testAnotherPhotoshootsWorkbenchMayBeTheSourceAndIsOnlyRead() async throws {
        let library = library()
        let registry = try registry(library)
        let other = try make(library, "Other")
        let target = try make(library, "Target")
        let otherBench = URL(fileURLWithPath: other.record.photoDumpPath)
        try files(in: otherBench, ["2026-12-01/5DM00001.CR2": 1, "2026-12-01/5DM00002.CR2": 2])
        let before = try snapshot(otherBench)
        let out = try await ok(registry, target, otherBench, ["5DM00001"])
        XCTAssertEqual(out["files_planned"], .number(1))
        let result = await copied(library, target)
        XCTAssertEqual(result?.copied.count, 1)
        XCTAssertEqual(names(in: target), ["5DM00001.CR2"])
        XCTAssertEqual(try snapshot(otherBench), before, "the other photoshoot's working copy: listing and bytes unchanged")
        // The strict rule stays for ingest.
        var ingest: String?
        do {
            _ = try await registry.tools["ingest"]!.run(["photoshoot": .string(ArtemisTools.id(of: target)), "source_path": .string(otherBench.path)])
        } catch {
            ingest = (error as? ToolError)?.message
        }
        XCTAssertTrue(ingest?.contains("\u{201C}Other\u{201D}'s RAW Workbench folder") == true, ingest ?? "started")
    }

    func testItsOwnWorkbenchItsOwnFolderAndABackupDestinationAreRefused() async throws {
        let library = library()
        let registry = try registry(library)
        let target = try make(library, "Target")
        let own = URL(fileURLWithPath: target.record.photoDumpPath)
        try files(in: own, ["5DM00001.CR2": 1])
        try files(in: target.folder, ["Finals/5DM00001.CR2": 1])
        let backup = try files(in: root.appending(path: "Backup Drive"), ["5DM00001.CR2": 1])
        _ = library.places.addBackup(name: "Backup Drive", root: FolderRef(backup))
        for (source, text) in [(own, "inside the photoshoot's RAW Workbench folder"), (target.folder, "the photoshoot's own folder"),
                               (backup, "the backup destination \u{201C}Backup Drive\u{201D}")] {
            let refusal = await refused(registry, target, source, ["5DM00001"])
            XCTAssertTrue(refusal?.contains(text) == true, "\(source.lastPathComponent): \(refusal ?? "started")")
        }
        XCTAssertNil(library.ingestJob(for: target))
    }

    // MARK: Ingest's rules

    func testAConflictIsCopiedBesideAndNeverReplaces() async throws {
        let library = library()
        let registry = try registry(library)
        let target = try make(library, "Target")
        let first = try files(in: root.appending(path: "Round 1"), ["5DM00001.CR2": 1])
        _ = try await ok(registry, target, first, ["5DM00001"])
        _ = await copied(library, target)
        let kept = try XCTUnwrap(OriginalsIndex.read(in: target.folder).values.first)
        let keptURL = URL(fileURLWithPath: target.record.photoDumpPath).appending(path: kept.path)
        let keptBytes = try Data(contentsOf: keptURL)

        let second = try files(in: root.appending(path: "Round 2"), ["5DM00001.CR2": 9])
        XCTAssertNotEqual(try Data(contentsOf: second.appending(path: "5DM00001.CR2")), keptBytes, "positive control: other bytes")
        _ = try await ok(registry, target, second, ["5DM00001"])
        let result = await copied(library, target)
        XCTAssertEqual(result?.conflicts.count, 1)
        XCTAssertEqual(try Data(contentsOf: keptURL), keptBytes, "the file there is unchanged, byte for byte")
    }

    // MARK: The switch

    func testSwitchOffAsksWithTheNamesAndDoItRefusesWhenTheMatchesChanged() async throws {
        values.set[ArtemisSwitches.ingestKey] = false
        let library = library()
        let registry = try registry(library)
        let target = try make(library, "Target")
        let card = try files(in: root.appending(path: "Card"), ["5DM00001.CR2": 1, "5DM00002.CR2": 2])
        guard case let .needsConfirmation(pending) = try await call(registry, target, card, ["5DM00001-5DM00005", "NOPE_1"]) else {
            return XCTFail("switch off: it asks")
        }
        for text in ["Copy 2 files into \u{201C}Target\u{201D}?", "5DM00001.CR2", "5DM00002.CR2", "Not found (1)", "NOPE_1"] {
            XCTAssertTrue(pending.summary.contains(text), "\(text): \(pending.summary)")
        }
        XCTAssertNil(library.ingestJob(for: target), "nothing copied while it waits")
        // A third file in the range appears before Do It.
        try files(in: card, ["5DM00003.CR2": 3])
        let problem = await library.confirmArtemisRequest()
        XCTAssertTrue(problem?.contains("have changed since the assistant asked") == true, problem ?? "copied")
        XCTAssertNil(library.ingestJob(for: target))
        // Positive control: asked again, Do It copies.
        guard case .needsConfirmation = try await call(registry, target, card, ["5DM00001-5DM00005"]) else { return XCTFail("asks") }
        let done = await library.confirmArtemisRequest()
        XCTAssertNil(done)
        let result = await copied(library, target)
        XCTAssertEqual(result?.copied.count, 3)
    }

    /// MULTI-c review: worked out again before Do It, only ever narrowed: a matched file gone leaves it out; a new
    /// match leaves the request as asked, so Do It refuses it as changed.
    func testANamedCopyIsNarrowedNeverWidened() async throws {
        values.set[ArtemisSwitches.ingestKey] = false
        let library = library()
        let registry = try registry(library)
        let target = try make(library, "Target")
        let card = try files(in: root.appending(path: "Card"), ["5DM00001.CR2": 1, "5DM00002.CR2": 2])
        guard case .needsConfirmation = try await call(registry, target, card, ["5DM00001-5DM00005"]) else { return XCTFail("asks") }
        let asked = try XCTUnwrap(library.artemisRequest)
        // Moved aside (never deleted): the request is narrowed to the one still there.
        let aside = root.appending(path: "Aside")
        try fm.createDirectory(at: aside, withIntermediateDirectories: true)
        try fm.moveItem(at: card.appending(path: "5DM00002.CR2"), to: aside.appending(path: "5DM00002.CR2"))
        let narrowed = await library.refreshed(asked)
        guard case let .copyOriginalsNamed(fresh)? = narrowed?.action else { return XCTFail("dropped") }
        XCTAssertEqual(fresh.files.map { URL(fileURLWithPath: $0).lastPathComponent }, ["5DM00001.CR2"])
        XCTAssertTrue(narrowed?.summary.contains("Copy 1 file") == true, narrowed?.summary ?? "")
        // Back, plus a third: more than asked, so left as asked.
        try fm.moveItem(at: aside.appending(path: "5DM00002.CR2"), to: card.appending(path: "5DM00002.CR2"))
        try files(in: card, ["5DM00003.CR2": 3])
        let kept = await library.refreshed(asked)
        XCTAssertEqual(kept?.action, asked.action)
    }
}
