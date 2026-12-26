//
//  AlphaFiftyOneTests.swift
//  LightTableTests
//
//  Alpha 51: the BackupJob (the working copy to Backup Drive, verified against originals.json's
//  SHA-256, switched off by default, never making the persona or client folder), Relink Originals (checked file by file,
//  only when everything matches, undoable, read-only afterwards) and the Lightroom catalogue folder and prompt. Backup Drive
//  is a temporary folder; offline, missing and full are simulated through seams. Nothing is ever deleted: a partial copy
//  the job gives up goes to a stand-in Trash in the test's own folder, and the temporary folders are left for the
//  job-end cleanup (moved to the Trash).
//

import XCTest

@MainActor
final class AlphaFiftyOneTests: XCTestCase {
    private var root: URL!
    private var finals: URL!
    private var dump: URL!
    private var backupDrive: URL!
    private var trash: URL!
    private let fm = FileManager.default
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha51Tests/\(UUID().uuidString)", directoryHint: .isDirectory)
        finals = root.appending(path: "iCloud/Photography")
        dump = root.appending(path: "Photo Dump Folder")
        backupDrive = root.appending(path: "Backup Drive")
        trash = root.appending(path: "Stand-in Trash")
        for folder in [finals.appending(path: "Fixture Studio"), finals.appending(path: "Clients"), dump.appending(path: "Clients"), trash!,
                       backupDrive.appending(path: "Fixture Studio")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        Ingest.chunk = 1 << 20
    }

    override func tearDownWithError() throws {
        Ingest.chunk = 4 << 20
        Ingest.batchSeconds = 5
        // Nothing is removed here: the temporary folder is moved to the Trash at the end of the job.
    }

    // MARK: Fixtures

