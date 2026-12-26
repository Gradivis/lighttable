//
//  AlphaFiftyThreeTests.swift
//  LightTableTests
//
//  Alpha 53: the main thread never reads a file while a photoshoot opens, switches
//  Originals | Finals, redraws, the app launches or comes to the front. Every read is counted by FileReads. Forty fake
//  photoshoots, each with a few thousand picks, in a temporary folder of the test's own; nothing is ever deleted.
//

import XCTest

@MainActor
final class AlphaFiftyThreeTests: XCTestCase {
    private var root: URL!
    private var finals: URL!
    private var dump: URL!
    private var clientsFolder: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha53-\(UUID().uuidString)", directoryHint: .isDirectory)
        finals = root.appending(path: "iCloud/Photography")
        dump = root.appending(path: "Photo Dump Folder")
        clientsFolder = root.appending(path: "iCloud/Clients")
        for folder in [finals.appending(path: "Fixture Studio"), finals.appending(path: "Clients"), dump.appending(path: "Clients"), clientsFolder!] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        PhotoshootPicks.gate = nil
    }

    override func tearDown() {
        // Nothing is removed: the temporary folder is the test run's own.
        PhotoshootPicks.gate = nil
    }

    // MARK: Fixtures

    private var registry: PersonaRegistry!
    private var places: StoragePlaces!

    private func library() -> Library {
        if registry == nil {
            registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry"), keys: KeyStore.memory().store)
            var p = registry.add(name: "Fixture Studio", id: "fx-studio")
            p.finalsFolder = FolderRef(finals.appending(path: "Fixture Studio"))
            p.photoDumpFolder = FolderRef(dump)
            p.clientsFolder = FolderRef(clientsFolder)
            registry.update(p)
            places = StoragePlaces(folder: root.appending(path: "Settings/Places"))
            places.finalsClientsFolder = FolderRef(finals.appending(path: "Clients"))
            places.photoDumpClientsFolder = FolderRef(dump.appending(path: "Clients"))
        }
        return Library(persist: false, showDemo: false, personas: registry, places: places)
    }

    private func photoshoot(_ name: String, in library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: name, kind: .portfolio, persona: p, client: nil, places: library.places))
        return try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
    }

    private func names(_ count: Int, _ prefix: String) -> [String] { (0..<count).map { String(format: "2026-11-15/\(prefix)_%04d.CR3", $0) } }

    /// A picks.json as another Mac would leave it: `editing` picks, `finals` picks and deletion flags.
    private func writePicks(_ shoot: Photoshoot, editing: [String], finals: [String] = [], flagged: [String] = []) throws {
        func files(_ list: [String], _ key: String) -> [String: Any] {
            Dictionary(uniqueKeysWithValues: list.map { ($0, [key: "2026-11-15T10:00:00Z"]) })
        }
        try JSONFile.write(shoot.folder.appending(path: PhotoshootPicks.fileName), version: PhotoshootPicks.version) { _ in
            ["version": 1, "photoshoot": shoot.record.id,
             "stages": ["editing": ["label": "Selected for editing", "files": files(editing, "selected")],
                        "finals": ["label": "Selected as final", "files": files(finals, "selected")]],
             "flags": ["deletion": ["label": "Flagged for deletion", "files": files(flagged, "flagged")]]]
        }
    }

    private func clients(_ count: Int) throws {
        for i in 0..<count {
            let made = try ClientStore.create(Client(name: "Client \(i)"), in: clientsFolder)
            try DocumentStore.write([ClientDocument(type: .contract, title: "Contract \(i)")], in: try XCTUnwrap(made.folder))
        }
    }

    private func mainThreadReads() -> [String] { FileReads.takeMainThreadReads(under: root) }

    private func picksFile(_ shoot: Photoshoot) -> [String: Any]? { JSONFile.read(shoot.folder.appending(path: PhotoshootPicks.fileName)) }

    private func editingNames(_ json: [String: Any]?) -> Set<String> {
        Set((((json?["stages"] as? [String: Any])?["editing"] as? [String: Any])?["files"] as? [String: Any] ?? [:]).keys)
    }

    /// Waits off the main thread, so the main actor keeps running while a background step is held.
    private func wait(_ semaphore: DispatchSemaphore, _ what: String) async {
        let ok = await Task.detached { semaphore.wait(timeout: .now() + 10) == .success }.value
        XCTAssertTrue(ok, "timed out waiting for \(what)")
    }

    private func until(_ what: String, _ condition: () -> Bool) async {
        for _ in 0..<2000 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), "timed out waiting for \(what)")
    }

    // MARK: 1. Opening, switching and redrawing never read on the main thread

    func testOpeningSwitchingAndRedrawingAPhotoshootNeverReadsOnTheMainThread() async throws {
        let library = library()
        let shoot = try photoshoot("Beach", in: library)
        let editing = names(3_000, "IMG"), chosen = names(400, "Final"), flagged = Array(names(3_000, "IMG").suffix(250))
        try writePicks(shoot, editing: editing, finals: chosen, flagged: flagged)
        _ = mainThreadReads()

        // The screen's body before the first load: no marks yet, and no file read for them.
        XCTAssertFalse(library.picksReady(shoot), "marks are held until the picks are loaded")
        XCTAssertEqual(library.picks(.editing, of: shoot), [])
        XCTAssertEqual(library.flags(of: shoot), [])
        XCTAssertEqual(mainThreadReads(), [], "the body before the load reads nothing")

        // Opening: the screen's reload.
        await library.reloadPicks(of: shoot)
        XCTAssertTrue(library.picksReady(shoot))
        XCTAssertEqual(library.picks(.editing, of: shoot), Set(editing))
        XCTAssertEqual(library.flags(of: shoot), Set(flagged))

        // Switching to Finals and back reloads again; each body reads only memory.
        await library.reloadPicks(of: shoot)
        XCTAssertEqual(library.picks(.finals, of: shoot), Set(chosen))
        await library.reloadPicks(of: shoot)

        // One redraw per finished preview, for 1,240 originals.
        for _ in 0..<1_240 {
            _ = library.picks(.editing, of: shoot)
            _ = library.flags(of: shoot)
        }
        XCTAssertEqual(mainThreadReads(), [], "opening, switching and redrawing read nothing on the main thread")
    }

    // MARK: 2. Forty photoshoots: activation and launch

    func testFortyPhotoshootsAndTheirClientsRefreshOffTheMainThreadOnActivation() async throws {
        let library = library()
        var shoots: [Photoshoot] = []
        for i in 0..<40 {
            let shoot = try photoshoot(String(format: "Shoot %02d", i), in: library)
            try writePicks(shoot, editing: names(2_500, "IMG"), flagged: names(100, "IMG"))
            shoots.append(shoot)
        }
        try clients(40)
        await library.reloadPicks(of: shoots[0])
        _ = mainThreadReads()

        // Another Mac renames a photoshoot and picks one more original while LightTable is in the background.
        try JSONFile.write(shoots[7].folder.appending(path: PhotoshootRecord.fileName), version: PhotoshootRecord.currentVersion) { old in
            var out = old
            out["name"] = "Renamed on the other Mac"
            return out
        }
        try writePicks(shoots[0], editing: names(2_501, "IMG"))
        _ = mainThreadReads()

        await library.refreshAll(.activation)
        XCTAssertEqual(mainThreadReads(), [], "coming to the front reads nothing on the main thread")
        XCTAssertEqual(library.photoshoots.count, 40)
        XCTAssertEqual(library.photoshoot(shoots[7].id)?.record.name, "Renamed on the other Mac", "the records were read again")
        XCTAssertEqual(library.records.count, 40, "the clients were read again")
        XCTAssertEqual(library.documents.values.map(\.count).reduce(0, +), 40)
        XCTAssertEqual(library.picks(.editing, of: shoots[0]).count, 2_501, "a loaded photoshoot's picks are refreshed too")
    }

    func testLaunchWithFortyPhotoshootsReadsNothingOnTheMainThread() async throws {
        let first = library()
        var folders: [URL] = []
        var galleries: [URL] = []
        for i in 0..<40 {
            let shoot = try photoshoot(String(format: "Shoot %02d", i), in: first)
            try writePicks(shoot, editing: names(2_500, "IMG"))
            folders.append(shoot.folder)
            galleries.append(contentsOf: first.galleries(of: shoot).map(\.folder))
        }
        try clients(10)
        _ = mainThreadReads()

        let library = library()
        XCTAssertEqual(mainThreadReads(), [], "making the library reads nothing")
        XCTAssertEqual(library.refreshCount, 0, "and refreshes nothing by itself")
        await library.launch(galleries: galleries, photoshoots: folders)
        XCTAssertEqual(mainThreadReads(), [], "launch reads every record, client and gallery.json off the main thread")
        XCTAssertEqual(library.photoshoots.count, 40)
        XCTAssertEqual(library.galleries.count, 40)
        XCTAssertEqual(Set(library.galleries.map(\.name)), Set((0..<40).map { String(format: "Shoot %02d", $0) }), "each gallery.json was read")
        XCTAssertEqual(library.records.count, 10)
    }

    // MARK: 3. Activation is throttled; launch refreshes once

    func testActivationRefreshesAtMostOnceEveryTenSecondsAndLaunchOnce() async throws {
        let library = library()
        _ = try photoshoot("Throttle", in: library)
        let start = Date.now
        XCTAssertEqual(library.refreshCount, 0)
        await library.launch(galleries: [], photoshoots: library.photoshoots.map(\.folder), now: start)
        XCTAssertEqual(library.refreshCount, 1)
        await library.refreshAll(.activation, now: start.addingTimeInterval(1))
        XCTAssertEqual(library.refreshCount, 1, "the first activation just after launch is the launch's refresh")
        await library.refreshAll(.activation, now: start.addingTimeInterval(9))
        XCTAssertEqual(library.refreshCount, 1)
        await library.refreshAll(.activation, now: start.addingTimeInterval(11))
        XCTAssertEqual(library.refreshCount, 2)
        await library.refreshAll(.activation, now: start.addingTimeInterval(12))
        XCTAssertEqual(library.refreshCount, 2)
        await library.refreshAll(.explicit, now: start.addingTimeInterval(13))
        XCTAssertEqual(library.refreshCount, 3, "an explicit refresh always runs")
    }

    func testAnUnchangedRefreshChangesNothingObserved() async throws {
        let library = library()
        let shoot = try photoshoot("Still", in: library)
        try writePicks(shoot, editing: names(500, "IMG"))
        try clients(3)
        await library.refreshAll(.explicit)
        await library.reloadPicks(of: shoot)
        var changed: [String] = []
        withObservationTracking {
            _ = library.photoshoots
            _ = library.records
            _ = library.documents
            _ = library.picks(.editing, of: shoot)
        } onChange: { changed.append("changed") }
        await library.refreshAll(.explicit)
        await library.reloadPicks(of: shoot)
        XCTAssertEqual(changed, [], "nothing on disk changed, so nothing is assigned and nothing redraws")
    }

    // MARK: 4. Writes: memory at once, the file after, nothing lost to a refresh

    func testAPickMadeWhileARefreshIsInFlightIsKept() async throws {
        let library = library()
        let shoot = try photoshoot("Race", in: library)
        try writePicks(shoot, editing: ["2026-11-15/A.CR3"])
        await library.reloadPicks(of: shoot)

        // The refresh reads the file, then is held before it lands.
        let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let once = NSLock()
        var holding = true
        var onMain = 0
        PhotoshootPicks.gate = { phase, _ in
            guard phase == .read else { return }
            if Thread.isMainThread { onMain += 1; return }
            once.lock(); let hold = holding; holding = false; once.unlock()
            guard hold else { return }
            held.signal()
            release.wait()
        }
        let refresh = Task { await library.reloadPicks(of: shoot) }
        await wait(held, "the refresh to read")

        // A click while it is held.
        let write = Task { try await library.setPicked(["2026-11-15/C.CR3"], true, stage: .editing, in: shoot) }
        await until("the pick in memory") { library.picks(.editing, of: shoot).contains("2026-11-15/C.CR3") }
        try await write.value
        release.signal()
        await refresh.value

        XCTAssertEqual(library.picks(.editing, of: shoot), ["2026-11-15/A.CR3", "2026-11-15/C.CR3"], "the late refresh did not take the pick away")
        XCTAssertEqual(editingNames(picksFile(shoot)), ["2026-11-15/A.CR3", "2026-11-15/C.CR3"])
        XCTAssertEqual(onMain, 0, "no read on the main thread")
    }

    func testARefreshLandingWhileAWriteIsInFlightKeepsThePickAndWritesKeepTheirOrder() async throws {
        let library = library()
        let shoot = try photoshoot("Order", in: library)
        try writePicks(shoot, editing: ["2026-11-15/A.CR3"])
        await library.reloadPicks(of: shoot)

        // The first write is held; another Mac adds B meanwhile.
        let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let once = NSLock()
        var holding = true
        PhotoshootPicks.gate = { phase, _ in
            guard phase == .write, !Thread.isMainThread else { return }
            once.lock(); let hold = holding; holding = false; once.unlock()
            guard hold else { return }
            held.signal()
            release.wait()
        }
        let pick = Task { try await library.setPicked(["2026-11-15/C.CR3"], true, stage: .editing, in: shoot) }
        await wait(held, "the write to start")
        let unpick = Task { try await library.setPicked(["2026-11-15/A.CR3"], false, stage: .editing, in: shoot) }
        let flag = Task { try await library.setFlagged(["2026-11-15/C.CR3"], true, in: shoot) }
        await until("both changes in memory") {
            library.picks(.editing, of: shoot) == ["2026-11-15/C.CR3"] && library.flags(of: shoot) == ["2026-11-15/C.CR3"]
        }
        try writePicks(shoot, editing: ["2026-11-15/A.CR3", "2026-11-15/B.CR3"])

        // A refresh lands while the writes are waiting: it must not put A back or take C away.
        await library.reloadPicks(of: shoot)
        XCTAssertEqual(library.picks(.editing, of: shoot), ["2026-11-15/C.CR3"])
        XCTAssertEqual(library.flags(of: shoot), ["2026-11-15/C.CR3"])

        release.signal()
        try await pick.value
        try await unpick.value
        try await flag.value
        XCTAssertEqual(editingNames(picksFile(shoot)), ["2026-11-15/B.CR3", "2026-11-15/C.CR3"], "in click order, over the other Mac's B")
        XCTAssertEqual(library.picks(.editing, of: shoot), ["2026-11-15/B.CR3", "2026-11-15/C.CR3"], "memory matches the file once every write is done")
        XCTAssertEqual(library.flags(of: shoot), ["2026-11-15/C.CR3"])
    }

    func testARefusedWriteSurfacesTodaysNoticeAndPutsTheMarksBack() async throws {
        let library = library()
        let shoot = try photoshoot("Newer", in: library)
        let url = shoot.folder.appending(path: PhotoshootPicks.fileName)
        try Data(#"{"version": 9, "stages": {"editing": {"files": {"2026-11-15/A.CR3": {"selected": "2026-11-15T10:00:00Z"}}}}}"#.utf8).write(to: url)
        let before = try Data(contentsOf: url)
        await library.reloadPicks(of: shoot)
        XCTAssertEqual(library.picks(.editing, of: shoot), ["2026-11-15/A.CR3"])
        do {
            try await library.setPicked(["2026-11-15/B.CR3"], true, stage: .editing, in: shoot)
            XCTFail("a newer picks.json is never rewritten")
        } catch {
            XCTAssertEqual(error.localizedDescription, "picks.json was written by a newer LightTable, so it was left as it is")
        }
        await until("the marks back as they are on disk") { library.picks(.editing, of: shoot) == ["2026-11-15/A.CR3"] }
        XCTAssertEqual(try Data(contentsOf: url), before, "left exactly as it was")
    }

    /// Review fix 8: against bytes committed in the repo, with the two paths that differ per run put back as tokens.
    func testPicksJSONIsWrittenByteForByteAsTheGoldenCopy() async throws {
        let library = library()
        let shoot = try photoshoot("Bytes", in: library)
        let now = Date(timeIntervalSince1970: 1_763_200_000)
        try await library.setPicked(["2026-11-15/A.CR3", "2026-11-15/B.CR3"], true, stage: .editing, in: shoot, now: now)
        try await library.setPicked(["Rooftops-01.jpg"], true, stage: .finals, in: shoot, now: now)
        try await library.setFlagged(["2026-11-15/B.CR3"], true, in: shoot, now: now)
        let written = String(decoding: try Data(contentsOf: shoot.folder.appending(path: PhotoshootPicks.fileName)), as: UTF8.self)
            .replacingOccurrences(of: shoot.record.photoDumpPath, with: "<ORIGINALS>")
            .replacingOccurrences(of: shoot.record.finalsPath, with: "<FINALS>")
            .replacingOccurrences(of: shoot.record.id, with: "<PHOTOSHOOT>")
        let golden = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/golden/picks-alpha53.json")
        guard let expected = try? String(contentsOf: golden, encoding: .utf8) else {
            try written.write(to: fm.testTemporaryDirectory.appending(path: "picks-alpha53.json"), atomically: true, encoding: .utf8)
            return XCTFail("no golden copy at \(golden.path)")
        }
        XCTAssertEqual(written, expected)
    }

    // MARK: Review fixes

    private func holdOnce(_ phase: PhotoshootPicks.Phase, _ held: DispatchSemaphore, _ release: DispatchSemaphore) {
        let once = NSLock()
        var holding = true
        PhotoshootPicks.gate = { p, _ in
            guard p == phase, !Thread.isMainThread else { return }
            once.lock(); let hold = holding; holding = false; once.unlock()
            guard hold else { return }
            held.signal()
            release.wait()
        }
    }

    /// 1. Quitting waits for every picks.json write still on its way, then quits.
    func testQuittingWaitsForAPickStillBeingWritten() async throws {
        let library = library()
        let shoot = try photoshoot("Quit", in: library)
        await library.reloadPicks(of: shoot)
        XCTAssertEqual(library.terminationReply { _, _ in XCTFail("nothing to wait for") }, .terminateNow)

        let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        holdOnce(.write, held, release)
        let write = library.apply(.pick, to: ["2026-11-15/A.CR3"], side: .originals, in: shoot)
        await wait(held, "the write to start")
        var replied: (quit: Bool, notice: String?)?
        XCTAssertEqual(library.terminationReply(timeout: .seconds(20)) { replied = ($0, $1) }, .terminateLater, "quitting waits")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(replied?.quit, "not while the write is held")
        release.signal()
        try await write.value
        await until("the app to be told it may quit") { replied != nil }
        XCTAssertEqual(replied?.quit, true)
        XCTAssertNil(replied?.notice)
        XCTAssertEqual(editingNames(picksFile(shoot)), ["2026-11-15/A.CR3"], "on disk before the app quits")
    }

    func testQuittingGivesUpAfterTheTimeoutWithANotice() async throws {
        let library = library()
        let shoot = try photoshoot("Stuck", in: library)
        await library.reloadPicks(of: shoot)
        let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        holdOnce(.write, held, release)
        let write = library.apply(.flag, to: ["2026-11-15/A.CR3"], side: .originals, in: shoot)
        await wait(held, "the write to start")
        var replied: (quit: Bool, notice: String?)?
        XCTAssertEqual(library.terminationReply(timeout: .milliseconds(200)) { replied = ($0, $1) }, .terminateLater)
        await until("the timeout") { replied != nil }
        XCTAssertEqual(replied?.quit, true)
        XCTAssertEqual(replied?.notice, Library.unsavedPicksNotice)
        release.signal()
        try await write.value
    }

    /// 2. An activation arriving while launch reads gallery.json never stands in for launch's own refresh.
    func testAnActivationDuringLaunchsGalleryReadsDoesNotSkipTheLaunchRefresh() async throws {
        let first = library()
        var galleries: [URL] = []
        for i in 0..<3 {
            let shoot = try photoshoot("Gallery shoot \(i)", in: first)
            galleries += first.galleries(of: shoot).map(\.folder)
        }
        let library = library()
        // One photoshoot this library already knows (as one remembered at launch would be), with its gallery.
        _ = try photoshoot("Known", in: library)
        // The first gallery.json read and the first photoshoot.json read off the main thread are each held once.
        let galleryHeld = DispatchSemaphore(value: 0), galleryGo = DispatchSemaphore(value: 0)
        let recordHeld = DispatchSemaphore(value: 0), recordGo = DispatchSemaphore(value: 0)
        let once = NSLock()
        var waiting: Set<String> = [Gallery.sidecarName, PhotoshootRecord.fileName]
        FileReads.hold = { url in
            guard !Thread.isMainThread else { return }
            once.lock(); let hold = waiting.remove(url.lastPathComponent) != nil; once.unlock()
            guard hold else { return }
            if url.lastPathComponent == Gallery.sidecarName { galleryHeld.signal(); galleryGo.wait() } else { recordHeld.signal(); recordGo.wait() }
        }
        defer { FileReads.hold = nil }
        // The other galleries are remembered: their photoshoots are found beside them, by the launch refresh.
        let launch = Task { await library.launch(galleries: galleries, photoshoots: []) }
        await wait(galleryHeld, "launch to read gallery.json")
        // The window's first activation arrives while launch is still reading; its refresh, if it runs, is held reading records.
        let activation = Task { await library.refreshAll(.activation) }
        _ = await Task.detached { recordHeld.wait(timeout: .now() + 1) }.value
        galleryGo.signal()
        try await Task.sleep(for: .milliseconds(200))
        recordGo.signal()
        await launch.value
        await activation.value
        XCTAssertEqual(library.galleries.count, 4)
        XCTAssertTrue(library.galleries.allSatisfy(\.scanned), "every gallery's folder was read by the launch refresh")
        XCTAssertEqual(library.photoshoots.count, 4, "the photoshoots beside the galleries were found")
        XCTAssertEqual(library.refreshCount, 1, "one refresh, the launch's")
    }

    /// 3. Delete waits for the photoshoot's picks, so its question never skips "selected for editing".
    func testDeleteWaitsForThePicksBeforeAsking() async throws {
        let library = library()
        let shoot = try photoshoot("Delete", in: library)
        let working = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        try fm.createDirectory(at: working.appending(path: "2026-11-15"), withIntermediateDirectories: true)
        try Data("fake".utf8).write(to: working.appending(path: "2026-11-15/A.JPG"))
        try writePicks(shoot, editing: ["2026-11-15/A.JPG"])
        XCTAssertFalse(library.picksReady(shoot))
        let plan = await library.deletePlan(["2026-11-15/A.JPG"], of: shoot)
        let group = try XCTUnwrap(plan)
        XCTAssertTrue(CheckedDelete.question(group).message.contains("selected for editing"), CheckedDelete.question(group).message)
    }

    /// 4. A failed save keeps its notice after a later success, and says what happened to the mark.
    func testAFailedSaveKeepsItsNoticeAfterALaterSuccess() async throws {
        let library = library()
        let shoot = try photoshoot("Fails", in: library)
        let url = shoot.folder.appending(path: PhotoshootPicks.fileName)
        try Data(#"{"version": 9}"#.utf8).write(to: url)
        await library.reloadPicks(of: shoot)
        let count = NSLock()
        var writes = 0
        PhotoshootPicks.gate = { phase, _ in
            guard phase == .write else { return }
            count.lock(); writes += 1; let n = writes; count.unlock()
            // Between the two clicks the newer file is put right, so the first is refused and the second saved.
            if n == 2 { try? Data(#"{"version": 1}"#.utf8).write(to: url) }
        }
        let first = library.apply(.pick, to: ["2026-11-15/A.CR3"], side: .originals, in: shoot)
        let second = library.apply(.pick, to: ["2026-11-15/B.CR3"], side: .originals, in: shoot)
        do { try await first.value; XCTFail("refused") } catch {}
        try await second.value
        XCTAssertEqual(library.picks(.editing, of: shoot), ["2026-11-15/B.CR3"], "the marks show what picks.json holds")
        XCTAssertEqual(library.picksProblem(of: shoot),
                       "Couldn't save Select for Editing: picks.json was written by a newer LightTable, so it was left as it is. "
                       + "It is not selected for editing.", "the later success does not clear it")
        library.dismissPicksProblem(shoot)
        XCTAssertNil(library.picksProblem(of: shoot))
    }

    /// 5. Of two reads of the same picks.json, an older one landing late never replaces the newer.
    func testAnOlderPicksReadNeverLandsOverANewerOne() async throws {
        let library = library()
        let shoot = try photoshoot("Reads", in: library)
        try writePicks(shoot, editing: ["2026-11-15/Old.CR3"])
        let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        holdOnce(.read, held, release)
        let older = Task { await library.reloadPicks(of: shoot) }
        await wait(held, "the first read")
        try writePicks(shoot, editing: ["2026-11-15/New.CR3"])
        await library.reloadPicks(of: shoot)
        XCTAssertEqual(library.picks(.editing, of: shoot), ["2026-11-15/New.CR3"])
        release.signal()
        await older.value
        XCTAssertEqual(library.picks(.editing, of: shoot), ["2026-11-15/New.CR3"], "the older read was dropped")
    }

    /// 8. The recorder: a main-thread blank check counts, and a coordinated read is noted before it waits.
    func testTheRecorderSeesBlankChecksAndReadsBeforeTheyWait() throws {
        let file = root.appending(path: "blank.json")
        try Data("  \n".utf8).write(to: file)
        _ = mainThreadReads()
        XCTAssertTrue(JSONFile.isBlank(file))
        XCTAssertEqual(mainThreadReads().count, 1, "isBlank reads the file")
        var noted: [String] = []
        FileReads.hold = { url in noted.append(url.lastPathComponent) }
        defer { FileReads.hold = nil }
        _ = ClientStore.read(folder: root.appending(path: "No Such Client"))
        XCTAssertEqual(noted.first, ClientStore.fileName, "noted on entry, before the coordinator is asked")
        XCTAssertFalse(mainThreadReads().isEmpty, "a read of a client.json that is not there is counted too")
    }

    // MARK: Review fixes 2

    /// 1. A failed save says what the mark now is, by action: set actions "not", clear actions "still".
    func testAFailedSaveSaysWhatTheMarkIsNowForEveryAction() async throws {
        let library = library()
        let shoot = try photoshoot("Words", in: library)
        try Data(#"{"version": 9, "stages": {"editing": {"files": {"2026-11-15/A.CR3": {"selected": "2026-11-15T10:00:00Z"}, "2026-11-15/C.CR3": {"selected": "2026-11-15T10:00:00Z"}}}, "finals": {"files": {"F.jpg": {"selected": "2026-11-15T10:00:00Z"}}}}, "flags": {"deletion": {"files": {"2026-11-15/A.CR3": {"flagged": "2026-11-15T10:00:00Z"}, "2026-11-15/C.CR3": {"flagged": "2026-11-15T10:00:00Z"}}}}}"#.utf8)
            .write(to: shoot.folder.appending(path: PhotoshootPicks.fileName))
        await library.reloadPicks(of: shoot)
        let newer = "picks.json was written by a newer LightTable, so it was left as it is"
        let cases: [(CheckedAction, PhotoshootSide, Set<String>, String)] = [
            (.pick, .originals, ["2026-11-15/B.CR3"], "It is not selected for editing."),
            (.unpick, .originals, ["2026-11-15/A.CR3"], "It is still selected for editing."),
            (.unpick, .originals, ["2026-11-15/A.CR3", "2026-11-15/C.CR3"], "They are still selected for editing."),
            (.flag, .originals, ["2026-11-15/B.CR3"], "It is not rejected."),
            (.unflag, .originals, ["2026-11-15/A.CR3"], "It is still rejected."),
            (.unflag, .originals, ["2026-11-15/A.CR3", "2026-11-15/C.CR3"], "They are still rejected."),
            (.pick, .finals, ["G.jpg"], "It is not selected as final."),
            (.unpick, .finals, ["F.jpg"], "It is still selected as final."),
        ]
        for (action, side, names, outcome) in cases {
            do {
                try await library.apply(action, to: names, side: side, in: shoot).value
                XCTFail("a newer picks.json is never rewritten")
            } catch {}
            XCTAssertEqual(library.picksProblem(of: shoot), "Couldn't save \(action.label(side)): \(newer). \(outcome)", "\(action) on \(side)")
        }
        XCTAssertEqual(library.flags(of: shoot), ["2026-11-15/A.CR3", "2026-11-15/C.CR3"], "the flags come back from picks.json, as the notice says")
        XCTAssertEqual(library.picks(.editing, of: shoot), ["2026-11-15/A.CR3", "2026-11-15/C.CR3"])
    }

    /// 2. Delete waits for a write in flight; the read it makes is not dropped, so the question warns of picks.
    func testDeleteWaitsForAWriteInFlightBeforeAsking() async throws {
        let library = library()
        let shoot = try photoshoot("Delete in flight", in: library)
        let working = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        try fm.createDirectory(at: working.appending(path: "2026-11-15"), withIntermediateDirectories: true)
        try Data("fake".utf8).write(to: working.appending(path: "2026-11-15/A.JPG"))
        try writePicks(shoot, editing: ["2026-11-15/A.JPG"])
        let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        holdOnce(.write, held, release)
        let flag = library.apply(.flag, to: ["2026-11-15/A.JPG"], side: .originals, in: shoot)
        await wait(held, "the flag's write")
        let plan = Task { await library.deletePlan(["2026-11-15/A.JPG"], of: shoot) }
        try await Task.sleep(for: .milliseconds(150))
        release.signal()
        try await flag.value
        let planned = await plan.value
        let group = try XCTUnwrap(planned)
        XCTAssertTrue(CheckedDelete.question(group).message.contains("selected for editing"), CheckedDelete.question(group).message)
    }

    /// 3. A picks.json that is there but can't be read is never shown as "no picks", and Delete refuses for it.
    func testAnUnreadablePicksFileIsNeverShownAsNoPicks() async throws {
        let library = library()
        let corrupt = try photoshoot("Corrupt", in: library)
        try Data("{ not json".utf8).write(to: corrupt.folder.appending(path: PhotoshootPicks.fileName))
        let locked = try photoshoot("Locked", in: library)
        try writePicks(locked, editing: ["2026-11-15/A.CR3"])
        let lockedFile = locked.folder.appending(path: PhotoshootPicks.fileName)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedFile.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: lockedFile.path) }
        for shoot in [corrupt, locked] {
            await library.reloadPicks(of: shoot)
            XCTAssertFalse(library.picksReady(shoot), "\(shoot.record.name): not ready")
            XCTAssertEqual(library.picksReadProblem(of: shoot), Library.unreadablePicksNotice, shoot.record.name)
            let plan = await library.deletePlan(["2026-11-15/A.CR3"], of: shoot)
            XCTAssertNil(plan, "\(shoot.record.name): Delete refuses")
        }
        // A missing picks.json is a photoshoot with no picks yet: ready, empty, no notice.
        let fresh = try photoshoot("Fresh", in: library)
        await library.reloadPicks(of: fresh)
        XCTAssertTrue(library.picksReady(fresh))
        XCTAssertNil(library.picksReadProblem(of: fresh))
        // A newer picks.json is read as well as it can be (docs/DATA-COMPATIBILITY.md); only writing it is refused.
        let newer = try photoshoot("Newer", in: library)
        try Data(#"{"version": 9, "stages": {"editing": {"files": {"2026-11-15/A.CR3": {}}}}}"#.utf8).write(to: newer.folder.appending(path: PhotoshootPicks.fileName))
        await library.reloadPicks(of: newer)
        XCTAssertTrue(library.picksReady(newer))
        XCTAssertEqual(library.picks(.editing, of: newer), ["2026-11-15/A.CR3"])
    }

    func testBatchDeleteLeavesOutAPhotoshootWhosePicksCannotBeRead() async throws {
        let library = library()
        let shoot = try photoshoot("Went bad", in: library)
        let working = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        try fm.createDirectory(at: working.appending(path: "2026-11-15"), withIntermediateDirectories: true)
        try Data("fake".utf8).write(to: working.appending(path: "2026-11-15/A.JPG"))
        try await library.setFlagged(["2026-11-15/A.JPG"], true, in: shoot)
        let before = await library.batchDeletePlan()
        XCTAssertEqual(before.count, 1)
        // picks.json goes bad (another Mac, a half-synced file) and the screen reads it again.
        try Data("{ not json".utf8).write(to: shoot.folder.appending(path: PhotoshootPicks.fileName))
        await library.reloadPicks(of: shoot)
        let after = await library.batchDeletePlan()
        XCTAssertEqual(after.count, 0, "its flags can't be trusted, so nothing of it is listed")
        XCTAssertEqual(library.photoshootsWithUnreadablePicks().map(\.id), [shoot.id], "and the sheet can say why")
    }

    /// 4. Quitting waits for a Batch Delete run too.
    func testQuittingWaitsForABatchDeleteRun() async throws {
        let library = library()
        let shoot = try photoshoot("Batch", in: library)
        let working = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        try fm.createDirectory(at: working.appending(path: "2026-11-15"), withIntermediateDirectories: true)
        try Data("fake".utf8).write(to: working.appending(path: "2026-11-15/A.JPG"))
        try await library.setFlagged(["2026-11-15/A.JPG"], true, in: shoot)
        let plan = await library.batchDeletePlan()
        let trash = root.appending(path: "Test Trash", directoryHint: .isDirectory)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        let entered = DispatchSemaphore(value: 0), go = DispatchSemaphore(value: 0)
        let once = NSLock()
        var first = true
        let run = Task {
            await library.startBatchDelete(plan, excluding: []) { url in
                once.lock(); let hold = first; first = false; once.unlock()
                if hold { entered.signal(); go.wait() }
                try FileManager.default.moveItem(at: url, to: trash.appending(path: "\(UUID().uuidString)-\(url.lastPathComponent)"))
            }
        }
        await wait(entered, "the run to start moving")
        var replied: (quit: Bool, notice: String?)?
        XCTAssertEqual(library.terminationReply(timeout: .seconds(20)) { replied = ($0, $1) }, .terminateLater, "quitting waits for the run")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(replied?.quit)
        go.signal()
        let outcome = await run.value
        XCTAssertEqual(outcome.moved, 1)
        await until("the app to be told it may quit") { replied != nil }
        XCTAssertEqual(replied?.quit, true)
        XCTAssertNil(replied?.notice)
    }

    /// 6. Artemis's read at once counts as the newest, so an older read in flight never lands over it.
    func testArtemissReadIsNotOvertakenByAnOlderRead() async throws {
        let library = library()
        let shoot = try photoshoot("Assistant", in: library)
        try writePicks(shoot, editing: ["2026-11-15/Old.CR3"])
        let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        holdOnce(.read, held, release)
        let older = Task { await library.reloadPicks(of: shoot) }
        await wait(held, "the older read")
        try writePicks(shoot, editing: ["2026-11-15/New.CR3"])
        XCTAssertEqual(library.currentPicks(of: shoot)?.names(.editing), ["2026-11-15/New.CR3"])
        release.signal()
        await older.value
        XCTAssertEqual(library.picks(.editing, of: shoot), ["2026-11-15/New.CR3"], "the older read was dropped")
    }

    /// A good picks.json written straight over whatever is there (JSONFile.write rightly refuses an unreadable one).
    private func overwritePicks(_ shoot: Photoshoot, editing: [String]) throws {
        let files = Dictionary(uniqueKeysWithValues: editing.map { ($0, ["selected": "2026-11-15T10:00:00Z"]) })
        try JSONSerialization.data(withJSONObject: ["version": 1, "stages": ["editing": ["files": files]]])
            .write(to: shoot.folder.appending(path: PhotoshootPicks.fileName))
    }

    // MARK: Review fixes 3

    /// 1. A failed save on a mixed selection speaks only of the files whose mark would have changed.
    func testAFailedSaveOnAMixedSelectionSpeaksOnlyOfTheFilesThatWouldHaveChanged() async throws {
        let library = library()
        let shoot = try photoshoot("Mixed", in: library)
        try Data(#"{"version": 9, "stages": {"editing": {"files": {"2026-11-15/A.CR3": {"selected": "2026-11-15T10:00:00Z"}}}}, "flags": {"deletion": {"files": {"2026-11-15/A.CR3": {"flagged": "2026-11-15T10:00:00Z"}, "2026-11-15/C.CR3": {"flagged": "2026-11-15T10:00:00Z"}}}}}"#.utf8)
            .write(to: shoot.folder.appending(path: PhotoshootPicks.fileName))
        await library.reloadPicks(of: shoot)
        let newer = "picks.json was written by a newer LightTable, so it was left as it is"
        let cases: [(CheckedAction, Set<String>, String)] = [
            (.flag, ["2026-11-15/A.CR3", "2026-11-15/B.CR3", "2026-11-15/C.CR3"],
             "Of the 3, the 1 that would have changed is not rejected; the other marks are as picks.json holds them."),
            (.unflag, ["2026-11-15/A.CR3", "2026-11-15/B.CR3"],
             "Of the 2, the 1 that would have changed is still rejected; the other marks are as picks.json holds them."),
            (.pick, ["2026-11-15/A.CR3", "2026-11-15/B.CR3", "2026-11-15/D.CR3"],
             "Of the 3, the 2 that would have changed are not selected for editing; the other marks are as picks.json holds them."),
        ]
        for (action, names, outcome) in cases {
            do { try await library.apply(action, to: names, side: .originals, in: shoot).value; XCTFail("refused") } catch {}
            XCTAssertEqual(library.picksProblem(of: shoot), "Couldn't save \(action.label(.originals)): \(newer). \(outcome)", "\(action)")
        }
        XCTAssertEqual(library.flags(of: shoot), ["2026-11-15/A.CR3", "2026-11-15/C.CR3"], "the two already flagged are still flagged")
    }

    /// PICK3 and Decision mode: a pick's or a rejection's stars are a second write. When the first fails and the second
    /// could be saved, the stars are left alone too, and the notice is about the mark that was asked for.
    func testAFailedPickOrRejectionLeavesItsStarsAlone() async throws {
        let library = library()
        let shoot = try photoshoot("Companion", in: library)
        let url = shoot.folder.appending(path: PhotoshootPicks.fileName)
        await library.reloadPicks(of: shoot)
        try await library.mark(["2026-11-15/A.CR3"], .rating(4), side: .originals, in: shoot, selectRated: false).value
        let good = try Data(contentsOf: url)
        for (action, name) in [(CheckedAction.pick, "2026-11-15/B.CR3"), (.flag, "2026-11-15/A.CR3")] {
            try good.write(to: url)
            await library.reloadPicks(of: shoot)
            let before = library.ratings(.originals, of: shoot)
            XCTAssertEqual(before, ["2026-11-15/A.CR3": 4])
            // The first write finds a file it must refuse; the next would find it good again.
            let lock = NSLock()
            var writes = 0
            PhotoshootPicks.gate = { phase, _ in
                guard phase == .write else { return }
                lock.lock(); writes += 1; let n = writes; lock.unlock()
                try? (n == 1 ? Data(#"{"version": 9}"#.utf8) : good).write(to: url)
            }
            do { try await library.apply(action, to: [name], side: .originals, in: shoot).value; XCTFail("refused") } catch {}
            PhotoshootPicks.gate = nil
            XCTAssertEqual(writes, 1, "\(action): its stars were never written")
            XCTAssertTrue(library.picksProblem(of: shoot)?.hasPrefix("Couldn't save \(action.label(.originals)):") == true,
                          library.picksProblem(of: shoot) ?? "no notice")
            try good.write(to: url)
            await library.reloadPicks(of: shoot)
            XCTAssertEqual(library.ratings(.originals, of: shoot), before)
        }
    }

    /// SCAN1 and Decision mode: a rating that also selects the photo or takes its rejection off is two writes. When the
    /// rating fails and the second could be saved, the second is not made either, and the notice is about the rating.
    func testAFailedRatingLeavesTheSelectionAndTheRejectionAlone() async throws {
        let library = library()
        let shoot = try photoshoot("Rating", in: library)
        let url = shoot.folder.appending(path: PhotoshootPicks.fileName)
        await library.reloadPicks(of: shoot)
        try await library.queueFlagged(["2026-11-15/A.CR3"], true, in: shoot).value
        let good = try Data(contentsOf: url)
        for (name, selecting) in [("2026-11-15/B.CR3", true), ("2026-11-15/A.CR3", false), ("2026-11-15/A.CR3", true)] {
            try good.write(to: url)
            await library.reloadPicks(of: shoot)
            let lock = NSLock()
            var writes = 0
            PhotoshootPicks.gate = { phase, _ in
                guard phase == .write else { return }
                lock.lock(); writes += 1; let n = writes; lock.unlock()
                try? (n == 1 ? Data(#"{"version": 9}"#.utf8) : good).write(to: url)
            }
            let change = PhotoChange.rating(4)
            do { try await library.mark([name], change, side: .originals, in: shoot, selectRated: selecting).value; XCTFail("refused") } catch {}
            PhotoshootPicks.gate = nil
            XCTAssertEqual(writes, 1, "\(name): the second write was never made")
            XCTAssertTrue(library.picksProblem(of: shoot)?.hasPrefix("Couldn't save \(change.label):") == true, library.picksProblem(of: shoot) ?? "no notice")
            try good.write(to: url)
            await library.reloadPicks(of: shoot)
            XCTAssertEqual(library.ratings(.originals, of: shoot), [:])
            XCTAssertEqual(library.picks(.editing, of: shoot), [])
            XCTAssertEqual(library.flags(of: shoot), ["2026-11-15/A.CR3"])
        }
        // Saved, all three land.
        try await library.mark(["2026-11-15/A.CR3"], .rating(4), side: .originals, in: shoot, selectRated: true).value
        await library.reloadPicks(of: shoot)
        XCTAssertEqual(library.ratings(.originals, of: shoot), ["2026-11-15/A.CR3": 4])
        XCTAssertEqual(library.picks(.editing, of: shoot), ["2026-11-15/A.CR3"])
        XCTAssertEqual(library.flags(of: shoot), [])
    }

    /// 1. With picks.json unreadable, an action changes nothing and says so, never "It is not flagged".
    func testAnActionOnUnreadablePicksChangesNothingAndSaysSo() async throws {
        let library = library()
        let shoot = try photoshoot("Unreadable action", in: library)
        let url = shoot.folder.appending(path: PhotoshootPicks.fileName)
        try Data("{ not json".utf8).write(to: url)
        await library.reloadPicks(of: shoot)
        XCTAssertNotNil(library.picksReadProblem(of: shoot))
        do { try await library.apply(.flag, to: ["2026-11-15/A.CR3"], side: .originals, in: shoot).value; XCTFail("refused") } catch {}
        XCTAssertEqual(library.picksProblem(of: shoot), "Couldn't save Reject: this photoshoot's picks.json can't be read, so nothing was changed.")
        XCTAssertEqual(try Data(contentsOf: url), Data("{ not json".utf8))
        XCTAssertFalse(library.picksReady(shoot))
    }

    /// 2. A write that succeeds but whose reading back fails never lands as "no picks".
    func testAFailedReadingBackAfterAWriteNeverLandsAsNoPicks() async throws {
        let library = library()
        let shoot = try photoshoot("Read back", in: library)
        try writePicks(shoot, editing: ["2026-11-15/A.CR3"])
        await library.reloadPicks(of: shoot)
        let url = shoot.folder.appending(path: PhotoshootPicks.fileName)
        // The write's own read before it writes is the first note off the main thread; its reading back is the second.
        let count = NSLock()
        var notes = 0
        FileReads.hold = { seen in
            guard seen.lastPathComponent == PhotoshootPicks.fileName, !Thread.isMainThread else { return }
            count.lock(); notes += 1; let n = notes; count.unlock()
            if n == 2 { try? Data("{ not json".utf8).write(to: url) }
        }
        defer { FileReads.hold = nil }
        try await library.setPicked(["2026-11-15/B.CR3"], true, stage: .editing, in: shoot)
        XCTAssertFalse(library.picksReady(shoot), "not ready: the file could not be read back")
        XCTAssertEqual(library.picksReadProblem(of: shoot), Library.unreadablePicksNotice)
        XCTAssertEqual(library.picks(.editing, of: shoot), [], "no marks, not an empty 'no picks' photoshoot")
    }

    /// 3. "Picks can't be read" clears itself on the next refresh once picks.json is readable again.
    func testUnreadablePicksAreTriedAgainOnTheNextRefresh() async throws {
        let library = library()
        let shoot = try photoshoot("Retry", in: library)
        try Data("{ not json".utf8).write(to: shoot.folder.appending(path: PhotoshootPicks.fileName))
        await library.reloadPicks(of: shoot)
        XCTAssertNotNil(library.picksReadProblem(of: shoot))
        XCTAssertTrue(Library.unreadablePicksNotice.contains("tries again when it comes to the front"), Library.unreadablePicksNotice)
        try overwritePicks(shoot, editing: ["2026-11-15/A.CR3"])
        await library.refreshAll(.explicit)
        XCTAssertTrue(library.picksReady(shoot))
        XCTAssertNil(library.picksReadProblem(of: shoot))
        XCTAssertEqual(library.picks(.editing, of: shoot), ["2026-11-15/A.CR3"])
    }

    /// 4. Batch Delete names every photoshoot it leaves out, with why.
    func testBatchDeleteNamesEveryPhotoshootItLeavesOut() async throws {
        let library = library()
        let bad = try photoshoot("Went bad", in: library)
        try Data("{ not json".utf8).write(to: bad.folder.appending(path: PhotoshootPicks.fileName))
        let busy = try photoshoot("Busy", in: library)
        let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        holdOnce(.write, held, release)
        let flag = library.apply(.flag, to: ["2026-11-15/A.CR3"], side: .originals, in: busy)
        await wait(held, "the write")
        _ = await library.batchDeletePlan()
        XCTAssertEqual(Set(library.batchDeleteLeftOut), ["Went bad (its picks can't be read)", "Busy (its picks are still being saved)"])
        release.signal()
        try await flag.value
        _ = await library.batchDeletePlan()
        XCTAssertEqual(library.batchDeleteLeftOut, ["Went bad (its picks can't be read)"])
    }

    /// 5. Delete's own read never undoes a newer read that landed meanwhile.
    func testDeletesOwnReadNeverUndoesANewerRead() async throws {
        let library = library()
        let shoot = try photoshoot("Delete own read", in: library)
        let working = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        try fm.createDirectory(at: working.appending(path: "2026-11-15"), withIntermediateDirectories: true)
        try Data("fake".utf8).write(to: working.appending(path: "2026-11-15/A.JPG"))
        let url = shoot.folder.appending(path: PhotoshootPicks.fileName)
        try Data("{ not json".utf8).write(to: url)
        // The second read off the main thread (Delete's own, after its reload found the file unreadable) is held.
        let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let count = NSLock()
        var reads = 0
        PhotoshootPicks.gate = { phase, _ in
            guard phase == .read, !Thread.isMainThread else { return }
            count.lock(); reads += 1; let n = reads; count.unlock()
            if n == 2 { held.signal(); release.wait() }
        }
        let plan = Task { await library.deletePlan(["2026-11-15/A.JPG"], of: shoot) }
        await wait(held, "Delete's own read")
        try overwritePicks(shoot, editing: ["2026-11-15/A.JPG"])
        await library.reloadPicks(of: shoot)
        XCTAssertTrue(library.picksReady(shoot))
        release.signal()
        let planned = await plan.value
        XCTAssertTrue(library.picksReady(shoot), "the newer read stands")
        XCTAssertEqual(library.picks(.editing, of: shoot), ["2026-11-15/A.JPG"])
        XCTAssertNil(library.picksReadProblem(of: shoot))
        let group = try XCTUnwrap(planned, "planned from the newer picks")
        XCTAssertTrue(CheckedDelete.question(group).message.contains("selected for editing"))
    }

    /// 6. Quitting during a Batch Delete run that outlasts the wait says what happened to the run.
    func testQuittingDuringALongBatchDeleteSaysTheRunWasStopped() async throws {
        let library = library()
        let shoot = try photoshoot("Long run", in: library)
        let working = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        try fm.createDirectory(at: working.appending(path: "2026-11-15"), withIntermediateDirectories: true)
        for name in ["A", "B"] { try Data("fake".utf8).write(to: working.appending(path: "2026-11-15/\(name).JPG")) }
        try await library.setFlagged(["2026-11-15/A.JPG", "2026-11-15/B.JPG"], true, in: shoot)
        let plan = await library.batchDeletePlan()
        let trash = root.appending(path: "Test Trash", directoryHint: .isDirectory)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        let entered = DispatchSemaphore(value: 0), go = DispatchSemaphore(value: 0)
        let once = NSLock()
        var first = true
        let run = Task {
            await library.startBatchDelete(plan, excluding: []) { url in
                once.lock(); let hold = first; first = false; once.unlock()
                if hold { entered.signal(); go.wait() }
                try FileManager.default.moveItem(at: url, to: trash.appending(path: "\(UUID().uuidString)-\(url.lastPathComponent)"))
            }
        }
        await wait(entered, "the run to start moving")
        var replied: (quit: Bool, notice: String?)?
        XCTAssertEqual(library.terminationReply(timeout: .milliseconds(200)) { replied = ($0, $1) }, .terminateLater)
        await until("the timeout") { replied != nil }
        XCTAssertEqual(replied?.notice, Library.stoppedBatchDeleteNotice(originals: 2))
        XCTAssertEqual(Library.stoppedBatchDeleteNotice(originals: 2),
                       "LightTable quit while Batch Delete was moving 2 originals to the Trash, so the run stopped partway: some of them may still be in the RAW Workbench and still flagged, and Batch Delete lists those next time.")
        go.signal()
        _ = await run.value
    }

    /// 7. An iCloud copy not downloaded yet (only `.picks.json.icloud` there) is unreadable, not "no picks".
    func testAnICloudPlaceholderIsUnreadableNotEmpty() async throws {
        let library = library()
        let shoot = try photoshoot("Placeholder", in: library)
        try Data("bplist00".utf8).write(to: shoot.folder.appending(path: ".picks.json.icloud"))
        XCTAssertNil(PhotoshootPicks.readChecked(in: shoot.folder))
        await library.reloadPicks(of: shoot)
        XCTAssertFalse(library.picksReady(shoot))
        XCTAssertNotNil(library.picksReadProblem(of: shoot))
    }
}
