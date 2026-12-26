//
//  AlphaFiftyFiveReviewFourTests.swift
//  LightTableTests
//
//  Alpha 55 review fixes 4. Fake photoshoots, cards and galleries in a temporary folder of
//  the test's own; moves to the Trash go to a stand-in folder, credentials to a store of the test's own, and nothing
//  is ever deleted.
//

import XCTest

@MainActor
final class AlphaFiftyFiveReviewFourTests: XCTestCase {
    private var root: URL!
    private var finals: URL!
    private var bench: URL!
    private var backupDrive: URL!
    private var standIn: URL!
    private let fm = FileManager.default
    private var probe: DatalessProbe { JSONFile.datalessProbe }

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha55ReviewFour/\(UUID().uuidString)", directoryHint: .isDirectory)
        finals = root.appending(path: "iCloud/Photography")
        bench = root.appending(path: "Pictures/RAW Workbench")
        backupDrive = root.appending(path: "Backup Drive")
        standIn = root.appending(path: "Stand-in Trash")
        for folder in [finals.appending(path: "Fixture Studio"), finals.appending(path: "Clients"), bench.appending(path: "Fixture Studio"),
                       bench.appending(path: "Clients"), backupDrive.appending(path: "Fixture Studio"), standIn!] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    private func library() -> Library {
        let folder = root.appending(path: "Settings/\(UUID().uuidString)")
        let registry = PersonaRegistry(folder: folder, keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(finals.appending(path: "Fixture Studio"))
        p.photoDumpFolder = FolderRef(bench.appending(path: "Fixture Studio"))
        registry.update(p)
        let places = StoragePlaces(folder: folder)
        places.finalsClientsFolder = FolderRef(finals.appending(path: "Clients"))
        places.photoDumpClientsFolder = FolderRef(bench.appending(path: "Clients"))
        var d = places.addBackup(name: "Backup Drive", root: FolderRef(backupDrive))
        d.enabled = true
        places.updateBackup(d)
        return Library(persist: false, showDemo: false, personas: registry, places: places)
    }

    private func photoshoot(_ name: String, in library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: name, kind: .portfolio, persona: p, client: nil, places: library.places))
        return try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A card of `count` files, ingested; returns the card and the keys.
    private func ingested(_ count: Int, into shoot: Photoshoot) throws -> (URL, [URL], [String]) {
        let card = try folder("Card-\(UUID().uuidString.prefix(6))")
        let files = try (1...count).map { n -> URL in
            let url = card.appending(path: String(format: "DCIM/100TEST/IMG_%04d.CR2", n))
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((0..<(30_000 + n)).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ n) }).write(to: url)
            return url
        }
        let copied = Ingest.run(files, from: card, into: shoot).copied.sorted()
        XCTAssertEqual(copied.count, count)
        return (card, files, copied)
    }

    private func toStandIn(_ url: URL) throws {
        try fm.moveItem(at: url, to: standIn.appending(path: UUID().uuidString + "-" + url.lastPathComponent))
    }

    private func marked(_ shoot: Photoshoot) -> Set<String> {
        Set((OriginalsIndex.readChecked(in: shoot.folder) ?? [:]).values.filter { $0.removed != nil }.map(\.path))
    }

    private func present(_ shoot: Photoshoot, _ key: String) -> Bool {
        fm.fileExists(atPath: URL(fileURLWithPath: shoot.record.photoDumpPath).appending(path: key).path)
    }

    /// Every reader takes an original marked removed but still in the RAW Workbench as present.
    private func readersTakeAsPresent(_ shoot: Photoshoot, _ stale: [String], card: URL, cardFiles: [URL], in library: Library,
                                      _ why: String) throws {
        let healed = try XCTUnwrap(OriginalsIndex.readChecked(in: shoot.folder, workingCopy: OriginalsIndex.workingCopy(of: shoot)))
        XCTAssertTrue(stale.allSatisfy { healed[$0]?.removed == nil }, why)
        XCTAssertTrue(Cleanup.workbenchHasCopy(shoot), "\(why): Clean Up counts it as in the workbench")
        let backup = Backup.run(shoot, to: library.places.backups[0], personaFolder: "Fixture Studio", clientFolder: nil)
        XCTAssertGreaterThanOrEqual(backup.filesTotal, stale.count, "\(why): Backup includes it")
        let marks = try XCTUnwrap(CardListing.read(card, shoot: shoot))
        for key in stale {
            let name = URL(fileURLWithPath: key).lastPathComponent
            XCTAssertEqual(marks.first { $0.name == name }?.mark, .alreadyHere, "\(why): \(name) is already in, not deleted earlier")
        }
        let again = Ingest.run(cardFiles.filter { f in stale.contains { $0.hasSuffix(f.lastPathComponent) } }, from: card, into: shoot)
        XCTAssertTrue(again.failed.isEmpty, why)
    }

    // MARK: 1. Marked just before each move, and stale marks taken as present

    /// A run that ends after its first move (a quit, a crash) leaves at most one chunk marked but not moved, every reader
    /// takes those as present, and the next Batch Delete plan takes the marks off.
    func testAnInterruptedRunLeavesAtMostOneChunkMarkedAndReadersTakeThemAsPresent() async throws {
        let library = library()
        let shoot = try photoshoot("Interrupted", in: library)
        let (card, files, keys) = try ingested(BatchDelete.markChunk + 2, into: shoot)
        try await library.setFlagged(Set(keys), true, in: shoot)
        let groups = await library.batchDeletePlan()
        let outcome = BatchDelete.run(groups, excluding: [], protected: [], trash: toStandIn, interrupted: { $0 == 1 })
        XCTAssertEqual(outcome.moved, 1)
        let stale = keys.filter { marked(shoot).contains($0) && present(shoot, $0) }
        XCTAssertLessThanOrEqual(stale.count, BatchDelete.markChunk - 1, "at most the rest of one chunk")
        XCTAssertFalse(stale.isEmpty, "the stand-in really ended mid-chunk")
        try readersTakeAsPresent(shoot, stale, card: card, cardFiles: files, in: library, "interrupted")
        _ = await library.batchDeletePlan()
        XCTAssertTrue(stale.allSatisfy { !marked(shoot).contains($0) }, "the plan takes stale marks off")
        XCTAssertEqual(marked(shoot).count, 1, "the one really moved stays marked")
    }

    /// A move that fails while the mark can't be taken off (originals.json went away): said, and still taken as present.
    func testAMarkThatCanNotBeTakenOffIsSaidAndTheOriginalStillCountsAsPresent() async throws {
        let library = library()
        let shoot = try photoshoot("Refused unmark", in: library)
        let (card, files, keys) = try ingested(2, into: shoot)
        try await library.setFlagged(Set(keys), true, in: shoot)
        let groups = await library.batchDeletePlan()
        let index = shoot.folder.appending(path: OriginalsIndex.fileName)
        let outcome = BatchDelete.run(groups, excluding: [], protected: [], trash: { url in
            if url.lastPathComponent == "IMG_0002.CR2" {
                self.probe.pretend([index])
                throw CocoaError(.fileWriteNoPermission)
            }
            try self.toStandIn(url)
        })
        XCTAssertTrue(outcome.failures.contains { $0.reason.hasPrefix("still marked removed although not moved") })
        probe.download(index)
        let stale = keys.filter { $0.hasSuffix("IMG_0002.CR2") }
        XCTAssertTrue(marked(shoot).isSuperset(of: stale), "the mark stayed on disk")
        try readersTakeAsPresent(shoot, stale, card: card, cardFiles: files, in: library, "refused unmark")
    }

    // MARK: 4. Only items the rules let through are tried

    func testAnItemRefusedByTheRulesIsNeverMarkedOrMoved() async throws {
        let library = library()
        let shoot = try photoshoot("Protected", in: library)
        let (_, _, keys) = try ingested(2, into: shoot)
        try await library.setFlagged(Set(keys), true, in: shoot)
        let groups = await library.batchDeletePlan()
        let protected = [URL(fileURLWithPath: shoot.record.photoDumpPath)]
        let outcome = BatchDelete.run(groups, excluding: [], protected: protected, trash: toStandIn)
        XCTAssertEqual(outcome.moved, 0)
        XCTAssertEqual(outcome.failures.count, 2)
        XCTAssertEqual(marked(shoot), [], "nothing marked")
    }

    // MARK: 5. An unknown version is said as such

    func testAnOriginalsJSONWithAnUnknownVersionIsSaidAsSuch() throws {
        let folder = try folder("Version")
        try Data(#"{"version": "two", "originals": {}}"#.utf8).write(to: folder.appending(path: OriginalsIndex.fileName))
        XCTAssertEqual(OriginalsIndex.deleteRefusal(name: "Rooftops", in: folder)?.notice,
                       "Rooftops: originals.json has a version this LightTable does not know, so nothing was deleted.")
    }

    // MARK: 2. Forgetting, and the way back

    func testForgettingOnlyADownloadingPhotoshootAndAddingItBackWritesNothing() async throws {
        let library = library()
        let shoot = try photoshoot("Away", in: library)
        let record = shoot.folder.appending(path: PhotoshootRecord.fileName)
        let bytes = try Data(contentsOf: record)
        XCTAssertEqual(library.forgetDownloading(shoot.folder), "\u{201C}\(shoot.folder.lastPathComponent)\u{201D} is not waiting for iCloud, so it was not forgotten.")
        XCTAssertNotNil(library.photoshoot(shoot.id), "a listed photoshoot is never forgotten")
        probe.pretend([record])
        await library.refreshAll(.explicit)
        XCTAssertNil(library.forgetDownloading(shoot.folder))
        XCTAssertTrue(library.isForgotten(shoot.folder))
        XCTAssertEqual(library.downloadingPhotoshoots, [])
        probe.download(record)
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let plan = ExistingPhotoshootPlan.make(folder: shoot.folder, name: "", kind: .portfolio, persona: p, client: nil, originals: nil,
                                               finals: nil, addGallery: false, listed: library.isListedPhotoshoot(shoot.folder))
        XCTAssertNil(plan.problem)
        XCTAssertTrue(plan.relists)
        _ = try library.addExistingPhotoshoot(plan)
        XCTAssertNotNil(library.photoshoot(shoot.id), "listed again")
        XCTAssertFalse(library.isForgotten(shoot.folder))
        XCTAssertEqual(try Data(contentsOf: record), bytes, "nothing written")
        XCTAssertEqual(Library.forgetQuestion(shoot.folder),
                       "Remove \u{201C}\(shoot.folder.lastPathComponent)\u{201D}? Nothing on disk is touched. You can add it again with Add an Existing Photoshoot once its folder has downloaded.")
    }

    // MARK: 3. The read a pending save put off runs after the save

    func testTheReadSkippedForAPendingSaveRunsOnceItIsSaved() async throws {
        let folder = try folder("Gallery")
        let url = folder.appending(path: Gallery.sidecarName)
        try Data(#"{"contract_version": 1, "name": "Real"}"#.utf8).write(to: url)
        let gallery = Gallery(folder: folder, scan: false)
        probe.pretend([url])
        XCTAssertTrue(gallery.sidecarNotReady)
        probe.download(url)
        gallery.setRating(4, for: ["a.jpg"])
        await gallery.refresh()
        XCTAssertEqual(gallery.sidecarRereads, 0, "skipped while the change waits")
        XCTAssertEqual(gallery.mark("a.jpg").rating, 4)
        gallery.save(credentials: CredentialStore(keys: KeyStore.memory().store, legacyFile: nil))
        for _ in 0..<400 where gallery.sidecarRereads == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(gallery.sidecarRereads, 1, "read once the change is saved")
        XCTAssertEqual(gallery.mark("a.jpg").rating, 4)
        XCTAssertFalse(gallery.sidecarNotReady)
    }
}