    private func library(enabled: Bool = true, destination: Bool = true) -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(finals.appending(path: "Fixture Studio"))
        p.photoDumpFolder = FolderRef(dump)
        registry.update(p)
        let places = StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)"))
        places.finalsClientsFolder = FolderRef(finals.appending(path: "Clients"))
        places.photoDumpClientsFolder = FolderRef(dump.appending(path: "Clients"))
        if destination {
            var d = places.addBackup(name: "Backup Drive", root: FolderRef(backupDrive))
            d.enabled = enabled
            places.updateBackup(d)
        }
        return Library(persist: false, showDemo: false, personas: registry, places: places)
    }

    private func photoshoot(_ name: String = "Rooftops", in library: Library, client: Client? = nil) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: name, kind: client == nil ? .portfolio : .client, persona: p,
                                                                           client: client, places: library.places))
        return try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
    }

    /// Bytes no decoder reads, under a raw file's name.
    private func raw(_ url: URL, bytes: Int, seed: UInt8 = 7) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }).write(to: url)
    }

    /// A card of `count` raw files ingested into the photoshoot's working copy for real (through Ingest.run).
    @discardableResult
    private func ingest(_ count: Int = 3, bytes: Int = 300_000, into shoot: Photoshoot) throws -> [String] {
        let card = root.appending(path: "Card-\(UUID().uuidString.prefix(6))", directoryHint: .isDirectory)
        var files: [URL] = []
        for n in 1...count {
            let url = card.appending(path: String(format: "DCIM/100TEST/IMG_%04d.CR2", n))
            try raw(url, bytes: bytes + n, seed: UInt8(n))
            files.append(url)
        }
        let result = Ingest.run(files, from: card, into: shoot)
        XCTAssertEqual(result.copied.count, count)
        return result.copied
    }

    private var seams: BackupSeams {
        var s = BackupSeams()
        s.copy.discard = { [trash] url in try? FileManager.default.moveItem(at: url, to: trash!.appending(path: UUID().uuidString + "-" + url.lastPathComponent)) }
        return s
    }

    private func listing(_ folder: URL) -> [String] {
        (fm.enumerator(atPath: folder.path)?.allObjects as? [String] ?? []).sorted()
    }

    private func shootOriginals(_ shoot: Photoshoot) -> URL { backupDrive.appending(path: "Fixture Studio/\(shoot.folder.lastPathComponent)/Originals") }

    private func run(_ shoot: Photoshoot, _ library: Library, seams: BackupSeams? = nil, cancel: IngestCancel = IngestCancel()) -> BackupResult {
        Backup.run(shoot, to: library.places.backups[0], personaFolder: "Fixture Studio", clientFolder: nil, cancel: cancel, seams: seams ?? self.seams)
    }

    // MARK: Part 1, the switch and Create

    func testADestinationIsOffByDefaultAndItsSwitchIsKept() throws {
        XCTAssertFalse(BackupDestination(name: "Backup Drive", root: nil).enabled)
        let old = try JSONDecoder().decode(BackupDestination.self, from: Data(#"{"id": "b", "name": "Backup Drive"}"#.utf8))
        XCTAssertFalse(old.enabled, "a destination from before alpha 51 is off")
        let folder = root.appending(path: "Settings/switch")
        let places = StoragePlaces(folder: folder)
        var d = places.addBackup(name: "Backup Drive", root: FolderRef(backupDrive))
        d.enabled = true
        places.updateBackup(d)
        XCTAssertTrue(StoragePlaces(folder: folder).backups[0].enabled)
    }

    func testCreateMakesNothingOnTheBackupDestinationAndMakesTheCatalogueFolder() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        XCTAssertEqual(listing(backupDrive), ["Fixture Studio"], "Create makes nothing on Backup Drive")
        XCTAssertEqual(shoot.record.backups.count, 1)
        XCTAssertEqual(shoot.record.backups[0].state, .pending)
        XCTAssertFalse(shoot.record.backups[0].folderCreated)
        XCTAssertEqual(shoot.record.backups[0].path, shootOriginals(shoot).path, "the place is planned, in a folder called Originals")
        // Alpha 52: the catalog's folder is in the RAW Workbench, made after the first ingest; none in the photoshoot's folder.
        XCTAssertFalse(fm.fileExists(atPath: shoot.folder.appending(path: "Catalogue").path))
        XCTAssertEqual(LightroomCatalogue.folder(for: shoot)?.standardizedFileURL.path,
                       URL(fileURLWithPath: shoot.record.photoDumpPath).appending(path: "Catalogue/Lightroom").standardizedFileURL.path)
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let plan = PhotoshootPlan.make(name: "Second", kind: .portfolio, persona: p, client: nil, places: library.places)
        XCTAssertFalse(plan.creates.contains { $0.path.contains("Catalogue") })
        XCTAssertFalse(plan.creates.contains { $0.path.hasPrefix(backupDrive.path) }, "Create lists nothing on Backup Drive")
    }

    func testNothingRunsWhileSwitchedOff() throws {
        let library = library(enabled: false)
        let shoot = try photoshoot(in: library)
        try ingest(into: shoot)
        XCTAssertEqual(library.startBackup(shoot, seams: seams), BackupWords.switchedOff("Backup Drive"))
        XCTAssertFalse(BackupWords.switchedOff("Backup Drive").isEmpty)
        XCTAssertNil(library.backupJob(for: shoot))
        XCTAssertEqual(listing(backupDrive), ["Fixture Studio"])
    }

    // MARK: Part 1, folder rules

    func testAnOfflineDriveOrAMissingPersonaOrClientFolderIsRefusedInOneSentenceAndNothingIsMade() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        try ingest(into: shoot)
        let d = library.places.backups[0]
        var offline = seams
        offline.destinationPresent = { _ in false }
        let off = Backup.run(shoot, to: d, personaFolder: "Fixture Studio", clientFolder: nil, seams: offline)
        XCTAssertEqual(off.problem, BackupWords.offline("Backup Drive"))
        XCTAssertTrue(off.offline)
        XCTAssertEqual(off.copied, 0)

        let missing = Backup.run(shoot, to: d, personaFolder: "Nobody", clientFolder: nil, seams: seams)
        XCTAssertEqual(missing.problem, BackupWords.missingParent("Backup Drive", backupDrive.appending(path: "Nobody")))
        XCTAssertFalse(fm.fileExists(atPath: backupDrive.appending(path: "Nobody").path), "never makes the persona folder")

        let client = Backup.target(for: shoot, destination: d, personaFolder: "Fixture Studio", clientFolder: "Sona", seams: seams)
        XCTAssertEqual(client.problem, BackupWords.missingParent("Backup Drive", backupDrive.appending(path: "Fixture Studio/Sona")))
        XCTAssertFalse(fm.fileExists(atPath: backupDrive.appending(path: "Fixture Studio/Sona").path), "never makes the client folder")
        XCTAssertEqual(listing(backupDrive), ["Fixture Studio"])
        for sentence in [off.problem!, missing.problem!] {
            XCTAssertEqual(sentence.filter { $0 == "." }.count, 1, "one plain sentence: \(sentence)")
        }
    }

    func testAClientPhotoshootGoesInsideTheExistingClientFolder() throws {
        let library = library()
        try fm.createDirectory(at: backupDrive.appending(path: "Fixture Studio/Sona"), withIntermediateDirectories: false)
        let shoot = try photoshoot("Sona Portraits", in: library, client: Client(id: "sona", name: "Sona"))
        let t = Backup.target(for: shoot, destination: library.places.backups[0], personaFolder: "Fixture Studio", clientFolder: "Sona", seams: seams)
        XCTAssertNil(t.problem)
        XCTAssertEqual(t.originals.standardizedFileURL.path, backupDrive.appending(path: "Fixture Studio/Sona/Sona Portraits/Originals").path)
        XCTAssertEqual(t.makes.map(\.lastPathComponent), ["Sona Portraits", "Originals"])
    }

    // MARK: Part 1, the copy

    func testBackupCopiesTheWorkingCopyVerifiedAgainstTheRecordedChecksumAndSaysItMadeTheFolder() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let copied = try ingest(into: shoot)
        let index = OriginalsIndex.read(in: shoot.folder)
        var readBacks: [Bool] = []
        var s = seams
        s.copy.readBack = { readBacks.append($0) }
        let result = run(shoot, library, seams: s)
        XCTAssertNil(result.problem)
        XCTAssertEqual(result.copied, 3)
        XCTAssertEqual(result.madeFolder, BackupWords.madeFolder(shootOriginals(shoot).deletingLastPathComponent(), "Backup Drive"))
        XCTAssertTrue(result.lines.contains(result.madeFolder!), "said plainly")
        XCTAssertEqual(readBacks, [true, true, true], "each copy read back with the cache off")
        for path in copied {
            let target = shootOriginals(shoot).appending(path: path)
            XCTAssertEqual(try Ingest.hash(target), index[path]?.sha256, "\(path) is the recorded bytes")
            XCTAssertFalse(fm.isWritableFile(atPath: target.path), "made read-only")
        }
        let file = BackupIndex.read(in: shoot.folder)
        let dest = try XCTUnwrap(file.destinations[library.places.backups[0].id])
        XCTAssertEqual(dest.path, shootOriginals(shoot).path)
        XCTAssertEqual(dest.verified, 3)
        XCTAssertEqual(Set(dest.rows.keys), Set(copied))
        XCTAssertEqual(dest.rows[copied[0]]?.sha256, index[copied[0]]?.sha256)
        let record = try XCTUnwrap(PhotoshootRecord.read(shoot.folder.appending(path: PhotoshootRecord.fileName)))
        XCTAssertEqual(record.backups[0].state, .verified)
        XCTAssertTrue(record.backups[0].folderCreated)
        XCTAssertEqual(listing(shootOriginals(shoot).deletingLastPathComponent()).filter { !$0.hasPrefix("Originals") }, [],
                       "originals only: no Finals, no Catalogue")

        var opened = 0
        s.copy.opened = { _ in opened += 1 }
        let again = run(shoot, library, seams: s)
        XCTAssertEqual(again.copied, 0)
        XCTAssertEqual(again.alreadyThere, 3)
        XCTAssertNil(again.madeFolder, "said only the first time")
        XCTAssertEqual(opened, 0, "a verified copy at the right size is not read again")
    }

    func testAWorkingCopyFileThatNoLongerMatchesItsRecordedChecksumIsNeverPlaced() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let copied = try ingest(into: shoot)
        var index = OriginalsIndex.read(in: shoot.folder)
        index[copied[1]]!.sha256 = String(repeating: "0", count: 64)
        try OriginalsIndex.add([index[copied[1]]!], in: shoot.folder, photoshoot: shoot.record.id)
        let result = run(shoot, library)
        XCTAssertEqual(result.copied, 2)
        XCTAssertEqual(result.failed.map(\.name), [(copied[1] as NSString).lastPathComponent])
        XCTAssertFalse(fm.fileExists(atPath: shootOriginals(shoot).appending(path: copied[1]).path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: trash.path).count, 1, "only its own partial file, given up to the stand-in")
        XCTAssertEqual(PhotoshootRecord.read(shoot.folder.appending(path: PhotoshootRecord.fileName))?.backups[0].state, .failed)
        XCTAssertEqual(BackupIndex.read(in: shoot.folder).destinations.values.first?.rows[copied[1]]?.state, .failed)
    }

    func testNothingOnTheDestinationIsEverOverwritten() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let copied = try ingest(into: shoot)
        // Review fix 2: the folder must be this photoshoot's own, so a first run copies one file and is stopped.
        let cancel = IngestCancel()
        var s = seams
        let pieces = CallCount()
        s.copy.beforeWrite = { _ in pieces.add(); if pieces.count == 2 { cancel.cancel() } }
        XCTAssertEqual(run(shoot, library, seams: s, cancel: cancel).copied, 1)
        let taken = shootOriginals(shoot).appending(path: copied[2])
        try Data("someone else's file".utf8).write(to: taken)
        let result = run(shoot, library)
        XCTAssertEqual(result.copied, 1)
        XCTAssertEqual(result.alreadyThere, 1)
        XCTAssertEqual(result.failed.count, 1)
        XCTAssertEqual(try Data(contentsOf: taken), Data("someone else's file".utf8), "left exactly as it was")
    }

    func testRemovedOriginalsAreNotBackedUp() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let copied = try ingest(into: shoot)
        try OriginalsIndex.markRemoved([copied[2]], in: shoot.folder)
        // Alpha 55 review fixes 4: removed for real (moved aside into the test's own folder): a mark on a file still in
        // the working copy is stale and is backed up.
        let aside = root.appending(path: "Moved aside/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: aside, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: URL(fileURLWithPath: shoot.record.photoDumpPath).appending(path: copied[2]),
                                         to: aside.appending(path: URL(fileURLWithPath: copied[2]).lastPathComponent))
        let result = run(shoot, library)
        XCTAssertEqual(result.copied, 2)
        XCTAssertEqual(result.filesTotal, 2)
        XCTAssertEqual(PhotoshootRecord.read(shoot.folder.appending(path: PhotoshootRecord.fileName))?.backups[0].state, .verified)
    }

    func testStopIsResumableAndNothingVerifiedIsCopiedAgain() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        try ingest(4, bytes: 3 << 20, into: shoot)
        let cancel = IngestCancel()
        var s = seams
        var pieces = 0
        s.copy.beforeWrite = { _ in pieces += 1; if pieces == 6 { cancel.cancel() } }
        let first = run(shoot, library, seams: s, cancel: cancel)
        XCTAssertTrue(first.stopped)
        XCTAssertEqual(first.copied, 1)
        XCTAssertEqual(PhotoshootRecord.read(shoot.folder.appending(path: PhotoshootRecord.fileName))?.backups[0].state, .pending)
        let second = run(shoot, library)
        XCTAssertEqual(second.alreadyThere, 1)
        XCTAssertEqual(second.copied, 3)
        XCTAssertEqual(PhotoshootRecord.read(shoot.folder.appending(path: PhotoshootRecord.fileName))?.backups[0].state, .verified)
    }

    func testTheDriveGoingOfflineMidRunStopsCleanly() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        try ingest(3, into: shoot)
        var s = seams
        var asks = 0
        s.destinationPresent = { _ in asks += 1; return asks <= 2 }
        let result = run(shoot, library, seams: s)
        XCTAssertTrue(result.offline)
        XCTAssertTrue(result.stopped)
        XCTAssertEqual(result.copied, 1, "the first file, before the drive went")
        XCTAssertTrue(result.lines.contains(BackupWords.offline("Backup Drive")))
    }

    func testFreeSpaceIsCheckedFirstWithAGigabyteKept() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        try ingest(into: shoot)
        var s = seams
        s.copy.freeSpace = { _ in Ingest.reserve + 1000 }
        let result = run(shoot, library, seams: s)
        XCTAssertNotNil(result.noSpace)
        XCTAssertEqual(result.copied, 0)
        XCTAssertEqual(listing(backupDrive), ["Fixture Studio"], "not even the folder is made")
    }

    // MARK: Part 1, the job

    func testOneJobPerDestinationAndAutomaticStartAfterAnIngestOnlyWhenSwitchedOn() async throws {
        let library = library()
        let a = try photoshoot("First", in: library)
        let b = try photoshoot("Second", in: library)
        try ingest(into: a)
        try ingest(into: b)
        XCTAssertNil(library.startBackup(a, seams: seams))
        let job = try XCTUnwrap(library.backupJob(for: a))
        XCTAssertEqual(library.startBackup(b, seams: seams), BackupWords.waiting("Backup Drive"), "one job per destination: the next waits")
        await job.finished()
        await library.endedRefresh?.value  // Alpha 54: the next starts once the records are read again, off the main thread.
        let next = try XCTUnwrap(library.backupJob(for: b), "the waiting one starts when the first is done")
        await next.finished()
        XCTAssertEqual(next.result?.copied, 3)
        XCTAssertGreaterThan(job.bytesTotal, 0)

        // After an ingest: only when switched on.
        let off = self.library(enabled: false)
        let c = try photoshoot("Third", in: off)
        let card = root.appending(path: "AutoCard")
        try raw(card.appending(path: "DCIM/IMG_0001.CR2"), bytes: 5000)
        let ingestJob = try XCTUnwrap(off.startIngest([card.appending(path: "DCIM/IMG_0001.CR2")], from: card, into: c))
        await ingestJob.finished()
        XCTAssertNil(off.backupJob(for: c), "nothing runs while off")
        let on = self.library()
        let d = try photoshoot("Fourth", in: on)
        let auto = try XCTUnwrap(on.startIngest([card.appending(path: "DCIM/IMG_0001.CR2")], from: card, into: d))
        await auto.finished()
        let started = try XCTUnwrap(on.backupJob(for: d), "started after the ingest finished")
        await started.finished()
        XCTAssertEqual(started.result?.copied, 1)
    }

    func testTheBackupStateWords() {
        XCTAssertEqual(Backup.status(destination: "Backup Drive", total: 10, verified: 0, offline: false), "Not backed up")
        XCTAssertEqual(Backup.status(destination: "Backup Drive", total: 10, verified: 4, offline: false), "4 of 10 files backed up to Backup Drive")
        XCTAssertEqual(Backup.status(destination: "Backup Drive", total: 10, verified: 10, offline: false), "Backed up to Backup Drive")
        XCTAssertEqual(Backup.status(destination: "Backup Drive", total: 10, verified: 4, offline: true), "Backup Drive is offline")
    }

    // MARK: Part 2, Relink Originals

    private func backedUp() throws -> (Library, Photoshoot, [String]) {
        let library = library()
        let shoot = try photoshoot(in: library)
        let copied = try ingest(into: shoot)
        XCTAssertEqual(run(shoot, library).copied, 3)
        library.reloadPhotoshoots()
        return (library, try XCTUnwrap(library.photoshoot(shoot.id)), copied)
    }

    func testTheCheckCountsMatchedMissingAndDifferentAndIsCancellable() throws {
        let (_, shoot, copied) = try backedUp()
        let index = OriginalsIndex.read(in: shoot.folder)
        let good = try XCTUnwrap(Relink.check(index, in: shootOriginals(shoot)))
        XCTAssertEqual(good.total, 3)
        XCTAssertEqual(good.matched, 3)
        XCTAssertTrue(good.everythingMatches)

        let other = root.appending(path: "Other Copy")
        for path in copied.dropFirst() { try fm.createDirectory(at: other.appending(path: path).deletingLastPathComponent(), withIntermediateDirectories: true) }
        try fm.copyItem(at: shootOriginals(shoot).appending(path: copied[1]), to: other.appending(path: copied[1]))
        try Data("not the same".utf8).write(to: other.appending(path: copied[2]))
        let bad = try XCTUnwrap(Relink.check(index, in: other))
        XCTAssertEqual(bad.matched, 1)
        XCTAssertEqual(bad.missing, [copied[0]])
        XCTAssertEqual(bad.different, [copied[2]])
        XCTAssertFalse(bad.everythingMatches)
        XCTAssertTrue(bad.lines.contains { $0.contains(copied[0]) } && bad.lines.contains { $0.contains(copied[2]) }, "the problems are listed")

        let cancel = IngestCancel()
        cancel.cancel()
        XCTAssertNil(Relink.check(index, in: shootOriginals(shoot), cancel: cancel))
    }

    func testRelinkIsRefusedUnlessEverythingMatches() throws {
        let (library, shoot, copied) = try backedUp()
        // Review fix 12: a real check of a folder where one original is other bytes, not a hand-edited report.
        let other = root.appending(path: "Almost", directoryHint: .isDirectory)
        try fm.copyItem(at: shootOriginals(shoot), to: other)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: other.appending(path: copied[0]).path)
        try Data("other bytes".utf8).write(to: other.appending(path: copied[0]))
        let report = try XCTUnwrap(Relink.check(OriginalsIndex.read(in: shoot.folder), in: other))
        XCTAssertEqual(report.different, [copied[0]])
        let before = try Data(contentsOf: shoot.folder.appending(path: PhotoshootRecord.fileName))
        XCTAssertEqual(library.relink(shoot, with: report), RelinkWords.notAllMatched)
        XCTAssertFalse(RelinkWords.notAllMatched.isEmpty)
        XCTAssertEqual(try Data(contentsOf: shoot.folder.appending(path: PhotoshootRecord.fileName)), before, "nothing written")
    }

    func testRelinkChangesOnlyTheRecordKeepsThePreviousLocationAndCanBeUndone() throws {
        let (library, shoot, _) = try backedUp()
        let working = shoot.record.photoDumpPath
        let url = shoot.folder.appending(path: PhotoshootRecord.fileName)
        var json = try XCTUnwrap(JSONFile.read(url))
        json["zzLater"] = "kept"
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        let snapshot = { [self] in (listing(URL(fileURLWithPath: working)) + listing(shootOriginals(shoot)), try fm.attributesOfItem(atPath: working)[.modificationDate] as? Date) }
        let before = try snapshot()
        let previewKey = PreviewCache.key(for: shoot)
        let report = try XCTUnwrap(Relink.check(OriginalsIndex.read(in: shoot.folder), in: shootOriginals(shoot)))
        XCTAssertNil(library.relink(shoot, with: report))
        let relinked = try XCTUnwrap(library.photoshoot(shoot.id))
        // Review fix 12: the stored form pinned exactly (the chosen folder, standardised), not compared after resolving links.
        XCTAssertEqual(relinked.record.photoDumpPath, shootOriginals(shoot).standardizedFileURL.path)
        XCTAssertEqual(relinked.record.previousOriginals.map(\.path), [working])
        XCTAssertTrue(relinked.record.originalsRelinked)
        XCTAssertEqual(JSONFile.read(url)?["zzLater"] as? String, "kept")
        XCTAssertEqual(try snapshot().0, before.0, "no file touched anywhere")
        XCTAssertEqual(PreviewCache.key(for: relinked), previewKey, "the previews cache is the same")

        XCTAssertNil(library.undoRelink(relinked))
        let back = try XCTUnwrap(library.photoshoot(shoot.id))
        XCTAssertEqual(back.record.photoDumpPath, working)
        XCTAssertEqual(back.record.previousOriginals, [])
        XCTAssertFalse(back.record.originalsRelinked)
    }

    func testRelinkedOriginalsAreReadOnly() async throws {
        let (library, shoot, copied) = try backedUp()
        XCTAssertNil(library.deleteRefusal(of: shoot), "the working copy may be deleted from")
        let report = try XCTUnwrap(Relink.check(OriginalsIndex.read(in: shoot.folder), in: shootOriginals(shoot)))
        XCTAssertNil(library.relink(shoot, with: report))
        let relinked = try XCTUnwrap(library.photoshoot(shoot.id))
        XCTAssertEqual(library.deleteRefusal(of: relinked), RelinkWords.readOnly)
        XCTAssertFalse(RelinkWords.readOnly.isEmpty)
        let groupPlan = await library.deletePlan([copied[0]], of: relinked)
        let group = try XCTUnwrap(groupPlan)
        XCTAssertTrue(group.items.allSatisfy { $0.refusal != nil }, "Batch delete refuses each one too")
        XCTAssertNil(library.startIngest([], from: root, into: relinked))
        XCTAssertEqual(library.ingestRefusal, RelinkWords.ingestRefused)
        XCTAssertEqual(library.startBackup(relinked, seams: seams), BackupWords.relinked)
    }

    func testTheSuggestionAndTheOneOfferPerSession() throws {
        let (library, shoot, _) = try backedUp()
        XCTAssertEqual(Relink.suggestion(for: shoot)?.resolvingSymlinksInPath().path, shootOriginals(shoot).resolvingSymlinksInPath().path)
        XCTAssertTrue(library.offersRelink(shoot))
        library.dismissRelinkOffer(shoot)
        XCTAssertFalse(library.offersRelink(shoot), "Not now: not asked again this session")
        let fresh = library
        let other = try photoshoot("Not Backed Up", in: fresh)
        XCTAssertNil(Relink.suggestion(for: other))
        XCTAssertFalse(fresh.offersRelink(other), "only once backed up")
        XCTAssertFalse(RelinkWords.prompt.isEmpty)
        XCTAssertTrue(RelinkWords.lightroomNote.contains("Find Missing Folder"))
    }

    // MARK: Part 3, the Lightroom catalogue

    func testTheCatalogueFolderIsMadeOnlyInsideThePhotoshoot() throws {
        let shoot = root.appending(path: "Existing Photoshoot", directoryHint: .isDirectory)
        XCTAssertNotNil(LightroomCatalogue.make(in: shoot), "a photoshoot folder that isn't there is refused")
        XCTAssertFalse(fm.fileExists(atPath: shoot.path), "nothing above the catalogue folder is made")
        try fm.createDirectory(at: shoot, withIntermediateDirectories: false)
        XCTAssertNil(LightroomCatalogue.make(in: shoot))
        XCTAssertTrue(PhotoshootPlan.isFolder(shoot.appending(path: "Catalogue/Lightroom")))
        XCTAssertNil(LightroomCatalogue.make(in: shoot), "again: already there, nothing to do")
        XCTAssertFalse(LightroomCatalogue.makeButton.isEmpty)
    }

    func testACatalogInTheFolderIsOfferedNeverOpenedAndAskedOncePerSession() throws {
        let library = library(destination: false)
        let shoot = try photoshoot(in: library)
        XCTAssertNil(library.catalogueOffer(for: shoot))
        let folder = LightroomCatalogue.folder(of: shoot.folder)
        // Alpha 52: Create no longer makes alpha 51's folder; one an older photoshoot has is still read (made here).
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        // FBB1: the header's button says what to do, with no path.
        XCTAssertFalse(LightroomCatalogue.help.contains(folder.path))
        XCTAssertTrue(LightroomCatalogue.help.contains("File › New Catalog"))
        let catalog = folder.appending(path: "Rooftops.lrcat")
        try Data("fake lrcat bytes, never opened".utf8).write(to: catalog)
        try fm.createDirectory(at: folder.appending(path: "Rooftops Previews.lrdata"), withIntermediateDirectories: false)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: catalog.path)
        XCTAssertEqual(LightroomCatalogue.found(in: shoot.folder).map(\.lastPathComponent), ["Rooftops.lrcat"], "listed, not read")
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: catalog.path)
        XCTAssertEqual(library.catalogueOffer(for: shoot)?.lastPathComponent, "Rooftops.lrcat")
        XCTAssertEqual(LightroomCatalogue.offer(catalog), "Link Rooftops.lrcat to this photoshoot?")
        library.dismissCatalogueOffer(catalog)
        XCTAssertNil(library.catalogueOffer(for: shoot), "Not now: not asked again this session")
        XCTAssertNil(library.linkLightroomCatalog(catalog.path, of: shoot))
        let linked = try XCTUnwrap(library.photoshoot(shoot.id))
        XCTAssertEqual(linked.record.lightroomCatalog, catalog.path)
    }

    // MARK: Compatibility

    func testAnUnversionedBackupsFileIsReadAsVersionOneAndKeptBeforeItsFirstWrite() throws {
        let fixtures = repo.appending(path: "LightTableTests/Fixtures/compat")
        let folder = root.appending(path: "migrate", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.copyItem(at: fixtures.appending(path: "noversion/backups.json"), to: folder.appending(path: "backups.json"))
        let read = BackupIndex.read(in: folder)
        XCTAssertFalse(read.newer)
        let dest = try XCTUnwrap(read.destinations["backupDrive"])
        XCTAssertEqual(dest.rows.count, 2)
        try BackupIndex.write(dest, id: "backupDrive", in: folder, photoshoot: read.photoshoot)
        XCTAssertEqual(JSONFile.read(folder.appending(path: "backups.json"))?["version"] as? Int, 1)
        XCTAssertTrue(fm.fileExists(atPath: folder.appending(path: "backups.json.v1.bak").path))
        XCTAssertEqual(BackupIndex.read(in: folder).destinations["backupDrive"], dest, "the same meaning")

        let alpha51 = try XCTUnwrap(JSONFile.read(fixtures.appending(path: "alpha51/photoshoot.json")))
        let record = PhotoshootRecord(json: alpha51)
        XCTAssertTrue(record.originalsRelinked)
        XCTAssertEqual(record.previousOriginals.count, 1)
        let places = try JSONSerialization.jsonObject(with: Data(contentsOf: fixtures.appending(path: "alpha51/places.json"))) as? [String: Any]
        XCTAssertEqual(((places?["backups"] as? [[String: Any]])?.first?["enabled"]) as? Bool, true)
    }
}

