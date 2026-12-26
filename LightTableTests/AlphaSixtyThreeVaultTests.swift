//
//  AlphaSixtyThreeVaultTests.swift
//  LightTableTests
//
//  Alpha 63, slice H: the Photography Vault as a backup destination on its own drive.
//  Every drive here is a fake one under a unique temporary folder, described by a fake VolumeProbe; the stand-in drive
//  has another name on purpose. Nothing is deleted here; the temporary folders go to the Trash at the end of the job.
//

import XCTest

@MainActor
final class AlphaSixtyThreeVaultTests: XCTestCase {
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
            .appending(path: "LightTableAlpha63Vault/\(UUID().uuidString)", directoryHint: .isDirectory)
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

    private func shoot(in library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Rooftops", kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        let card = root.appending(path: "Card", directoryHint: .isDirectory)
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

    // MARK: The setting

    func testTheVaultCanBeSetWhileItsDriveIsNotConnectedAndItsUUIDIsRecordedOnceItIs() throws {
        let settings = root.appending(path: "Settings/places", directoryHint: .isDirectory)
        let places = StoragePlaces(folder: settings)
        XCTAssertNil(places.setPhotographyVault(vault, probe: probe), "set while unplugged")
        XCTAssertEqual(places.photographyVault?.path, vault.path)
        XCTAssertNil(places.photographyVaultVolumeUUID)
        XCTAssertEqual(places.backups.map(\.id), [PhotographyVault.destinationID], "offered as a backup destination")
        XCTAssertTrue(places.backups[0].enabled)
        XCTAssertFalse(fm.fileExists(atPath: vault.path), "nothing made under /Volumes")

        try plugIn()
        XCTAssertTrue(places.confirmPhotographyVault(probe: probe))
        let json = try XCTUnwrap(JSONFile.read(settings.appending(path: "places.json")))
        XCTAssertEqual(json["photographyVaultVolumeUUID"] as? String, "VAULT-1")
        XCTAssertEqual((json["photographyVaultLocation"] as? [String: Any])?["path"] as? String, vault.path)
        XCTAssertEqual(json["version"] as? Int, 1)
        XCTAssertEqual(StoragePlaces(folder: settings).photographyVaultVolumeUUID, "VAULT-1", "read back")
        XCTAssertFalse(places.confirmPhotographyVault(probe: probe), "recorded once")

        mounted[vault.path] = VolumeFacts(mountPoint: "/", uuid: "BOOT", isLocal: true)
        XCTAssertNotNil(places.setPhotographyVault(vault, probe: probe), "a plain folder standing in is refused")
        XCTAssertEqual(PhotographyVault.guarding(probe).line(.notConnected), "Photography Vault not connected")
    }

    // MARK: Backing up to it

    func testAVaultBackupIsRefusedWhileNotConnectedOrAnotherDriveAndWritesNothing() async throws {
        let library = library()
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        let shoot = try shoot(in: library)
        let before = try Data(contentsOf: shoot.folder.appending(path: PhotoshootRecord.fileName))

        XCTAssertTrue(library.startBackup(shoot, seams: seams)?.contains("is not connected") == true)
        XCTAssertEqual(library.destinationLine(library.places.backups[0]), "Photography Vault not connected")
        XCTAssertFalse(fm.fileExists(atPath: vault.path), "no folder made under /Volumes")

        try plugIn(uuid: "VAULT-1")
        library.places.confirmPhotographyVault(probe: probe)
        mounted[vault.path] = VolumeFacts(mountPoint: vault.path, uuid: "OTHER", isLocal: true)
        library.volumeProbe = probe
        XCTAssertTrue(library.startBackup(shoot, seams: seams)?.contains("is not the Photography Vault volume") == true)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: vault.appending(path: "Fixture Studio").path), [], "nothing written on the other drive")
        XCTAssertEqual(try Data(contentsOf: shoot.folder.appending(path: PhotoshootRecord.fileName)), before, "the record untouched")
        XCTAssertFalse(fm.fileExists(atPath: shoot.folder.appending(path: BackupIndex.fileName).path), "no backups.json")
    }

    func testAVaultBackupCopiesAndVerifiesOnAConnectedDrive() async throws {
        try plugIn()
        let library = library()
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        XCTAssertEqual(library.places.photographyVaultVolumeUUID, "VAULT-1")
        let shoot = try shoot(in: library)
        let index = OriginalsIndex.read(in: shoot.folder)
        var readBacks: [Bool] = []
        var s = seams
        s.copy.readBack = { readBacks.append($0) }
        XCTAssertNil(library.startBackup(shoot, seams: s))
        await library.backupJob(for: shoot)?.finished()
        let originals = vault.appending(path: "Fixture Studio/Rooftops/Originals")
        for (path, entry) in index { XCTAssertEqual(try Ingest.hash(originals.appending(path: path)), entry.sha256, path) }
        XCTAssertEqual(readBacks, [true, true], "each copy read back")
        let dest = try XCTUnwrap(BackupIndex.read(in: shoot.folder).destinations[PhotographyVault.destinationID])
        XCTAssertEqual(dest.verified, 2)
        XCTAssertNil(library.destinationLine(library.places.backups[0]), "no line while connected")
    }

    // MARK: Review fix: Clean Up checks the drive it verifies against

    private var cleanupSeams: CleanupSeams {
        var s = CleanupSeams()
        s.lightroomRunning = { false }
        return s
    }

    func testCleanUpAgainstTheVaultIsRefusedOnAnotherDriveAndChecksAsBeforeOnTheRecordedOne() async throws {
        try plugIn()
        let library = library()
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        let shoot = try shoot(in: library)
        XCTAssertNil(library.startBackup(shoot, seams: seams))
        await library.backupJob(for: shoot)?.finished()

        mounted[vault.path] = VolumeFacts(mountPoint: vault.path, uuid: "OTHER", isLocal: true)
        library.volumeProbe = probe
        let refused = await library.startCleanup(shoot, seams: cleanupSeams)
        XCTAssertTrue(refused?.contains("is not the Photography Vault volume") == true, refused ?? "not refused")
        XCTAssertNil(library.cleanupJob(for: shoot))

        mounted[vault.path] = VolumeFacts(mountPoint: vault.path, uuid: "VAULT-1", isLocal: true)
        library.volumeProbe = probe
        let started = await library.startCleanup(shoot, seams: cleanupSeams)
        XCTAssertNil(started)
        let job = try XCTUnwrap(library.cleanupJob(for: shoot))
        await job.finished()
        XCTAssertEqual(job.destination.id, PhotographyVault.destinationID)
        XCTAssertEqual(job.plan?.gatePassed, true, "verified against the Vault's copies as before")
    }

    func testABackupWithTheVaultUnpluggedSaysWhatWasDoneAndWhatWasSkipped() throws {
        let library = library()
        let backupDrive = root.appending(path: "Backup Drive", directoryHint: .isDirectory)
        try fm.createDirectory(at: backupDrive.appending(path: "Fixture Studio"), withIntermediateDirectories: true)
        var d = library.places.addBackup(name: "Backup Drive", root: FolderRef(backupDrive))
        d.enabled = true
        library.places.updateBackup(d)
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        let shoot = try shoot(in: library)
        let notice = library.startBackup(shoot, seams: seams)
        XCTAssertEqual(notice, "Backing up to Backup Drive. The Photography Vault is not connected, so it was skipped.")
    }
}
