//
//  AlphaFiftyFourTests.swift
//  LightTableTests
//
//  Alpha 54, a hardening slice. 1: a record file iCloud has evicted to a placeholder
//  (`.<name>.icloud`) is never written over from nothing. 2: the alpha 53 review's Delete, quit and failed-save notices.
//  4: a backup or a clean-up ending reads the photoshoot records off the main thread. Fake photoshoots in a temporary
//  folder of the test's own; nothing is ever deleted (an "evicted" file is moved aside, never removed).
//

import XCTest

@MainActor
final class AlphaFiftyFourTests: XCTestCase {
    private var root: URL!
    private var finals: URL!
    private var dump: URL!
    private var clientsFolder: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha54-\(UUID().uuidString)", directoryHint: .isDirectory)
        finals = root.appending(path: "iCloud/Photography")
        dump = root.appending(path: "RAW Workbench")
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

    private func writePicks(_ shoot: Photoshoot, editing: [String], flagged: [String] = []) throws {
        func files(_ list: [String], _ key: String) -> [String: Any] {
            Dictionary(uniqueKeysWithValues: list.map { ($0, [key: "2026-11-15T10:00:00Z"]) })
        }
        try JSONFile.write(shoot.folder.appending(path: PhotoshootPicks.fileName), version: PhotoshootPicks.version) { _ in
            ["version": 1, "photoshoot": shoot.record.id,
             "stages": ["editing": ["label": "Selected for editing", "files": files(editing, "selected")]],
             "flags": ["deletion": ["label": "Flagged for deletion", "files": files(flagged, "flagged")]]]
        }
    }