// MARK: - Review fixes (2026-11-17, "fix first"), each written failing first

extension AlphaFiftyOneTests {
    private func relinked() throws -> (Library, Photoshoot, [String]) {
        let (library, shoot, copied) = try backedUp()
        let report = try XCTUnwrap(Relink.check(OriginalsIndex.read(in: shoot.folder), in: shootOriginals(shoot)))
        XCTAssertNil(library.relink(shoot, with: report))
        return (library, try XCTUnwrap(library.photoshoot(shoot.id)), copied)
    }

    // 1
    func testReviewEditInLightCraftRefusesARelinkedLocation() async throws {
        let (_, shoot, copied) = try relinked()
        XCTAssertTrue(EditIn.available(side: .originals, checked: 1, isExample: false, relinked: false))
        XCTAssertFalse(EditIn.available(side: .originals, checked: 1, isExample: false, relinked: true))
        XCTAssertEqual(EditIn.help(side: .originals, checked: 1, isExample: false, relinked: true), RelinkWords.editRefused)
        let folder = URL(fileURLWithPath: shoot.record.photoDumpPath)
        let calls = CallCount()
        let problem = await LightCraft.edit([folder.appending(path: copied[0])], workingCopy: folder, library: root.appending(path: "Lib"),
                                            settings: LightCraftSettings(), running: false, relinked: true,
                                            runner: { _, _ in calls.add(); return ConnectionTest.Output(status: 0, stdout: "", stderr: "") },
                                            exists: { _ in true })
        XCTAssertEqual(problem, RelinkWords.editRefused)
        XCTAssertEqual(calls.count, 0, "nothing run, so no XMP is written beside the originals")
    }

