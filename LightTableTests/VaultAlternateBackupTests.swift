//
//  VaultAlternateBackupTests.swift
//  LightTableTests
//
//  Slice 3 (data safety): while the Photography Vault is not connected, or the drive at its place is not the Vault, the
//  photoshoot says so at the top and offers "Select a different backup location". The chosen folder backs up this
//  photoshoot's originals only, through the same verified BackupJob, and the choice is recorded in its backups.json. Fake
//  drives under a unique temporary folder (CombinedBackUpNowTests' set-up); nothing is deleted.
//

import XCTest

@MainActor
final class VaultAlternateBackupTests: XCTestCase {
    private var root: URL!
    private var volumes: URL!
    private var vault: URL!
    private var trash: URL!
    private let fm = FileManager.default
    private var mounted: [String: VolumeFacts] = [:]

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableVaultAlternate/\(UUID().uuidString)", directoryHint: .isDirectory)
        volumes = root.appending(path: "Volumes", directoryHint: .isDirectory)
        vault = volumes.appending(path: "Test Vault 256", directoryHint: .isDirectory)
        trash = root.appending(path: "Stand-in Trash", directoryHint: .isDirectory)
        for folder in [volumes!, trash!, root.appending(path: "Photography/Fixture Studio"), root.appending(path: "Bench")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        mounted = [root.appending(path: "boot").path: VolumeFacts(mountPoint: "/", uuid: "BOOT", isLocal: true)]
        Ingest.chunk = 1 << 20
    }

    override func tearDownWithError() throws {
        Ingest.chunk = 4 << 20
        // Nothing is removed here.
    }

    private var probe: VolumeProbe {
        let facts = mounted
        return VolumeProbe(volumesRoot: volumes, bootRoot: root.appending(path: "boot"), facts: { facts[$0.path] })
    }

