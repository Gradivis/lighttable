//
//  CombinedBackUpNowTests.swift
//  LightTableTests
//
//  Combined pass, phase G: Back Up Now on the photoshoot's overview backs it up to
//  the Photography Vault only, now, through the same BackupJob, and is dimmed with its reason when it can't. Fake drives
//  under a unique temporary folder (AlphaSixtyThreeVaultTests' set-up); nothing is deleted.
//

import XCTest

@MainActor
final class CombinedBackUpNowTests: XCTestCase {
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
            .appending(path: "LightTableCombinedBackUpNow/\(UUID().uuidString)", directoryHint: .isDirectory)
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

    private func backupDrive(in library: Library) throws -> URL {
        let backupDrive = root.appending(path: "Backup Drive", directoryHint: .isDirectory)
        try fm.createDirectory(at: backupDrive.appending(path: "Fixture Studio"), withIntermediateDirectories: true)
        var d = library.places.addBackup(name: "Backup Drive", root: FolderRef(backupDrive))
        d.enabled = true
        library.places.updateBackup(d)
        return backupDrive
    }

    func testBackUpNowCopiesToTheVaultOnlyAndThenHasNothingLeft() async throws {
        try plugIn()
        let library = library()
        let backupDrive = try backupDrive(in: library)
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        let shoot = try shoot(in: library)
        let vaultDestination = try XCTUnwrap(library.places.backups.first { $0.id == PhotographyVault.destinationID })
        XCTAssertEqual(Backup.counts(of: shoot, destination: vaultDestination)?.verified, 0)
        XCTAssertNil(library.vaultBackupRefusal(shoot, left: 2))

        XCTAssertNil(library.startBackup(shoot, only: PhotographyVault.destinationID, seams: seams))
        XCTAssertEqual(library.vaultBackupRefusal(shoot, left: 2), VaultBackupWords.running, "dimmed while it runs")
        await library.backupJob(for: shoot)?.finished()

        let counts = try XCTUnwrap(Backup.counts(of: shoot, destination: vaultDestination))
        XCTAssertEqual(counts.total, 2)
        XCTAssertEqual(counts.verified, 2)
        // Slice backup-all: still offered once every original is there (it also brings the rest of the photoshoot).
        XCTAssertNil(library.vaultBackupRefusal(shoot, left: counts.total - counts.verified))
        XCTAssertEqual(Set(BackupIndex.read(in: shoot.folder).destinations.keys), [PhotographyVault.destinationID], "the Vault only")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: backupDrive.appending(path: "Fixture Studio").path), [], "nothing on Backup Drive")
    }

    func testBackUpNowIsDimmedWithItsReason() throws {
        let library = library()
        let shoot = try shoot(in: library)
        XCTAssertEqual(library.vaultBackupRefusal(shoot, left: nil), VaultBackupWords.noVault)
        XCTAssertEqual(library.startBackup(shoot, only: PhotographyVault.destinationID, seams: seams), VaultBackupWords.noVault)

        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        XCTAssertEqual(library.vaultBackupRefusal(shoot, left: nil), "Photography Vault not connected")
        XCTAssertTrue(library.startBackup(shoot, only: PhotographyVault.destinationID, seams: seams)?.contains("is not connected") == true)
        XCTAssertFalse(fm.fileExists(atPath: shoot.folder.appending(path: BackupIndex.fileName).path), "nothing backed up")

        try plugIn()
        library.volumeProbe = probe
        XCTAssertNil(library.vaultBackupRefusal(shoot, left: nil), "not known yet is not a refusal")
        var d = try XCTUnwrap(library.places.backups.first { $0.id == PhotographyVault.destinationID })
        d.enabled = false
        library.places.updateBackup(d)
        XCTAssertEqual(library.vaultBackupRefusal(shoot, left: 2), BackupWords.switchedOff(PhotographyVault.name))
        d.enabled = true
        library.places.updateBackup(d)
        // Review fix: an empty index is nothing to back up yet, never "already backed up".
        XCTAssertEqual(library.vaultBackupRefusal(shoot, left: 0, total: 0), VaultBackupWords.nothingYet)
        XCTAssertNil(library.vaultBackupRefusal(shoot, left: 0, total: 2))
    }

    func testNotForTheExamplePhotoshoot() async throws {
        let library = Library(persist: false, showDemo: true)
        await library.loadDemos()
        guard let example = library.allPhotoshoots.first(where: \.isDemo) else { throw XCTSkip("no example photoshoot loaded") }
        XCTAssertEqual(library.vaultBackupRefusal(example, left: 3), "Not for the example photoshoot.")
    }
}
