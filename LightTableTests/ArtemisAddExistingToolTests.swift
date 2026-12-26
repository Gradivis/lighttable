//
//  ArtemisAddExistingToolTests.swift
//  LightTableTests
//
//  MCP-ADD: add_existing_photoshoot. A batch of folders added through Add an Existing Photoshoot's own plan, each
//  refused on its own with the sheet's words, one question and one Do It when the switch is off, originals off the
//  RAW Workbench copied in and never touched. Fake folders and bytes under a unique temporary folder, an in-memory
//  switch and persona store, fake volume kinds. Nothing is deleted.
//

import XCTest

@MainActor
final class ArtemisAddExistingToolTests: XCTestCase {
    private var root: URL!
    private var values: ArtemisSwitches.Values!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableArtemisAddExisting/\(UUID().uuidString)", directoryHint: .isDirectory)
        for folder in ["Stand-in Trash", "Photography/Fixture Studio", "Photography/Bare Studio", "Bench", "Shoots"] {
            try fm.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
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
        var bare = registry.add(name: "Bare Studio", id: "bare")
        bare.finalsFolder = FolderRef(root.appending(path: "Photography/Bare Studio"))
        registry.update(bare)
        let library = Library(persist: false, showDemo: false, personas: registry,
                              places: StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)")))
        library.artemisWorkbenchPlace = { _ in nil }
        library.originalsProbe = .init(isCloud: { _ in false }, isNetwork: { _ in false }, isRemovable: { _ in false })
        var seams = IngestSeams()
        seams.freeSpace = { _ in nil }
        seams.discard = { [root] url in try? FileManager.default.moveItem(at: url, to: root!.appending(path: "Stand-in Trash/\(UUID().uuidString)")) }
        library.artemisIngestSeams = seams
        return library
    }