    /// iCloud's "Optimise Storage": the file goes, a small `.<name>.icloud` placeholder stays. Here the file is moved
    /// aside into the test's own folder (never removed), so it can be put back.
    @discardableResult
    private func evict(_ url: URL) throws -> (placeholder: URL, aside: URL) {
        let placeholder = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).icloud")
        let aside = root.appending(path: "Evicted/\(UUID().uuidString)/\(url.lastPathComponent)")
        try fm.createDirectory(at: aside.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: url.path) { try fm.moveItem(at: url, to: aside) }
        try Data("bplist00 placeholder \(url.lastPathComponent)".utf8).write(to: placeholder)
        return (placeholder, aside)
    }

    private func names(_ json: [String: Any]?, _ path: [String]) -> Set<String> {
        var node: Any? = json
        for key in path { node = (node as? [String: Any])?[key] }
        return Set((node as? [String: Any] ?? [:]).keys)
    }

    private func until(_ what: String, _ condition: () -> Bool) async {
        for _ in 0..<2000 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), "timed out waiting for \(what)")
    }

    private func wait(_ semaphore: DispatchSemaphore, _ what: String) async {
        let ok = await Task.detached { semaphore.wait(timeout: .now() + 10) == .success }.value
        XCTAssertTrue(ok, "timed out waiting for \(what)")
    }

    // MARK: 1. An evicted record is never written over

    static let sentence = "is still being downloaded from iCloud, so nothing was changed. Try again in a moment"

    /// Every record name LightTable writes through `JSONFile.write`: missing with its placeholder beside it, the write is
    /// refused in one plain sentence, nothing is created and the placeholder is left exactly as it was.
    func testAnEvictedRecordIsNeverWrittenOverAndItsPlaceholderIsLeftAlone() throws {
        let folder = root.appending(path: "Records", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let records = ["picks.json", "photoshoot.json", "gallery.json", "originals.json", "finals.json", "client.json", "documents.json",
                       "personas.json", "places.json", "backups.json", "manifest.json", "cleanup-run.json", "ingest-run.json"]
        for name in records {
            let url = folder.appending(path: name)
            let (placeholder, _) = try evict(url)
            let before = try Data(contentsOf: placeholder)
            XCTAssertFalse(JSONFile.isBlank(url), "\(name): an evicted file is not blank")
            XCTAssertFalse(JSONFile.storeWritable(url, current: 1), "\(name): nor a store that may be written")
            XCTAssertThrowsError(try JSONFile.write(url, version: 1) { _ in ["only": "this change"] }, name) { error in
                XCTAssertEqual(error.localizedDescription, "\(name) \(Self.sentence)")
            }
            XCTAssertFalse(fm.fileExists(atPath: url.path), "\(name): nothing created")
            XCTAssertEqual(try Data(contentsOf: placeholder), before, "\(name): the placeholder is left as it was")
        }
        // The Codable stores (personas.json, places.json) too.
        struct Store: Codable { var names: [String] }
        let store = folder.appending(path: "places.json")
        XCTAssertThrowsError(try JSONFile.write(Store(names: ["one"]), to: store, version: 1))
        XCTAssertFalse(fm.fileExists(atPath: store.path))
    }

    /// P and X on a photoshoot whose picks.json was evicted after its marks were read: nothing is written, the notice
    /// says why, and once the file is back every pick and flag is still there.
    func testPAndXOnAnEvictedPicksFileWriteNothingAndKeepEveryMark() async throws {
        let library = library()
        let shoot = try photoshoot("Evicted", in: library)
        try writePicks(shoot, editing: ["2026-11-15/A.CR3", "2026-11-15/B.CR3"], flagged: ["2026-11-15/C.CR3"])
        await library.reloadPicks(of: shoot)
        XCTAssertEqual(library.picks(.editing, of: shoot), ["2026-11-15/A.CR3", "2026-11-15/B.CR3"])
        let url = shoot.folder.appending(path: PhotoshootPicks.fileName)
        let (placeholder, aside) = try evict(url)
        let before = try Data(contentsOf: placeholder)

        do {
            try await library.apply(.pick, to: ["2026-11-15/D.CR3"], side: .originals, in: shoot).value
            XCTFail("P is refused")
        } catch {
            XCTAssertEqual(error.localizedDescription, "picks.json \(Self.sentence)")
        }
        XCTAssertFalse(fm.fileExists(atPath: url.path), "P created nothing")
        XCTAssertTrue(library.picksProblem(of: shoot)?.contains("picks.json \(Self.sentence).") == true, library.picksProblem(of: shoot) ?? "no notice")

        do {
            try await library.apply(.flag, to: ["2026-11-15/E.CR3"], side: .originals, in: shoot).value
            XCTFail("X is refused")
        } catch {
            XCTAssertEqual(error.localizedDescription, "picks.json \(Self.sentence)")
        }
        XCTAssertFalse(fm.fileExists(atPath: url.path), "X created nothing")
        XCTAssertEqual(try Data(contentsOf: placeholder), before, "the placeholder is left as it was")
        XCTAssertFalse(library.picksReady(shoot), "shown as unreadable, never as no picks")

        // iCloud brings the file back: every mark is there.
        try fm.moveItem(at: aside, to: url)
        await library.reloadPicks(of: shoot)
        XCTAssertEqual(library.picks(.editing, of: shoot), ["2026-11-15/A.CR3", "2026-11-15/B.CR3"])
        XCTAssertEqual(library.flags(of: shoot), ["2026-11-15/C.CR3"])
    }

    /// A record that is truly missing (no placeholder) is still made, as before.
    func testATrulyMissingRecordIsStillCreated() async throws {
        let folder = root.appending(path: "Fresh", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "originals.json")
        XCTAssertTrue(JSONFile.isBlank(url))
        try JSONFile.write(url, version: 1) { _ in ["files": [:]] }
        XCTAssertTrue(fm.fileExists(atPath: url.path))

        let library = library()
        let shoot = try photoshoot("Fresh", in: library)
        await library.reloadPicks(of: shoot)
        try await library.apply(.pick, to: ["2026-11-15/A.CR3"], side: .originals, in: shoot).value
        try await library.apply(.flag, to: ["2026-11-15/B.CR3"], side: .originals, in: shoot).value
        let json = JSONFile.read(shoot.folder.appending(path: PhotoshootPicks.fileName))
        XCTAssertEqual(names(json, ["stages", "editing", "files"]), ["2026-11-15/A.CR3"])
        XCTAssertEqual(names(json, ["flags", "deletion", "files"]), ["2026-11-15/B.CR3"])
    }

    // MARK: 2. The alpha 53 review's Delete, quit and failed-save notices

    /// Holds the first `count` picks.json writes made off the main thread, each until its own release.
    private func holdWrites(_ count: Int) -> [(held: DispatchSemaphore, release: DispatchSemaphore)] {
        let gates = (0..<count).map { _ in (held: DispatchSemaphore(value: 0), release: DispatchSemaphore(value: 0)) }
        let lock = NSLock()
        var n = 0
        PhotoshootPicks.gate = { phase, _ in
            guard phase == .write, !Thread.isMainThread else { return }
            lock.lock(); let at = n; n += 1; lock.unlock()
            guard at < gates.count else { return }
            gates[at].held.signal()
            gates[at].release.wait()
        }
        return gates
    }

    /// (a) Delete's own read dropped for a change in flight, with no unreadable mark set: Delete says it is waiting,
    /// and never plans from empty picks.
    func testDeleteSaysItIsWaitingWhenItsOwnReadIsDroppedAndNothingMarkedThePicksUnreadable() async throws {
        let library = library()
        let shoot = try photoshoot("Delete waits", in: library)
        let working = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        try fm.createDirectory(at: working.appending(path: "2026-11-15"), withIntermediateDirectories: true)
        try Data("fake".utf8).write(to: working.appending(path: "2026-11-15/A.JPG"))
        try Data("{ not json".utf8).write(to: shoot.folder.appending(path: PhotoshootPicks.fileName))
        // Delete's first read (the reload) is held; meanwhile P is pressed, and its write is held in turn.
        let readHeld = DispatchSemaphore(value: 0), readGo = DispatchSemaphore(value: 0)
        let writeHeld = DispatchSemaphore(value: 0), writeGo = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var reads = 0
        PhotoshootPicks.gate = { phase, _ in
            guard !Thread.isMainThread else { return }
            if phase == .write { writeHeld.signal(); writeGo.wait(); return }
            lock.lock(); reads += 1; let n = reads; lock.unlock()
            if n == 1 { readHeld.signal(); readGo.wait() }
        }
        let plan = Task { await library.deletePlan(["2026-11-15/A.JPG"], of: shoot) }
        await wait(readHeld, "Delete's read")
        let pick = library.apply(.pick, to: ["2026-11-15/A.JPG"], side: .originals, in: shoot)
        await wait(writeHeld, "the pick's write")
        readGo.signal()
        let planned = await plan.value
        XCTAssertNil(planned, "never planned from empty picks")
        XCTAssertNil(library.picksReadProblem(of: shoot), "nothing marked the picks unreadable")
        XCTAssertEqual(library.deleteProblem(of: shoot), Library.deleteWaitingNotice)
        XCTAssertEqual(Library.deleteWaitingNotice, "Delete is waiting for this photoshoot's picks to be read. Try again in a moment.")
        writeGo.signal()
        _ = try? await pick.value
    }

    /// (b) The wait runs out with a Batch Delete run and a picks write both on their way: one sentence says both.
    func testQuittingWithBothABatchDeleteRunAndAPicksWritePendingSaysBoth() async throws {
        let library = library()
        let shoot = try photoshoot("Both run", in: library)
        let other = try photoshoot("Both pick", in: library)
        let working = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        try fm.createDirectory(at: working.appending(path: "2026-11-15"), withIntermediateDirectories: true)
        for name in ["A", "B"] { try Data("fake".utf8).write(to: working.appending(path: "2026-11-15/\(name).JPG")) }
        try await library.setFlagged(["2026-11-15/A.JPG", "2026-11-15/B.JPG"], true, in: shoot)
        await library.reloadPicks(of: other)
        let plan = await library.batchDeletePlan()
        let gates = holdWrites(1)
        let pick = library.apply(.pick, to: ["2026-11-15/Z.CR3"], side: .originals, in: other)
        await wait(gates[0].held, "the pick's write")
        let trash = root.appending(path: "Test Trash", directoryHint: .isDirectory)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        let entered = DispatchSemaphore(value: 0), go = DispatchSemaphore(value: 0)
        let once = NSLock()
        var first = true
        let run = Task {
            await library.startBatchDelete(plan.filter { $0.shoot.id == shoot.id }, excluding: []) { url in
                once.lock(); let hold = first; first = false; once.unlock()
                if hold { entered.signal(); go.wait() }
                try FileManager.default.moveItem(at: url, to: trash.appending(path: "\(UUID().uuidString)-\(url.lastPathComponent)"))
            }
        }
        await wait(entered, "the run to start moving")
        var replied: (quit: Bool, notice: String?)?
        XCTAssertEqual(library.terminationReply(timeout: .milliseconds(200)) { replied = ($0, $1) }, .terminateLater)
        await until("the timeout") { replied != nil }
        XCTAssertEqual(replied?.notice, Library.stoppedBatchDeleteAndPicksNotice(originals: 2))
        XCTAssertEqual(Library.stoppedBatchDeleteAndPicksNotice(originals: 2),
                       "LightTable quit while Batch Delete was moving 2 originals to the Trash and some picks or flags were still being saved to picks.json, so the run stopped partway and the last picks or flags may not have been kept: some originals may still be in the RAW Workbench and still flagged, and Batch Delete lists those next time.")
        go.signal()
        gates[0].release.signal()
        _ = await run.value
        _ = try? await pick.value
    }

    /// (c) A failed save while other changes are still queued never says the marks are what picks.json holds.
    func testAFailedSaveWithOtherChangesQueuedDoesNotClaimTheMarksMatchPicksJSON() async throws {
        let library = library()
        let shoot = try photoshoot("Queued", in: library)
        // Written by a newer LightTable: read and shown, never rewritten, so every write here fails. Not read yet, so
        // the words are the neutral ones.
        try Data(#"{"version": 9, "stages": {"editing": {"files": {}}}}"#.utf8).write(to: shoot.folder.appending(path: PhotoshootPicks.fileName))
        let gates = holdWrites(2)
        let first = library.apply(.pick, to: ["2026-11-15/A.CR3"], side: .originals, in: shoot)
        await wait(gates[0].held, "the first write")
        let second = library.apply(.pick, to: ["2026-11-15/B.CR3"], side: .originals, in: shoot)
        gates[0].release.signal()
        do { try await first.value; XCTFail("refused") } catch {}
        let notice = try XCTUnwrap(library.picksProblem(of: shoot))
        XCTAssertFalse(notice.contains("The marks shown are what picks.json holds."), notice)
        XCTAssertTrue(notice.hasSuffix(" Not saved. Other changes may still be waiting to be saved."), notice)
        await wait(gates[1].held, "the second write")
        gates[1].release.signal()
        do { try await second.value; XCTFail("refused") } catch {}
        let last = try XCTUnwrap(library.picksProblem(of: shoot))
        XCTAssertTrue(last.hasSuffix(" The marks shown are what picks.json holds."), "nothing else waits now: \(last)")
    }

    // MARK: Review A: dataless files (iCloud Drive as a File Provider volume, macOS 14 and later)

    /// The files the stand-in probe calls dataless: evicted in place, as macOS 26 leaves them (no `.icloud` file).
    /// Alpha 55: the stand-in is scoped to exactly these files (never a global switch), and `download` ends it.
    private func dataless(_ names: Set<String>, under folder: URL) {
        JSONFile.datalessProbe.pretend(names.map { folder.appending(path: $0) })
    }

    /// Every record name: a dataless file is never read (which would wait for its download), never blank, and never
    /// written over; its bytes stay exactly as they were.
    func testADatalessRecordIsNeverReadNorWrittenOver() throws {
        let folder = root.appending(path: "Dataless", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let records = ["picks.json", "photoshoot.json", "gallery.json", "originals.json", "finals.json", "client.json", "documents.json",
                       "personas.json", "places.json", "backups.json", "manifest.json", "cleanup-run.json", "ingest-run.json"]
        for name in records { try Data(#"{"version": 1, "name": "Real", "kept": "everything"}"#.utf8).write(to: folder.appending(path: name)) }
        dataless(Set(records), under: folder)
        for name in records {
            let url = folder.appending(path: name)
            let before = try Data(contentsOf: url)
            XCTAssertTrue(JSONFile.isEvicted(url), name)
            XCTAssertNil(JSONFile.read(url), "\(name): not read while dataless")
            XCTAssertFalse(JSONFile.isBlank(url), name)
            XCTAssertFalse(JSONFile.storeWritable(url, current: 1), name)
            XCTAssertThrowsError(try JSONFile.write(url, version: 1) { _ in ["only": "this change"] }, name) { error in
                XCTAssertEqual(error.localizedDescription, "\(name) \(Self.sentence)")
            }
            XCTAssertEqual(try Data(contentsOf: url), before, "\(name): left exactly as it was")
        }
        struct Store: Codable { var names: [String] }
        XCTAssertThrowsError(try JSONFile.write(Store(names: ["one"]), to: folder.appending(path: "personas.json"), version: 1))
        // The readers report "not there yet", never an empty record.
        XCTAssertNil(PhotoshootRecord.read(folder.appending(path: "photoshoot.json")))
        XCTAssertNil(ClientStore.read(folder: folder))
        XCTAssertTrue(Gallery.readSidecarChecked(folder).unreadable, "alpha 55: unreadable, not merely nil")
        XCTAssertNil(PhotoshootPicks.readChecked(in: folder))
        XCTAssertTrue(FinalsRecord.read(in: folder).newer, "finals.json is never written over while it downloads")
        // Once downloaded, the same files read and write normally.
        for name in records { JSONFile.datalessProbe.download(folder.appending(path: name)) }
        XCTAssertEqual(JSONFile.read(folder.appending(path: "originals.json"))?["kept"] as? String, "everything")
        try JSONFile.write(folder.appending(path: "originals.json"), version: 1) { old in old.merging(["more": 1]) { $1 } }
        XCTAssertEqual(JSONFile.read(folder.appending(path: "originals.json"))?["kept"] as? String, "everything")
    }

    /// P and X on a picks.json that became dataless after its marks were read: nothing written, the marks are not
    /// replaced by "no picks", and the next refresh shows every mark once it is downloaded.
    func testPAndXOnADatalessPicksFileWriteNothingAndTheNextRefreshShowsEveryMark() async throws {
        let library = library()
        let shoot = try photoshoot("Dataless", in: library)
        try writePicks(shoot, editing: ["2026-11-15/A.CR3", "2026-11-15/B.CR3"], flagged: ["2026-11-15/C.CR3"])
        await library.reloadPicks(of: shoot)
        let url = shoot.folder.appending(path: PhotoshootPicks.fileName)
        let before = try Data(contentsOf: url)
        dataless([PhotoshootPicks.fileName], under: shoot.folder)
        for action in [CheckedAction.pick, .flag] {
            do {
                try await library.apply(action, to: ["2026-11-15/D.CR3"], side: .originals, in: shoot).value
                XCTFail("\(action) is refused")
            } catch {
                XCTAssertEqual(error.localizedDescription, "picks.json \(Self.sentence)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: url), before, "nothing written")
        XCTAssertFalse(library.picksReady(shoot), "not ready, never shown as no picks")
        XCTAssertEqual(library.picks(.editing, of: shoot), [])
        JSONFile.datalessProbe.download(url)
        await library.refreshAll(.explicit)
        XCTAssertTrue(library.picksReady(shoot))
        XCTAssertEqual(library.picks(.editing, of: shoot), ["2026-11-15/A.CR3", "2026-11-15/B.CR3"])
        XCTAssertEqual(library.flags(of: shoot), ["2026-11-15/C.CR3"])
    }

    /// An ordinary downloaded file is not dataless by the real probe.
    func testAnOrdinaryFileIsNotDataless() throws {
        let url = root.appending(path: "plain.json")
        try Data("{}".utf8).write(to: url)
        XCTAssertFalse(JSONFile.isDataless(url))
        XCTAssertFalse(JSONFile.isEvicted(url))
        XCTAssertNotNil(JSONFile.read(url))
    }

    // MARK: Review B: read as nothing, then saved over

    private func names(of url: URL) -> (name: String?, ratings: [String: Int], state: String?) {
        let json = JSONFile.read(url)
        let photos = json?["photos"] as? [String: Any] ?? [:]
        return (json?["name"] as? String,
                photos.compactMapValues { ($0 as? [String: Any])?["rating"] as? Int },
                (json?["publish"] as? [String: Any])?["state"] as? String)
    }

    /// (1) A gallery.json that could not be read when the gallery was loaded (unreadable, then dataless) is never
    /// saved over from memory once it can be read again; a refresh reads it, and saves then keep everything.
    func testAGalleryLoadedFromNothingIsNeverSavedOverOnceItsFileIsBack() async throws {
        for layout in ["unreadable", "dataless"] {
            let folder = root.appending(path: "Gallery \(layout)", directoryHint: .isDirectory)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: Gallery.sidecarName)
            let good = Data(#"{"contract_version": 1, "name": "Real title", "photos": {"a.jpg": {"rating": 4}}, "publish": {"state": "live"}}"#.utf8)
            if layout == "unreadable" {
                try Data("{ not json".utf8).write(to: url)
            } else {
                try good.write(to: url)
                dataless([Gallery.sidecarName], under: folder)
            }
            let gallery = Gallery(folder: folder, scan: false)
            XCTAssertTrue(gallery.sidecarUnreadable, layout)
            // The real file is back (downloaded, or put right on another Mac); a rating is changed before any refresh.
            try good.write(to: url)
            JSONFile.datalessProbe.download(url)
            gallery.setRating(1, for: ["b.jpg"])
            gallery.save()
            XCTAssertEqual(gallery.saveProblem, Gallery.unreadSaveProblem, layout)
            var disk = names(of: url)
            XCTAssertEqual(disk.name, "Real title", "\(layout): never saved over from memory")
            XCTAssertEqual(disk.ratings, ["a.jpg": 4], layout)
            XCTAssertEqual(disk.state, "live", layout)
            // The next refresh reads it; from then on saves keep everything.
            await gallery.refresh()
            XCTAssertFalse(gallery.sidecarUnreadable, layout)
            XCTAssertEqual(gallery.name, "Real title", layout)
            XCTAssertEqual(gallery.mark("a.jpg").rating, 4, layout)
            gallery.setRating(2, for: ["b.jpg"])
            gallery.save()
            XCTAssertNil(gallery.saveProblem, layout)
            disk = names(of: url)
            XCTAssertEqual(disk.name, "Real title", layout)
            XCTAssertEqual(disk.ratings, ["a.jpg": 4, "b.jpg": 2], layout)
            XCTAssertEqual(disk.state, "live", layout)
        }
    }

    private func pdf(_ name: String) throws -> URL {
        let url = root.appending(path: "PDFs/\(name)")
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("%PDF-1.4 fake".utf8).write(to: url)
        return url
    }

    private func documentIDs(_ client: Client) -> [String] { DocumentStore.read(try! XCTUnwrap(client.folder)).map(\.id) }

    /// (2a) Another Mac added an entry after this one read documents.json: adding, changing or removing here keeps it.
    func testDocumentChangesMergeIntoWhatIsOnDiskNotAStaleList() async throws {
        let library = library()
        let client = try ClientStore.create(Client(name: "Merge"), in: clientsFolder)
        let folder = try XCTUnwrap(client.folder)
        let first = ClientDocument(type: .contract, title: "Contract"), second = ClientDocument(type: .release, title: "Release")
        try DocumentStore.write([first, second], in: folder)
        library.reloadClients()
        let known = try XCTUnwrap(library.records.first { $0.id == client.id })
        XCTAssertEqual(library.documents(for: known).count, 2)
        let other = ClientDocument(type: .other, title: "Added on the other Mac")
        try DocumentStore.write([first, second, other], in: folder)

        try library.addDocuments(from: [try pdf("Invoice.pdf")], for: known)
        XCTAssertEqual(documentIDs(known).count, 4, "the other Mac's entry is kept")
        XCTAssertTrue(documentIDs(known).contains(other.id))
        var changed = first
        changed.title = "Contract, signed"
        try library.changeDocument(changed, for: known)
        try library.removeEntry(second, for: known)
        let read = DocumentStore.read(folder)
        XCTAssertEqual(Set(read.map(\.id)).count, 3)
        XCTAssertTrue(read.contains { $0.id == other.id })
        XCTAssertEqual(read.first { $0.id == first.id }?.title, "Contract, signed")
        XCTAssertFalse(read.contains { $0.id == second.id })
        try library.addDocument(ClientDocument(type: .other, title: "Typed in"), for: known)
        XCTAssertEqual(DocumentStore.read(folder).count, 4)
    }

    /// (2b) documents.json could not be read when the clients were read: no change is made (nothing is copied either)
    /// until a later read succeeds, so its entries are never replaced by only the new one.
    func testDocumentsReadAsNothingAreNeverSavedOverUntilReadAgain() async throws {
        let library = library()
        let client = try ClientStore.create(Client(name: "Unread"), in: clientsFolder)
        let folder = try XCTUnwrap(client.folder)
        let first = ClientDocument(type: .contract, title: "Contract"), second = ClientDocument(type: .release, title: "Release")
        try Data("{ not json".utf8).write(to: DocumentStore.registryURL(folder))
        library.reloadClients()
        let known = try XCTUnwrap(library.records.first { $0.id == client.id })
        // The real file is back before the next refresh (downloaded, or put right on another Mac).
        let good = DocumentStore.merged([first, second], into: ["version": 1])
        try JSONSerialization.data(withJSONObject: good).write(to: DocumentStore.registryURL(folder))
        XCTAssertThrowsError(try library.addDocuments(from: [try pdf("Invoice.pdf")], for: known)) { error in
            XCTAssertEqual(error.localizedDescription, Library.DocumentsUnread().localizedDescription)
        }
        XCTAssertEqual(documentIDs(known), [first.id, second.id], "left as it was")
        XCTAssertFalse(fm.fileExists(atPath: DocumentStore.filesFolder(folder).appending(path: "Invoice.pdf").path), "nothing copied in")
        XCTAssertThrowsError(try library.addDocument(ClientDocument(type: .other, title: "Typed in"), for: known))
        await library.refreshClients()
        try library.addDocuments(from: [try pdf("Invoice.pdf")], for: known)
        XCTAssertEqual(documentIDs(known).count, 3)
    }
}
