//
//  AlphaFiftySixFindingsTests.swift
//  LightTableTests
//
//  Alpha 56: alpha 55's low review findings. Fake photoshoots in a temporary folder of the
//  test's own; moves to the Trash go to a stand-in folder; nothing is ever deleted.
//

import XCTest

@MainActor
final class AlphaFiftySixFindingsTests: XCTestCase {
    private var root: URL!
    private var finals: URL!
    private var bench: URL!
    private var backupDrive: URL!
    private var standIn: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha56Findings/\(UUID().uuidString)", directoryHint: .isDirectory)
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

    private func ingested(_ count: Int, into shoot: Photoshoot) throws -> [String] {
        let card = root.appending(path: "Card-\(UUID().uuidString.prefix(6))")
        let files = try (1...count).map { n -> URL in
            let url = card.appending(path: String(format: "DCIM/100TEST/IMG_%04d.CR2", n))
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((0..<(24_000 + n)).map { UInt8(truncatingIfNeeded: $0 &* 11 &+ n) }).write(to: url)
            return url
        }
        let copied = Ingest.run(files, from: card, into: shoot).copied.sorted()
        XCTAssertEqual(copied.count, count)
        return copied
    }

    private func marked(_ shoot: Photoshoot) -> Set<String> {
        Set((OriginalsIndex.readChecked(in: shoot.folder) ?? [:]).values.filter { $0.removed != nil }.map(\.path))
    }

    private func healedMarks(_ shoot: Photoshoot) -> Set<String> {
        Set((OriginalsIndex.readChecked(in: shoot.folder, workingCopy: OriginalsIndex.workingCopy(of: shoot)) ?? [:]).values.filter { $0.removed != nil }.map(\.path))
    }

    // MARK: (ii) a shared RAW Workbench folder is never healed against

    func testMarksAreNotHealedWhenAnotherPhotoshootSharesTheWorkingCopy() async throws {
        let library = library()
        let a = try photoshoot("Shared A", in: library)
        let keys = try ingested(2, into: a)
        try OriginalsIndex.markRemoved([keys[0]], in: a.folder)
        XCTAssertEqual(healedMarks(a), [], "alone, a stale mark is healed (alpha 55)")

        // A second photoshoot recording the same RAW Workbench folder.
        let other = root.appending(path: "Shared B", directoryHint: .isDirectory)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let plan = ExistingPhotoshootPlan.make(folder: other, name: "Shared B", kind: .portfolio, persona: p, client: nil,
                                               originals: URL(fileURLWithPath: a.record.photoDumpPath), finals: nil, addGallery: false)
        _ = try library.addExistingPhotoshoot(plan)
        let shared = try XCTUnwrap(library.photoshoot(a.id))
        XCTAssertNil(OriginalsIndex.workingCopy(of: shared))
        XCTAssertEqual(healedMarks(shared), [keys[0]], "the row stays marked")
        _ = await library.batchDeletePlan()
        XCTAssertEqual(marked(shared), [keys[0]], "Batch Delete's plan leaves the mark on disk")
    }

    // MARK: (iii) a relinked photoshoot never heals against the relinked folder

    func testARelinkedPhotoshootIsNeverHealedAgainstItsRelinkedFolder() throws {
        let library = library()
        let shoot = try photoshoot("Relinked", in: library)
        let keys = try ingested(2, into: shoot)
        try OriginalsIndex.markRemoved([keys[1]], in: shoot.folder)
        try JSONFile.write(shoot.folder.appending(path: PhotoshootRecord.fileName), version: 1) { old in
            var out = old
            out["previousOriginals"] = [["path": "/the/old/workbench", "until": "2026-11-01T00:00:00Z"]]
            return out
        }
        library.reloadPhotoshoots()
        let relinked = try XCTUnwrap(library.photoshoot(shoot.id))
        XCTAssertTrue(relinked.record.originalsRelinked)
        XCTAssertNil(OriginalsIndex.workingCopy(of: relinked))
        XCTAssertEqual(healedMarks(relinked), [keys[1]])
    }

    func testGuardRelinkCheckWithNoOriginalsLocationChecksWithoutAWorkingCopy() async throws {
        let library = library()
        let shoot = try photoshoot("No location", in: library)
        var record = shoot.record
        record.photoDumpPath = ""
        let check = RelinkCheck()
        check.start(Photoshoot(folder: shoot.folder, record: record), folder: backupDrive)
        await check.finished()
        XCTAssertEqual(check.report?.total, 0)
    }

    // MARK: (iv) Batch Delete's plan does nothing while a run moves files

    func testBatchDeletesPlanDoesNothingWhileARunMovesFiles() async throws {
        let library = library()
        let a = try photoshoot("Running", in: library)
        let keys = try ingested(2, into: a)
        let b = try photoshoot("Stale", in: library)
        let staleKeys = try ingested(1, into: b)
        try await library.setFlagged(Set(keys), true, in: a)
        let groups = await library.batchDeletePlan()
        XCTAssertFalse(groups.isEmpty)
        let gate = HoldGate()
        let standIn = standIn!
        let run = Task { await library.startBatchDelete(groups, excluding: [], trash: { url in
            gate.hold()
            try FileManager.default.moveItem(at: url, to: standIn.appending(path: UUID().uuidString + "-" + url.lastPathComponent))
        }) }
        while !library.batchDeleteRunning { try await Task.sleep(for: .milliseconds(10)) }
        try OriginalsIndex.markRemoved(staleKeys, in: b.folder)
        let during = await library.batchDeletePlan()
        XCTAssertEqual(during.count, 0, "no plan while a run is under way")
        XCTAssertEqual(marked(b), Set(staleKeys), "and no stale mark taken off")
        gate.open()
        _ = await run.value
        _ = await library.batchDeletePlan()
        XCTAssertEqual(marked(b), [], "once the run is over, the stale mark is taken off")
    }

    // MARK: (v) same size, other bytes: Backup fails

    func testGuardAnOriginalOfTheSameSizeWithOtherBytesIsNotBackedUp() throws {
        let library = library()
        let shoot = try photoshoot("Changed", in: library)
        let keys = try ingested(1, into: shoot)
        let url = URL(fileURLWithPath: shoot.record.photoDumpPath).appending(path: keys[0])
        let size = try XCTUnwrap(try fm.attributesOfItem(atPath: url.path)[.size] as? Int)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        try Data(repeating: 0x5A, count: size).write(to: url)
        let result = Backup.run(shoot, to: library.places.backups[0], personaFolder: "Fixture Studio", clientFolder: nil)
        XCTAssertEqual(result.copied, 0)
        XCTAssertEqual(result.failed.count, 1, "\(result)")
    }
}