    private func plugIn(uuid: String = "VAULT-1") throws {
        try fm.createDirectory(at: vault.appending(path: "Fixture Studio"), withIntermediateDirectories: true)
        mounted[vault.path] = VolumeFacts(mountPoint: vault.path, uuid: uuid, isLocal: true)
    }

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(root.appending(path: "Photography/Fixture Studio"))
        p.photoDumpFolder = FolderRef(root.appending(path: "Bench"))
        registry.update(p)
        let library = Library(persist: false, showDemo: false, personas: registry,
                              places: StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)")))
        library.volumeProbe = probe
        return library
    }

    private func shoot(_ name: String = "Rooftops", in library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: name, kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        let card = root.appending(path: "Card-\(name)", directoryHint: .isDirectory)
        var files: [URL] = []
        for n in 1...2 {
            let url = card.appending(path: String(format: "DCIM/100TEST/IMG_%04d.CR2", n))
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((0..<(200_000 + n)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ n) }).write(to: url)
            files.append(url)
        }
        XCTAssertEqual(Ingest.run(files, from: card, into: shoot).copied.count, 2)
        return shoot
    }

    private var seams: BackupSeams {
        var s = BackupSeams()
        s.copy.discard = { [trash] url in try? FileManager.default.moveItem(at: url, to: trash!.appending(path: UUID().uuidString + "-" + url.lastPathComponent)) }
        return s
    }

    private func alternates(_ shoot: Photoshoot) -> [String: BackupIndex.Destination] {
        BackupIndex.read(in: shoot.folder).destinations.filter { $0.key != PhotographyVault.destinationID }
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func expectStarted(_ library: Library, _ shoot: Photoshoot, _ folder: URL, file: StaticString = #filePath, line: UInt = #line) async {
        let refusal = await library.backUpElsewhere(shoot, to: folder, seams: seams)
        XCTAssertNil(refusal, file: file, line: line)
    }

    private func expectRefused(_ library: Library, _ shoot: Photoshoot, _ folder: URL, file: StaticString = #filePath, line: UInt = #line) async {
        let refusal = await library.backUpElsewhere(shoot, to: folder, seams: seams)
        XCTAssertNotNil(refusal, folder.path, file: file, line: line)
    }

    // MARK: The banner

    func testTheBannerShowsOnlyWhileTheVaultCantBeWrittenTo() throws {
        let library = library()
        let shoot = try shoot(in: library)
        XCTAssertNil(library.vaultBanner(for: shoot), "no Vault set up: nothing to say")

        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        XCTAssertEqual(library.vaultBanner(for: shoot), "Photography Vault not connected")

        try plugIn()
        library.volumeProbe = probe
        XCTAssertNil(library.vaultBanner(for: shoot), "the Vault is there")
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        XCTAssertNil(library.vaultBanner(for: shoot), "the recorded Vault is connected")

        mounted[vault.path] = VolumeFacts(mountPoint: vault.path, uuid: "SOMEONE-ELSES", isLocal: true)
        library.volumeProbe = probe
        XCTAssertEqual(library.vaultBanner(for: shoot), "This is not the Photography Vault volume")
        XCTAssertEqual(AlternateBackupWords.button, "Select a different backup location")
    }

    // MARK: The copy

    func testTheChosenFolderBacksUpThisShootOnlyVerifiedStoppableAndResumable() async throws {
        let library = library()
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        let vaultBefore = library.places.photographyVault
        let uuidBefore = library.places.photographyVaultVolumeUUID
        let destinationsBefore = library.places.backups
        let shoot = try shoot(in: library)
        let other = try self.shoot("Harbour", in: library)
        let spare = try folder("Spare Drive/Backups")

        // Stopped at once: what is verified is kept, nothing fails.
        await expectStarted(library, shoot, spare)
        library.stopAlternateBackup(shoot)
        await library.alternateBackupJob(for: shoot)?.finished()
        XCTAssertEqual(library.alternateBackupJob(for: shoot)?.result?.failed, [])

        // Resumed: everything copied and checked.
        await expectStarted(library, shoot, spare)
        await library.alternateBackupJob(for: shoot)?.finished()
        let originals = spare.appending(path: shoot.folder.lastPathComponent).appending(path: "Originals")
        let index = try XCTUnwrap(OriginalsIndex.readChecked(in: shoot.folder, workingCopy: OriginalsIndex.workingCopy(of: shoot)))
        XCTAssertEqual(index.count, 2)
        let dump = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        for e in index.values {
            XCTAssertEqual(try Data(contentsOf: originals.appending(path: e.path)), try Data(contentsOf: dump.appending(path: e.path)))
        }
        let recorded = alternates(shoot)
        XCTAssertEqual(recorded.count, 1)
        let entry = try XCTUnwrap(recorded.values.first)
        XCTAssertEqual(entry.alternateFor, PhotographyVault.destinationID, "recorded as standing in for the Vault")
        XCTAssertEqual(entry.path, originals.path)
        XCTAssertEqual(entry.verified, 2)

        // A second run copies nothing again.
        await expectStarted(library, shoot, spare)
        await library.alternateBackupJob(for: shoot)?.finished()
        let again = try XCTUnwrap(library.alternateBackupJob(for: shoot)?.result)
        XCTAssertEqual(again.copied, 0)
        XCTAssertEqual(again.alreadyThere, 2)
        XCTAssertNotNil(library.alternateBackupNotice(for: shoot))

        // The Vault setting, the destinations and every other photoshoot are as they were.
        XCTAssertEqual(library.places.photographyVault, vaultBefore)
        XCTAssertEqual(library.places.photographyVaultVolumeUUID, uuidBefore)
        XCTAssertEqual(library.places.backups, destinationsBefore)
        XCTAssertFalse(fm.fileExists(atPath: BackupIndex.url(in: other.folder).path), "another photoshoot is untouched")
        XCTAssertNil(BackupIndex.read(in: shoot.folder).destinations[PhotographyVault.destinationID], "the Vault's own record is untouched")
    }

    func testNothingAlreadyThereIsEverReplaced() async throws {
        let library = library()
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        let shoot = try shoot(in: library)

        // A same-named folder that is not this photoshoot's backup: refused, left as it is.
        let taken = try folder("Someone Else's")
        let theirs = taken.appending(path: shoot.folder.lastPathComponent).appending(path: "Originals/theirs.CR2")
        try fm.createDirectory(at: theirs.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("keep me".utf8).write(to: theirs)
        await expectRefused(library, shoot, taken)
        XCTAssertNil(library.alternateBackupJob(for: shoot))
        XCTAssertEqual(try Data(contentsOf: theirs), Data("keep me".utf8))
        XCTAssertTrue(alternates(shoot).isEmpty, "nothing recorded for a refused choice")

        // A different file at an original's place in this photoshoot's own (recorded) backup there: never written over.
        // (Files a run puts in place are locked, so the different file is put there before LightTable's run.)
        let spare = try folder("Spare")
        let originals = spare.appending(path: shoot.folder.lastPathComponent).appending(path: "Originals", directoryHint: .isDirectory)
        try BackupIndex.write(BackupIndex.Destination(path: originals.path, alternateFor: PhotographyVault.destinationID),
                              id: AlternateBackup.destinationID(for: spare), in: shoot.folder, photoshoot: shoot.record.id)
        let index = try XCTUnwrap(OriginalsIndex.readChecked(in: shoot.folder, workingCopy: OriginalsIndex.workingCopy(of: shoot)))
        let first = try XCTUnwrap(index.values.sorted { $0.path < $1.path }.first)
        let placed = originals.appending(path: first.path)
        try fm.createDirectory(at: placed.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("a different, shorter file".utf8).write(to: placed)
        await expectStarted(library, shoot, spare)
        await library.alternateBackupJob(for: shoot)?.finished()
        XCTAssertEqual(try Data(contentsOf: placed), Data("a different, shorter file".utf8))
        let result = try XCTUnwrap(library.alternateBackupJob(for: shoot)?.result)
        XCTAssertEqual(result.failed.count, 1)
        XCTAssertEqual(result.copied, 1, "the other original still goes")
    }

    // MARK: Refusals

    func testEachRefusedChoiceSaysWhyAndChangesNothing() async throws {
        let library = library()
        try plugIn()
        library.volumeProbe = probe
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        mounted[vault.path] = VolumeFacts(mountPoint: vault.path, uuid: "SOMEONE-ELSES", isLocal: true)
        library.volumeProbe = probe
        let shoot = try shoot(in: library)
        let vaultBefore = library.places.photographyVault
        let dump = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)

        let own = [shoot.folder, dump, dump.deletingLastPathComponent(), root!]
        for chosen in own {
            XCTAssertEqual(library.alternateBackupRefusal(shoot, folder: chosen), AlternateBackupWords.ownFolder, chosen.path)
        }
        let inside = dump.appending(path: "inside", directoryHint: .isDirectory)
        try fm.createDirectory(at: inside, withIntermediateDirectories: true)
        XCTAssertEqual(library.alternateBackupRefusal(shoot, folder: inside), AlternateBackupWords.ownFolder)

        let standIn = volumes.appending(path: "Unplugged Drive/Backups", directoryHint: .isDirectory)
        try fm.createDirectory(at: standIn, withIntermediateDirectories: true)
        XCTAssertEqual(library.alternateBackupRefusal(shoot, folder: standIn), AlternateBackupWords.notConnected)

        XCTAssertEqual(library.alternateBackupRefusal(shoot, folder: vault), AlternateBackupWords.isVault)
        XCTAssertEqual(library.alternateBackupRefusal(shoot, folder: vault.appending(path: "Fixture Studio")), AlternateBackupWords.isVault)

        let locked = try folder("Read Only")
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        XCTAssertEqual(library.alternateBackupRefusal(shoot, folder: locked), AlternateBackupWords.notWritable)
        XCTAssertEqual(library.alternateBackupRefusal(shoot, folder: root.appending(path: "Not There")), AlternateBackupWords.notFolder)

        for chosen in own + [inside, standIn, vault!, locked, root.appending(path: "Not There")] {
            await expectRefused(library, shoot, chosen)
        }
        XCTAssertNil(library.alternateBackupJob(for: shoot))
        XCTAssertFalse(fm.fileExists(atPath: BackupIndex.url(in: shoot.folder).path), "nothing recorded")
        XCTAssertEqual(library.places.photographyVault, vaultBefore)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: locked.path), [])
        XCTAssertNil(library.alternateBackupRefusal(shoot, folder: try folder("Fine")), "a good folder is not refused")
    }

    // MARK: backups.json

    func testTheRecordRoundTripsAndAnOlderReaderIgnoresIt() throws {
        let shootFolder = try folder("Shoot")
        let row = BackupIndex.Row(state: .verified, size: 3, sha256: "abc", verified: Date(timeIntervalSince1970: 1_800_000_000), reason: nil)
        let id = AlternateBackup.destinationID(for: URL(fileURLWithPath: "/Volumes/Spare/Backups"))
        try BackupIndex.write(BackupIndex.Destination(path: "/Volumes/Spare/Backups/Rooftops/Originals", rows: ["a.CR2": row],
                                                      alternateFor: PhotographyVault.destinationID), id: id, in: shootFolder, photoshoot: "p1")
        // A later write without the marker (an older LightTable, or a resumed run) keeps it.
        try BackupIndex.write(BackupIndex.Destination(path: "/Volumes/Spare/Backups/Rooftops/Originals", rows: ["b.CR2": row]),
                              id: id, in: shootFolder, photoshoot: "p1")
        try BackupIndex.write(BackupIndex.Destination(path: "/Volumes/backup drive/Rooftops/Originals", rows: ["a.CR2": row]),
                              id: "backupDrive", in: shootFolder, photoshoot: "p1")

        let read = BackupIndex.read(in: shootFolder)
        XCTAssertFalse(read.newer)
        XCTAssertEqual(read.destinations[id]?.alternateFor, PhotographyVault.destinationID)
        XCTAssertEqual(read.destinations[id]?.verified, 2)
        XCTAssertNil(read.destinations["backupDrive"]?.alternateFor)

        // This checks the JSON shape only (version 1, path and files as before, one added key). That an older build
        // ignores and keeps the key is not run here: it holds by reading Backup.write, which starts from the old dictionary.
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: BackupIndex.url(in: shootFolder))) as? [String: Any])
        XCTAssertEqual(json["version"] as? Int, 1)
        let alternate = try XCTUnwrap((json["destinations"] as? [String: Any])?[id] as? [String: Any])
        XCTAssertEqual(Set(alternate.keys), ["path", "files", "alternateFor"])
        XCTAssertEqual(alternate["alternateFor"] as? String, PhotographyVault.destinationID)
        XCTAssertEqual((alternate["files"] as? [String: Any])?.count, 2)
    }

    // MARK: Review fixes

    // Finding 1: an alternate copy is kept in backups.json only.
    func testAnAlternateRunLeavesPhotoshootJSONAloneAndIsNotABackup() async throws {
        let library = library()
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        let shoot = try shoot(in: library)
        let before = shoot.record.backups.map(\.destination)
        let spare = try folder("Spare Drive/Backups")
        await expectStarted(library, shoot, spare)
        await library.alternateBackupJob(for: shoot)?.finished()
        XCTAssertEqual(alternates(shoot).values.first?.verified, 2, "the copy itself was made and checked")

        library.reloadPhotoshoots()
        let after = try XCTUnwrap(library.photoshoot(shoot.id))
        XCTAssertEqual(after.record.backups.map(\.destination), before, "photoshoot.json's backups are untouched")
        XCTAssertFalse(after.record.isBackedUp, "an alternate copy alone is not backed up")
        XCTAssertNil(Relink.suggestion(for: after))
        XCTAssertFalse(library.offersRelink(after))
    }

    func testAHandWrittenAlternateEntryIsNeitherABackupNorARelinkTarget() throws {
        let library = library()
        let shoot = try shoot(in: library)
        let spare = try folder("Spare")
        try PhotoshootRecord.setBackup(.init(destination: AlternateBackup.destinationID(for: spare), name: AlternateBackupWords.name,
                                             path: spare.path, state: .verified, folderCreated: true), in: shoot.folder)
        library.reloadPhotoshoots()
        let read = try XCTUnwrap(library.photoshoot(shoot.id))
        XCTAssertTrue(read.record.backups.contains { AlternateBackup.isAlternate($0.destination) }, "the entry is there")
        XCTAssertFalse(read.record.isBackedUp)
        XCTAssertNil(Relink.suggestion(for: read))
        XCTAssertFalse(library.offersRelink(read))
    }

    // Finding 2: every busy check sees the alternate job.
    func testARunningAlternateBackupMakesThePhotoshootBusyEverywhere() async throws {
        let library = library()
        try plugIn()
        library.volumeProbe = probe
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        let shoot = try shoot(in: library)
        let spare = try folder("Spare Drive/Backups")
        XCTAssertNil(library.vaultBackupRefusal(shoot, left: 2, total: 2), "free before")
        XCTAssertFalse(library.photoshootBusy(shoot.folder))
        XCTAssertFalse(library.anyJobRunning)

        await expectStarted(library, shoot, spare)
        // No suspension between the start and these checks, so the job is still running.
        XCTAssertTrue(library.alternateBackupRunning(for: shoot.id))
        XCTAssertEqual(library.vaultBackupRefusal(shoot, left: 2, total: 2), VaultBackupWords.running)
        XCTAssertTrue(library.photoshootBusy(shoot.folder))
        XCTAssertTrue(library.anyJobRunning, "so Move RAW Workbench to... is refused as busy")
        XCTAssertEqual(library.alternateBackupRefusal(shoot, folder: spare), VaultBackupWords.running, "and a second alternate run")

        await library.alternateBackupJob(for: shoot)?.finished()
        XCTAssertFalse(library.alternateBackupRunning(for: shoot.id))
        XCTAssertNil(library.vaultBackupRefusal(shoot, left: 2, total: 2), "free again")
        XCTAssertFalse(library.photoshootBusy(shoot.folder))
        XCTAssertFalse(library.anyJobRunning)
    }

    // Finding 3: other photoshoots, the RAW Workbench and other destinations are refused.
    func testAnotherPhotoshootsFoldersAreRefused() throws {
        let library = library()
        let shoot = try shoot(in: library)
        let other = try self.shoot("Harbour", in: library)
        let otherDump = URL(fileURLWithPath: other.record.photoDumpPath, isDirectory: true)
        let inside = other.folder.appending(path: "inside", directoryHint: .isDirectory)
        try fm.createDirectory(at: inside, withIntermediateDirectories: true)
        for chosen in [other.folder, inside, otherDump] {
            XCTAssertEqual(library.alternateBackupRefusal(shoot, folder: chosen), AlternateBackupWords.otherShoot, chosen.path)
        }
        XCTAssertNil(library.alternateBackupRefusal(shoot, folder: try folder("Fine")))
    }

    func testTheWorkbenchAndOtherDestinationsAreRefused() throws {
        let bench = try folder("Workbench Root")
        let drive = try folder("Backup Drive")
        let guarded = AlternateBackup.Guarded(own: [], otherShoots: [], vault: nil, workbench: bench.path, destinations: [drive.path], probe: probe)
        XCTAssertEqual(guarded.refusal(bench), AlternateBackupWords.workbench)
        XCTAssertEqual(guarded.refusal(try folder("Workbench Root/inside")), AlternateBackupWords.workbench)
        XCTAssertEqual(guarded.refusal(drive), AlternateBackupWords.otherDestination)
        XCTAssertEqual(guarded.refusal(try folder("Backup Drive/inside")), AlternateBackupWords.otherDestination)
        XCTAssertEqual(guarded.refusal(root), AlternateBackupWords.workbench, "around one is refused too")
        XCTAssertNil(guarded.refusal(try folder("Elsewhere")))
    }
}