    private func registry(_ library: Library) throws -> ToolRegistry {
        try ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: values)).makeRegistry()
    }

    private func run(_ registry: ToolRegistry, _ items: [JSON]) async throws -> ToolResult {
        try await registry.tools["add_existing_photoshoot"]!.run(["items": .array(items)])
    }

    private func added(_ registry: ToolRegistry, _ items: [JSON]) async throws -> [String: JSON] {
        guard case let .ok(out) = try await run(registry, items) else { throw ToolError("asked instead of running") }
        return try XCTUnwrap(out.objectValue)
    }

    private func item(_ folder: URL, _ name: String, persona: String = "fx-studio", finals: URL? = nil, originals: URL? = nil,
                      gallery: Bool = false, category: JSON? = nil, subGroup: JSON? = nil) -> JSON {
        var o: [String: JSON] = ["folder": .string(folder.path), "name": .string(name), "persona": .string(persona)]
        if let finals { o["finals"] = .string(finals.path) }
        if let originals { o["originals"] = .string(originals.path) }
        if gallery { o["add_gallery"] = true }
        if let category { o["category"] = category }
        if let subGroup { o["sub_group"] = subGroup }
        return .object(o)
    }

    @discardableResult
    private func folder(_ path: String, files: [String: Int] = [:]) throws -> URL {
        let url = root.appending(path: path, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        for (name, seed) in files {
            let file = url.appending(path: name)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((0..<(20_000 + seed)).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ seed) }).write(to: file)
        }
        return url
    }

    /// Every file and folder under `folder` with its bytes and modification time.
    private func snapshot(_ folder: URL) throws -> [String: String] {
        var out: [String: String] = [:]
        for case let path as String in fm.enumerator(atPath: folder.path) ?? NSEnumerator() {
            let url = folder.appending(path: path)
            let a = try fm.attributesOfItem(atPath: url.path)
            let mtime = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let bytes = (a[.type] as? FileAttributeType) == .typeRegular ? try Data(contentsOf: url).base64EncodedString() : "folder"
            out[path] = "\(mtime) \(bytes)"
        }
        return out
    }

    private func shoot(_ library: Library, named name: String) -> Photoshoot? { library.photoshoots.first { $0.record.name == name } }

    private func reasons(_ out: [String: JSON]) -> [String: String] {
        Dictionary((out["left_out"]?.arrayValue ?? []).compactMap { e in e["folder"]?.stringValue.map { ($0, e["reason"]?.stringValue ?? "") } },
                   uniquingKeysWith: { a, _ in a })
    }

    // MARK: Tests

    func testTheToolIsListedAndMayAsk() throws {
        let tools = try registry(library()).tools
        XCTAssertEqual(tools["add_existing_photoshoot"]?.mayNeedConfirmation, true)
        XCTAssertTrue(ArtemisTools.ingestToolNames.contains("add_existing_photoshoot"))
    }

    func testABatchIsAddedAndOriginalsOffTheWorkbenchAreCopiedInUntouched() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let a = try folder("Shoots/Harbour", files: ["Finals/final 1.jpg": 1])
        let originals = try folder("Shoots/Harbour/Originals", files: ["IMG_0001.CR2": 2, "Day 2/IMG_0002.CR2": 3])
        let b = try folder("Shoots/Dunes")
        let before = try snapshot(originals)
        let out = try await added(try registry(library), [
            item(a, "Harbour", finals: a.appending(path: "Finals"), originals: originals, gallery: true, category: "Weddings", subGroup: "Lisbon"),
            item(b, "Dunes")])
        XCTAssertEqual(out["left_out"], [])
        let list = try XCTUnwrap(out["added"]?.arrayValue)
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(list[0]["copying"], .number(2), "both originals planned")
        XCTAssertEqual(list[0]["about"], "ok")
        XCTAssertEqual(list[1]["copying"], .null, "no originals, nothing copied")
        XCTAssertEqual(list[1]["about"], .null)
        XCTAssertNil(out["note"])

        let harbour = try XCTUnwrap(shoot(library, named: "Harbour"))
        XCTAssertEqual(harbour.record.category?.name, "Weddings")
        XCTAssertEqual(harbour.record.category?.subgroup, "Lisbon")
        XCTAssertTrue(fm.fileExists(atPath: a.appending(path: "Finals/gallery.json").path), "the Finals added as a gallery")
        XCTAssertFalse(fm.fileExists(atPath: b.appending(path: "gallery.json").path))
        XCTAssertNotNil(shoot(library, named: "Dunes"))
        let job = try XCTUnwrap(library.ingestJob(for: harbour))
        await job.finished()
        XCTAssertEqual(job.result?.copied.count, 2)
        let recorded = try XCTUnwrap(library.photoshoot(harbour.id)?.record.photoDumpPath)
        XCTAssertEqual(URL(fileURLWithPath: recorded).resolvingSymlinksInPath().path, root.appending(path: "Bench/Harbour").resolvingSymlinksInPath().path,
                       "copied onto the Workbench")
        XCTAssertEqual(try snapshot(originals), before, "the Originals folder: no write, move or delete")
    }

    func testEachItemIsRefusedOnItsOwnAndTheOthersGo() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let registry = try registry(library)
        // Another photoshoot with its RAW Workbench folder, and a backup destination.
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Existing", kind: .portfolio, persona: try XCTUnwrap(library.personas.persona("fx-studio")),
                                                                         client: nil, places: library.places))
        let existingBench = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id }?.record.photoDumpPath)
        let backup = try folder("Backup Drive", files: ["IMG_0009.CR2": 9])
        _ = library.places.addBackup(name: "Backup Drive", root: FolderRef(backup))

        let good = try folder("Shoots/Good")
        let missing = root.appending(path: "Shoots/Missing", directoryHint: .isDirectory)
        let outside = try folder("Shoots/Outside")
        let apart = try folder("Shoots/Apart", files: ["Finals/Originals/IMG_0003.CR2": 3])
        let noOriginals = try folder("Shoots/No Originals")
        let otherBench = try folder("Shoots/Other Bench")
        let onBackup = try folder("Shoots/On Backup")
        let badName = try folder("Shoots/Bad Name")
        let unreadable = try folder("Shoots/Unreadable")
        try Data("{ not json".utf8).write(to: unreadable.appending(path: "photoshoot.json"))
        let noWorkbench = try folder("Shoots/No Workbench", files: ["Originals/IMG_0004.CR2": 4])
        let sameName = try folder("Shoots/Same Name")
        let before = try snapshot(root.appending(path: "Shoots"))

        let out = try await added(registry, [
            item(good, "Good"),
            item(missing, "Missing"),
            item(outside, "Outside", finals: root.appending(path: "Photography")),
            item(apart, "Apart", finals: apart.appending(path: "Finals"), originals: apart.appending(path: "Finals/Originals")),
            item(noOriginals, "No Originals", originals: noOriginals.appending(path: "Originals")),
            item(otherBench, "Other Bench", originals: URL(fileURLWithPath: existingBench)),
            item(onBackup, "On Backup", originals: backup),
            item(badName, "Bad/Name"),
            item(unreadable, "Unreadable"),
            item(noWorkbench, "No Workbench", persona: "bare", originals: noWorkbench.appending(path: "Originals")),
            item(good, "Good Again"),
            item(sameName, "good"),
        ])
        XCTAssertEqual(out["added"]?.arrayValue?.compactMap { $0["name"]?.stringValue }, ["Good"], "only the good one goes")
        let why = reasons(out)
        func expect(_ url: URL, _ text: String, line: UInt = #line) {
            XCTAssertTrue(why[url.path]?.contains(text) == true, "\(url.lastPathComponent): \(why[url.path] ?? "added")", line: line)
        }
        expect(missing, "The folder isn't there")
        expect(outside, "The Finals folder must be this folder or a folder inside it")
        expect(apart, "The Originals and Finals folders must be apart")
        expect(noOriginals, "The Originals folder isn't there")
        expect(otherBench, "\u{201C}Existing\u{201D}'s RAW Workbench folder")
        expect(onBackup, "the backup destination \u{201C}Backup Drive\u{201D}")
        expect(badName, "can't hold / or :")
        expect(unreadable, "can't be read")
        expect(noWorkbench, "No RAW Workbench location is set")
        expect(sameName, "earlier in this batch, has the same name")
        XCTAssertEqual(why.count, 11)
        let duplicate = out["left_out"]?.arrayValue?.filter { $0["folder"]?.stringValue == good.path }
        XCTAssertEqual(duplicate?.first?["reason"]?.stringValue?.contains("The same folder as \u{201C}Good\u{201D}"), true, "the second Good is a duplicate")

        var after = try snapshot(root.appending(path: "Shoots"))
        XCTAssertNotNil(after.removeValue(forKey: "Good/photoshoot.json"), "positive control: the good one was written")
        XCTAssertEqual(after.filter { $0.key != "Good" }, before.filter { $0.key != "Good" }, "nothing else under Shoots was written")
        XCTAssertFalse(fm.fileExists(atPath: root.appending(path: "Bench/Apart").path))
    }

    func testTwoItemsNeverShareOneWorkbenchFolderReadInPlace() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let bench = try folder("Bench/X", files: ["IMG_0001.CR2": 1, "Sub/IMG_0002.CR2": 2])
        let a = try folder("Shoots/A"), b = try folder("Shoots/B"), c = try folder("Shoots/C")
        let out = try await added(try registry(library), [item(a, "A", originals: bench), item(b, "B", originals: bench),
                                                          item(c, "C", originals: bench.appending(path: "Sub"))])
        XCTAssertEqual(out["added"]?.arrayValue?.compactMap { $0["name"]?.stringValue }, ["A"])
        let why = reasons(out)
        for url in [b, c] {
            XCTAssertTrue(why[url.path]?.contains("\u{201C}A\u{201D}'s folder or where its originals are copied or read") == true, "\(url.lastPathComponent): \(why[url.path] ?? "added")")
        }
        let recorded = try XCTUnwrap(shoot(library, named: "A")?.record.photoDumpPath)
        XCTAssertEqual(URL(fileURLWithPath: recorded).resolvingSymlinksInPath().path, bench.resolvingSymlinksInPath().path, "A reads its originals in place")
    }

    func testSwitchOffAsksOnceThenDoItAddsTheBatch() async throws {
        let library = library()
        let registry = try registry(library)
        let a = try folder("Shoots/Harbour", files: ["Originals/IMG_0001.CR2": 1])
        let b = try folder("Shoots/Dunes")
        let before = try snapshot(root)
        guard case let .needsConfirmation(pending) = try await run(registry, [item(a, "Harbour", originals: a.appending(path: "Originals")),
                                                                              item(b, "Dunes"), item(b, "Dunes Again")]) else {
            return XCTFail("switch off: it asks")
        }
        XCTAssertEqual(library.artemisWaiting.count, 1, "one question for the batch")
        for text in ["Add 2 existing folders as photoshoots?", "Harbour", "copied into", "Bench/Harbour", "Dunes", "Left out (1)"] {
            XCTAssertTrue(pending.summary.contains(text), "\(text): \(pending.summary)")
        }
        XCTAssertEqual(try snapshot(root), before, "nothing written while it waits")

        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        XCTAssertNotNil(shoot(library, named: "Dunes"))
        let harbour = try XCTUnwrap(shoot(library, named: "Harbour"))
        await library.ingestJob(for: harbour)?.finished()
        XCTAssertEqual(library.ingestJob(for: harbour)?.result?.copied.count, 1, "Do It started the copy")
    }

    func testDoItAddsNothingWhenAnItemChangedSinceTheQuestion() async throws {
        let library = library()
        let registry = try registry(library)
        let a = try folder("Shoots/Harbour", files: ["Originals/IMG_0001.CR2": 1])
        let b = try folder("Shoots/Dunes")
        guard case .needsConfirmation = try await run(registry, [item(a, "Harbour", originals: a.appending(path: "Originals")), item(b, "Dunes")]) else {
            return XCTFail("switch off: it asks")
        }
        // A folder of that name appears where Harbour's originals would be copied.
        try folder("Bench/Harbour")
        let before = try snapshot(root)
        let problem = await library.confirmArtemisRequest()
        XCTAssertTrue(problem?.contains("changed since the assistant asked") == true, problem ?? "added")
        XCTAssertEqual(try snapshot(root), before, "nothing added, not even Dunes")
        XCTAssertTrue(library.photoshoots.isEmpty)
    }

    func testARefusedAboutStillAddsThePhotoshoot() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let a = try folder("Shoots/Harbour")
        let out = try await added(try registry(library), [item(a, "Harbour", subGroup: "Lisbon")])
        let one = try XCTUnwrap(out["added"]?.arrayValue?.first)
        XCTAssertTrue(one["about"]?["refused"]?.stringValue?.contains("A sub-group needs a category") == true, "\(one)")
        XCTAssertNotNil(shoot(library, named: "Harbour"), "added all the same")
    }

    func testAddGalleryWithoutFinalsIsRefusedBeforeAnything() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let a = try folder("Shoots/Harbour")
        do {
            _ = try await run(try registry(library), [item(a, "Harbour", gallery: true)])
            XCTFail("ran")
        } catch let error as ToolError {
            XCTAssertTrue(error.message.contains("add_gallery needs finals"), error.message)
        }
        XCTAssertTrue(library.photoshoots.isEmpty)
    }

    /// MULTI-c review: worked out again before Do It: dropped only when nothing is left to add; any other change is
    /// left as asked (never narrowed or widened), so Do It refuses it as changed.
    func testAddExistingIsDroppedOnlyWhenNothingIsLeft() async throws {
        let library = library()
        let registry = try registry(library)
        let a = try folder("Shoots/Harbour", files: ["Originals/IMG_0001.CR2": 1])
        let b = try folder("Shoots/Dunes")
        guard case .needsConfirmation = try await run(registry, [item(a, "Harbour", originals: a.appending(path: "Originals")), item(b, "Dunes")]) else {
            return XCTFail("switch off: it asks")
        }
        let asked = try XCTUnwrap(library.artemisRequest)
        try folder("Bench/Harbour")
        let changed = await library.refreshed(asked)
        XCTAssertEqual(changed?.action, asked.action, "Harbour now refused, Dunes still adds: left as asked")
        guard case let .addExistingPhotoshoots(batch) = asked.action else { return XCTFail("not an add") }
        _ = await library.artemisAddExisting([batch.asks[1]], expecting: nil)
        XCTAssertNotNil(shoot(library, named: "Dunes"))
        let nothing = await library.refreshed(asked)
        XCTAssertNil(nothing, "nothing left to add")
        XCTAssertEqual(library.artemisOutcomes[asked.id]?.state, .dropped)
    }

    /// MULTI-c delta review: an add's row ends only once the originals copy it started has ended, so a barrier listed
    /// after it (a storage-place change here) never runs under that copy.
    func testAnAddsRowEndsWithItsOriginalsCopy() async throws {
        let library = library()
        library.artemisIngestSeams.beforeWrite = { _ in Thread.sleep(forTimeInterval: 0.5) }
        let registry = try registry(library)
        let a = try folder("Shoots/Harbour", files: ["Originals/IMG_0001.CR2": 1])
        guard case .needsConfirmation = try await run(registry, [item(a, "Harbour", originals: a.appending(path: "Originals"))]) else {
            return XCTFail("switch off: it asks")
        }
        let add = try XCTUnwrap(library.artemisRequest?.id)
        XCTAssertNil(library.ask(ArtemisRequest(id: "place", summary: "place", action: .storagePlace(.rawWorkbench, root.appending(path: "Other Bench")))))
        let gates = Task { await library.approveArtemisRequests([add, "place"]) }
        var copyRanWhenPlaceStarted: Bool?
        for _ in 0..<400 where copyRanWhenPlaceStarted == nil {
            if library.artemisRunner?.row("place")?.state != .waiting, let harbour = shoot(library, named: "Harbour") {
                copyRanWhenPlaceStarted = library.ingestJob(for: harbour)?.running
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        _ = await gates.value
        XCTAssertEqual(copyRanWhenPlaceStarted, false, "the setting waited for the copy")
        let harbour = try XCTUnwrap(shoot(library, named: "Harbour"))
        XCTAssertEqual(library.ingestJob(for: harbour)?.result?.copied.count, 1)
        XCTAssertEqual(library.artemisOutcomes[add]?.state, .done)
    }

    /// MULTI-c third review: Do It records the photoshoots whose copy it started by id, so the row waits for those
    /// copies only (never another row's, whose failure would otherwise be counted as its own).
    func testAnAddRecordsOnlyTheCopiesItStarted() async throws {
        let library = library()
        let registry = try registry(library)
        let a = try folder("Shoots/Harbour", files: ["Originals/IMG_0001.CR2": 1])
        let b = try folder("Shoots/Dunes")
        guard case .needsConfirmation = try await run(registry, [item(a, "Harbour", originals: a.appending(path: "Originals")), item(b, "Dunes")]) else {
            return XCTFail("switch off: it asks")
        }
        let request = try XCTUnwrap(library.takeArtemisRequest())
        let problem = await library.perform(request)
        XCTAssertNil(problem)
        let harbour = try XCTUnwrap(shoot(library, named: "Harbour"))
        XCTAssertEqual(library.artemisCopiesStarted[request.id], [harbour.id], "Dunes copies nothing; only Harbour's copy is waited on")
        await library.ingestJob(for: harbour)?.finished()
    }

    /// MULTI nits: the record of the copies is never left behind: not made when Do It refused, removed after a single
    /// Do It, and removed when a row of Do It (n) ends.
    func testTheCopiesRecordIsRemovedOnEveryPath() async throws {
        let library = library()
        let registry = try registry(library)
        let a = try folder("Shoots/Harbour", files: ["Originals/IMG_0001.CR2": 1])
        guard case .needsConfirmation = try await run(registry, [item(a, "Harbour", originals: a.appending(path: "Originals"))]) else {
            return XCTFail("switch off: it asks")
        }
        try folder("Bench/Harbour")
        let refused = try XCTUnwrap(library.takeArtemisRequest())
        let problem = await library.perform(refused)
        XCTAssertNotNil(problem)
        XCTAssertNil(library.artemisCopiesStarted[refused.id], "nothing recorded when Do It refused")

        let b = try folder("Shoots/Dunes", files: ["Originals/IMG_0002.CR2": 1])
        guard case .needsConfirmation = try await run(registry, [item(b, "Dunes", originals: b.appending(path: "Originals"))]) else {
            return XCTFail("switch off: it asks")
        }
        let single = try XCTUnwrap(library.artemisRequest?.id)
        let done = await library.confirmArtemisRequest()
        XCTAssertNil(done)
        XCTAssertNil(library.artemisCopiesStarted[single], "a single Do It keeps nothing")
        if let dunes = shoot(library, named: "Dunes") { await library.ingestJob(for: dunes)?.finished() }

        let c = try folder("Shoots/Meadow", files: ["Originals/IMG_0003.CR2": 1])
        guard case .needsConfirmation = try await run(registry, [item(c, "Meadow", originals: c.appending(path: "Originals"))]) else {
            return XCTFail("switch off: it asks")
        }
        let row = try XCTUnwrap(library.artemisRequest?.id)
        let problems = await library.approveArtemisRequests([row])
        XCTAssertEqual(problems, [])
        XCTAssertNil(library.artemisCopiesStarted[row], "removed when the row ended")
        XCTAssertTrue(library.artemisCopiesStarted.isEmpty)
    }
}