    // 2
    func testReviewASameNamedFolderOnTheBackupDriveThatIsNotOursIsRefused() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        try ingest(into: shoot)
        let title = backupDrive.appending(path: "Fixture Studio/\(shoot.folder.lastPathComponent)")
        try fm.createDirectory(at: title.appending(path: "Originals"), withIntermediateDirectories: true)
        try Data("someone else's".utf8).write(to: title.appending(path: "Originals/other.CR2"))
        let before = listing(backupDrive)
        let result = run(shoot, library)
        XCTAssertEqual(result.problem, BackupWords.notOurs(title, "Backup Drive"))
        XCTAssertEqual(result.copied, 0)
        XCTAssertEqual(listing(backupDrive), before, "nothing made or written")
        XCTAssertEqual(try Data(contentsOf: title.appending(path: "Originals/other.CR2")), Data("someone else's".utf8))

        let empty = try photoshoot("Empty Already", in: library)
        try ingest(1, into: empty)
        // Alpha 52 (review fix F3): only a truly empty folder; one holding empty folders someone made is not adopted.
        try fm.createDirectory(at: backupDrive.appending(path: "Fixture Studio/Empty Already"), withIntermediateDirectories: true)
        XCTAssertEqual(run(empty, library).copied, 1, "an empty folder of that name may be used")
    }

    // 3
    func testReviewThePreviewManifestFollowsARelinkAndTheOfflineGridStillLists() throws {
        let saved = PreviewCache.root
        PreviewCache.root = root.appending(path: "Previews", directoryHint: .isDirectory)
        PreviewCache.forgetKeys()
        defer { PreviewCache.root = saved; PreviewCache.forgetKeys() }
        let (library, shoot, copied) = try backedUp()
        let entries = Dictionary(uniqueKeysWithValues: copied.map { ($0, PreviewManifest.Entry(size: 1, mtime: 1, preview: nil)) })
        try PreviewManifest.record(.originals, entries, shoot: shoot)
        let report = try XCTUnwrap(Relink.check(OriginalsIndex.read(in: shoot.folder), in: shootOriginals(shoot)))
        XCTAssertNil(library.relink(shoot, with: report))
        let moved = try XCTUnwrap(library.photoshoot(shoot.id))
        XCTAssertEqual(PreviewCache.offline(.originals, shoot: moved).files.count, 3, "Backup Drive offline right after a relink: the grid still lists")
        XCTAssertNoThrow(try PreviewManifest.record(.originals, entries, shoot: moved), "the same photoshoot, another originals location")
        XCTAssertEqual(PreviewManifest.read(in: PreviewCache.folder(for: moved)).photoDumpPath, moved.record.photoDumpPath)
        XCTAssertEqual(PreviewCache.offline(.originals, shoot: moved).files.count, 3)
    }

    // 4
    func testReviewASecondIngestDuringABackupQueuesAFollowUpRun() async throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        try ingest(2, into: shoot)
        let gate = DispatchSemaphore(value: 0), reached = DispatchSemaphore(value: 0)
        let once = CallCount()
        var s = seams
        s.copy.beforeWrite = { _ in if once.count == 0 { once.add(); reached.signal(); gate.wait() } }
        XCTAssertNil(library.startBackup(shoot, seams: s))
        await Task.detached { reached.wait() }.value
        let first = try XCTUnwrap(library.backupJob(for: shoot))
        try ingest(2, bytes: 400_000, into: shoot)
        XCTAssertEqual(library.startBackup(shoot, seams: seams), BackupWords.again("Backup Drive"))
        gate.signal()
        await first.finished()
        await library.endedRefresh?.value  // Alpha 54: the follow-up starts once the records are read again.
        let next = try XCTUnwrap(library.backupJob(for: shoot))
        XCTAssertFalse(next === first, "a follow-up run, started when the first ended")
        await next.finished()
        XCTAssertEqual(next.result?.copied, 2, "the files the second ingest brought")
        XCTAssertEqual(next.result?.alreadyThere, 2)
    }

    // 5
    func testReviewNoticesArePerPhotoshootAndKeptUntilDismissed() async throws {
        let library = library()
        let a = try photoshoot("First", in: library)
        let b = try photoshoot("Second", in: library)
        try ingest(1, into: a)
        try ingest(1, into: b)
        XCTAssertNil(library.startBackup(a, seams: seams))
        await library.backupJob(for: a)?.finished()
        let made = BackupWords.madeFolder(backupDrive.appending(path: "Fixture Studio/First"), "Backup Drive")
        XCTAssertEqual(library.backupNotice(for: a), made)
        XCTAssertNil(library.startBackup(b, seams: seams))
        await library.backupJob(for: b)?.finished()
        XCTAssertEqual(library.backupNotice(for: a), made, "kept when another photoshoot reuses the destination")
        XCTAssertNotNil(library.backupNotice(for: b))
        library.dismissBackupNotice(a)
        XCTAssertNil(library.backupNotice(for: a))
        let off = self.library(enabled: false)
        let c = try photoshoot("Third", in: off)
        XCTAssertNotNil(off.startBackup(c, seams: seams))
        XCTAssertEqual(off.backupNotice(for: c), BackupWords.switchedOff("Backup Drive"), "a refusal is shown on the photoshoot too")
    }

    // 6
    func testReviewTheAutomaticBackupFollowsOnlyACleanIngest() async throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = root.appending(path: "DirtyCard")
        try raw(card.appending(path: "DCIM/IMG_0001.CR2"), bytes: 5000)
        let job = try XCTUnwrap(library.startIngest([card.appending(path: "DCIM/IMG_0001.CR2"), card.appending(path: "DCIM/IMG_0404.CR2")],
                                                    from: card, into: shoot))
        await job.finished()
        XCTAssertEqual(job.result?.failed.count, 1)
        XCTAssertNil(library.backupJob(for: shoot), "a file failed, so no automatic backup")
    }

    // 7
    func testReviewRelinkRefusesAFolderLeadingBackIntoTheWorkingCopy() throws {
        let (_, shoot, copied) = try backedUp()
        let fake = root.appending(path: "Fake backup drive", directoryHint: .isDirectory)
        try fm.createDirectory(at: fake, withIntermediateDirectories: true)
        let day = (copied[0] as NSString).deletingLastPathComponent
        try fm.createSymbolicLink(at: fake.appending(path: day), withDestinationURL: URL(fileURLWithPath: shoot.record.photoDumpPath).appending(path: day))
        let report = try XCTUnwrap(Relink.check(OriginalsIndex.read(in: shoot.folder), in: fake,
                                                excluding: URL(fileURLWithPath: shoot.record.photoDumpPath)))
        XCTAssertFalse(report.everythingMatches)
        XCTAssertEqual(report.matched, 0)
        XCTAssertEqual(Set(report.unsafe), Set(copied))
    }

    func testReviewRelinkNeedsARecordedLocationAndTheSameEntriesAndKeepsABak() throws {
        let (library, shoot, copied) = try backedUp()
        let report = try XCTUnwrap(Relink.check(OriginalsIndex.read(in: shoot.folder), in: shootOriginals(shoot)))
        // (c) the same count, other entries: refused.
        var index = OriginalsIndex.read(in: shoot.folder)
        index[copied[0]]!.sha256 = String(repeating: "1", count: 64)
        try OriginalsIndex.add([index[copied[0]]!], in: shoot.folder, photoshoot: shoot.record.id)
        XCTAssertEqual(library.relink(shoot, with: report), RelinkWords.changedSinceCheck)
        // (b) no originals location recorded: refused.
        let url = shoot.folder.appending(path: PhotoshootRecord.fileName)
        var json = try XCTUnwrap(JSONFile.read(url))
        json["photoDumpPath"] = ""
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        library.reloadPhotoshoots()
        XCTAssertEqual(Relink.apply(report, to: try XCTUnwrap(library.photoshoot(shoot.id))), RelinkWords.noOriginalsLocation)
        let baks = try fm.contentsOfDirectory(atPath: shoot.folder.path).filter { $0.hasSuffix(".bak") }
        XCTAssertEqual(baks, [], "nothing changed, no copy needed")
    }

    func testReviewRelinkAndUndoEachKeepACopyOfTheRecordFirstAndExtraFilesAreANote() throws {
        let (library, shoot, _) = try backedUp()
        try Data("an extra".utf8).write(to: shootOriginals(shoot).appending(path: "EXTRA_0001.CR2"))
        let report = try XCTUnwrap(Relink.check(OriginalsIndex.read(in: shoot.folder), in: shootOriginals(shoot)))
        XCTAssertTrue(report.everythingMatches, "an extra file is not a mismatch")
        XCTAssertEqual(report.extra, ["EXTRA_0001.CR2"])
        XCTAssertTrue(report.lines.contains { $0.contains("EXTRA_0001.CR2") })
        let before = try Data(contentsOf: shoot.folder.appending(path: PhotoshootRecord.fileName))
        XCTAssertNil(library.relink(shoot, with: report))
        var baks = try fm.contentsOfDirectory(atPath: shoot.folder.path).filter { $0.hasSuffix(".bak") }
        XCTAssertEqual(baks.count, 1)
        XCTAssertEqual(try Data(contentsOf: shoot.folder.appending(path: baks[0])), before, "the record as it was before the relink")
        XCTAssertNil(library.undoRelink(try XCTUnwrap(library.photoshoot(shoot.id))))
        baks = try fm.contentsOfDirectory(atPath: shoot.folder.path).filter { $0.hasSuffix(".bak") }
        XCTAssertEqual(baks.count, 2, "and another before the undo")
    }

    // 8
    func testReviewUnsafeIndexPathsAreReportedAndSkippedNeverFollowed() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let copied = try ingest(1, into: shoot)
        let good = OriginalsIndex.read(in: shoot.folder)[copied[0]]!
        var escape = good
        escape.path = "../Escaped.CR2"
        var absolute = good
        absolute.path = "/tmp/Absolute.CR2"
        try OriginalsIndex.add([escape, absolute], in: shoot.folder, photoshoot: shoot.record.id)
        let result = run(shoot, library)
        XCTAssertEqual(result.copied, 1)
        XCTAssertEqual(Set(result.failed.map(\.reason)), [BackupWords.unsafePath])
        XCTAssertEqual(result.failed.count, 2)
        XCTAssertFalse(fm.fileExists(atPath: shootOriginals(shoot).deletingLastPathComponent().appending(path: "Escaped.CR2").path))
        let report = try XCTUnwrap(Relink.check(OriginalsIndex.read(in: shoot.folder), in: shootOriginals(shoot)))
        XCTAssertEqual(Set(report.unsafe), ["../Escaped.CR2", "/tmp/Absolute.CR2"])
        XCTAssertFalse(report.everythingMatches)
    }

    // 9
    func testReviewStalePartialsOnTheBackupDriveAreReportedAndLeft() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let copied = try ingest(1, into: shoot)
        XCTAssertEqual(run(shoot, library).copied, 1)
        let day = shootOriginals(shoot).appending(path: (copied[0] as NSString).deletingLastPathComponent)
        let stale = day.appending(path: ".IMG_0001.CR2.0000.lighttable-partial")
        try Data("left by a crash".utf8).write(to: stale)
        let again = run(shoot, library)
        XCTAssertEqual(again.staleParts, [(copied[0] as NSString).deletingLastPathComponent + "/.IMG_0001.CR2.0000.lighttable-partial"])
        XCTAssertTrue(again.lines.contains { $0.contains("lighttable-partial") })
        XCTAssertTrue(fm.fileExists(atPath: stale.path), "never touched")
    }

    // 10
    func testReviewTheClientsFolderIsIgnoredAndAnUnknownClientIsRefused() throws {
        let library = library()
        var d = library.places.backups[0]
        let clients = root.appending(path: "backup drive Clients")
        try fm.createDirectory(at: clients.appending(path: "Sona"), withIntermediateDirectories: true)
        d.clientsFolder = FolderRef(clients)
        library.places.updateBackup(d)
        try fm.createDirectory(at: backupDrive.appending(path: "Fixture Studio/Sona"), withIntermediateDirectories: false)
        let shoot = try photoshoot("Sona Portraits", in: library, client: Client(id: "sona", name: "Sona"))
        let t = Backup.target(for: shoot, destination: library.places.backups[0], personaFolder: "Fixture Studio", clientFolder: "Sona", seams: seams)
        XCTAssertEqual(t.originals.standardizedFileURL.path, backupDrive.appending(path: "Fixture Studio/Sona/Sona Portraits/Originals").standardizedFileURL.path,
                       "always <root>/<persona>/<client>/, the destination's Clients folder unused")
        let url = shoot.folder.appending(path: PhotoshootRecord.fileName)
        var json = try XCTUnwrap(JSONFile.read(url))
        json["client"] = "nobody-known"
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        library.reloadPhotoshoots()
        XCTAssertEqual(library.startBackup(try XCTUnwrap(library.photoshoot(shoot.id)), seams: seams), BackupWords.clientUnknown)
    }

    // 11
    func testReviewNewPhotoshootShowsAMissingPersonaOrClientFolderOnTheDestination() throws {
        let library = library()
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let client = PhotoshootPlan.make(name: "Rooftop", kind: .client, persona: p, client: Client(id: "thornbury", name: "Thornbury"), places: library.places)
        XCTAssertEqual(client.backups.first?.state, .missingParent, "the client folder under the persona isn't on Backup Drive")
        try fm.createDirectory(at: backupDrive.appending(path: "Fixture Studio/Thornbury"), withIntermediateDirectories: false)
        let again = PhotoshootPlan.make(name: "Rooftop", kind: .client, persona: p, client: Client(id: "thornbury", name: "Thornbury"), places: library.places)
        XCTAssertEqual(again.backups.first?.state, .willCreate)
        XCTAssertEqual(BackupWords.switchLabel, "Back up originals to this destination")
    }
}

/// Counts calls from any thread (a stand-in runner and a one-time gate).
final class CallCount: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var count: Int { lock.withLock { n } }
    func add() { lock.withLock { n += 1 } }
}
