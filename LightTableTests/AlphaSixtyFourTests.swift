//
//  AlphaSixtyFourTests.swift
//  LightTableTests
//
//  Alpha 64, slice I: Mark Complete copies a photoshoot's finals, XMPs and Lightroom catalog
//  to its folder on the Photography Vault; Update Vault Copy keeps an old copy as .bak; Clean Up checks only the Vault.
//  Every drive is a fake one under a unique temporary folder. Nothing is deleted here.
//

import XCTest

@MainActor
final class AlphaSixtyFourTests: XCTestCase {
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
            .appending(path: "LightTableAlpha64/\(UUID().uuidString)", directoryHint: .isDirectory)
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

    private var backupSeams: BackupSeams {
        var s = BackupSeams()
        s.copy.discard = { [trash] url in try? FileManager.default.moveItem(at: url, to: trash!.appending(path: UUID().uuidString + "-" + url.lastPathComponent)) }
        return s
    }

    private func seams(lightroom: Bool = false, readBacks: ((Bool) -> Void)? = nil) -> VaultCopySeams {
        var s = VaultCopySeams()
        s.lightroomRunning = { lightroom }
        s.copy.discard = backupSeams.copy.discard
        s.copy.readBack = readBacks
        return s
    }

    private func write(_ text: String, _ url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private var vaultShoot: URL { vault.appending(path: "Fixture Studio/Rooftops", directoryHint: .isDirectory) }

    /// A photoshoot with two originals, one XMP, a catalog with a preview, and two finals (one matching no original).
    private func shoot(in library: Library, backUp: Bool = true) async throws -> Photoshoot {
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
        if backUp {
            XCTAssertNil(library.startBackup(shoot, seams: backupSeams))
            await library.backupJob(for: shoot)?.finished()
        }
        let workbench = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        let first = try XCTUnwrap(OriginalsIndex.read(in: shoot.folder).keys.sorted().first)
        try write("xmp one", workbench.appending(path: (first as NSString).deletingPathExtension + ".xmp"))
        let catalog = LightroomCatalogue.folder(ofWorkbench: workbench)
        try write("catalog", catalog.appending(path: "Rooftops.lrcat"))
        try write("preview", catalog.appending(path: "Rooftops Previews.lrdata/0/A.lrprev"))
        let finals = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        try write("final one", finals.appending(path: "IMG_0001.jpg"))
        try write("unmatched", finals.appending(path: "Unrelated.jpg"))
        return shoot
    }

    private func record(_ library: Library, _ shoot: Photoshoot) throws -> PhotoshootRecord {
        try XCTUnwrap(PhotoshootRecord.read(shoot.folder.appending(path: PhotoshootRecord.fileName)))
    }

    private func sources(_ shoot: Photoshoot) throws -> [String: Data] {
        var out: [String: Data] = [:]
        for base in [shoot.record.photoDumpPath, shoot.record.finalsPath] {
            let folder = URL(fileURLWithPath: base, isDirectory: true)
            for case let url as URL in fm.enumerator(at: folder, includingPropertiesForKeys: nil)! where !url.hasDirectoryPath {
                out[url.path] = try Data(contentsOf: url)
            }
        }
        return out
    }

    // MARK: Refused

    func testCompleteIsRefusedWhenTheVaultIsNotConnectedOrAnotherDriveAndNothingIsWritten() async throws {
        let library = library()
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        let shoot = try await shoot(in: library, backUp: false)
        let before = try Data(contentsOf: shoot.folder.appending(path: PhotoshootRecord.fileName))

        let unplugged = await library.completePhotoshoot(shoot, seams: seams())
        XCTAssertTrue(unplugged.refused?.contains("is not connected") == true, unplugged.refused ?? "not refused")
        XCTAssertFalse(fm.fileExists(atPath: vault.path), "nothing made under /Volumes")

        try plugIn()
        library.places.confirmPhotographyVault(probe: probe)
        library.volumeProbe = probe
        XCTAssertNil(library.startBackup(shoot, seams: backupSeams))
        await library.backupJob(for: shoot)?.finished()
        let afterBackup = try Data(contentsOf: shoot.folder.appending(path: PhotoshootRecord.fileName))
        mounted[vault.path] = VolumeFacts(mountPoint: vault.path, uuid: "OTHER", isLocal: true)
        library.volumeProbe = probe
        let other = await library.completePhotoshoot(shoot, seams: seams())
        XCTAssertTrue(other.refused?.contains("is not the Photography Vault volume") == true, other.refused ?? "not refused")
        XCTAssertFalse(fm.fileExists(atPath: vaultShoot.appending(path: "Finals").path), "no finals written")
        XCTAssertFalse(fm.fileExists(atPath: vaultShoot.appending(path: "Catalogue").path), "no catalog written")
        XCTAssertEqual(try Data(contentsOf: shoot.folder.appending(path: PhotoshootRecord.fileName)), afterBackup, "flag not set")
        XCTAssertNotEqual(before.count, 0)
        XCTAssertNil(try record(library, shoot).completedAt)
    }

    // MARK: Complete

    func testCompleteCopiesFinalsXMPsAndCatalogVerifiedAndSetsTheFlagAdditively() async throws {
        try plugIn()
        let library = library()
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        let shoot = try await shoot(in: library)
        let sourcesBefore = try sources(shoot)
        let jsonBefore = try XCTUnwrap(JSONFile.read(shoot.folder.appending(path: PhotoshootRecord.fileName)))

        // The confirmation warns about unmatched finals and allows.
        let matching = FinalsMatching(matched: ["IMG_0001.jpg": "x/IMG_0001.CR2"], finalsWithoutOriginal: ["Unrelated.jpg"],
                                      originalsWithoutFinal: ["x/IMG_0002.CR2"], updated: .now)
        XCTAssertEqual(VaultCopyWords.confirmation(matching, files: 2),
                       ["Finals to send: 2 files (1 photo)", "2 originals, 1 exported", "1 final could not be matched to an original"])
        XCTAssertEqual(VaultCopyWords.confirmation(FinalsMatching(matched: ["a.jpg": "a.CR2"], updated: .now), files: nil), ["1 originals, 1 exported"], "no nagging")

        var readBacks: [Bool] = []
        let outcome = await library.completePhotoshoot(shoot, seams: seams(readBacks: { readBacks.append($0) }))
        XCTAssertNil(outcome.refused)
        XCTAssertEqual(outcome.failed, [])
        let first = try XCTUnwrap(OriginalsIndex.read(in: shoot.folder).keys.sorted().first)
        let xmp = "Originals/" + (first as NSString).deletingPathExtension + ".xmp"
        XCTAssertEqual(Set(outcome.copied), ["Finals/IMG_0001.jpg", "Finals/Unrelated.jpg", xmp, "Catalogue/Lightroom/Rooftops.lrcat",
                                              "Catalogue/Lightroom/Rooftops Previews.lrdata/0/A.lrprev"])
        XCTAssertEqual(readBacks.count, 4, "each copy but the preview read back (the preview by size and time, as Clean Up)")
        XCTAssertEqual(try String(contentsOf: vaultShoot.appending(path: "Finals/Unrelated.jpg"), encoding: .utf8), "unmatched")
        XCTAssertEqual(try String(contentsOf: vaultShoot.appending(path: "Catalogue/Lightroom/Rooftops.lrcat"), encoding: .utf8), "catalog")
        XCTAssertEqual(try String(contentsOf: vaultShoot.appending(path: xmp), encoding: .utf8), "xmp one")

        let r = try record(library, shoot)
        XCTAssertNotNil(r.completedAt)
        XCTAssertFalse(r.vaultCatalogPending)
        let jsonAfter = try XCTUnwrap(JSONFile.read(shoot.folder.appending(path: PhotoshootRecord.fileName)))
        for (key, value) in jsonBefore { XCTAssertTrue((jsonAfter[key] as AnyObject?)?.isEqual(value) == true, "\(key) kept") }
        XCTAssertEqual(Set(jsonAfter.keys).subtracting(jsonBefore.keys), ["completedAt"], "additive")
        XCTAssertEqual(try sources(shoot), sourcesBefore, "nothing on the source side changed or went")
    }

    func testLightroomOpenSkipsOnlyTheCatalogThenUpdateCopiesIt() async throws {
        try plugIn()
        let library = library()
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        let shoot = try await shoot(in: library)
        let outcome = await library.completePhotoshoot(shoot, seams: seams(lightroom: true))
        XCTAssertEqual(outcome.copied.count, 3)
        XCTAssertTrue(outcome.line.contains(VaultCopyWords.closeLightroom), outcome.line)
        XCTAssertFalse(fm.fileExists(atPath: vaultShoot.appending(path: "Catalogue").path))
        XCTAssertTrue(try record(library, shoot).vaultCatalogPending)
        XCTAssertNotNil(try record(library, shoot).completedAt)

        let current = try XCTUnwrap(library.photoshoot(shoot.id))
        let update = await library.updateVaultCopy(current, seams: seams())
        XCTAssertNil(update.refused)
        XCTAssertEqual(update.copied.count, 2, "the catalog and its preview")
        XCTAssertEqual(update.unchanged, 3)
        XCTAssertFalse(try record(library, shoot).vaultCatalogPending)
    }

    // MARK: Update Vault Copy

    func testUpdateKeepsTheOldCopyAsBakThenBak2AndNeverOverwrites() async throws {
        try plugIn()
        let library = library()
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        let shoot = try await shoot(in: library)
        let refused = await library.updateVaultCopy(shoot, seams: seams())
        XCTAssertEqual(refused.refused, VaultCopyWords.notComplete, "only once Complete")

        _ = await library.completePhotoshoot(shoot, seams: seams())
        var current = try XCTUnwrap(library.photoshoot(shoot.id))
        let unchangedCount = await library.vaultChanges(current)
        XCTAssertEqual(unchangedCount, 0)
        let same = await library.updateVaultCopy(current, seams: seams())
        XCTAssertEqual(same.copied, [])
        XCTAssertEqual(same.replaced, [])
        XCTAssertEqual(same.unchanged, 5)

        let final = URL(fileURLWithPath: shoot.record.finalsPath).appending(path: "IMG_0001.jpg")
        let onVault = vaultShoot.appending(path: "Finals/IMG_0001.jpg")
        try Data("final two!".utf8).write(to: final)
        let changed = await library.vaultChanges(current)
        XCTAssertEqual(changed, 1)
        let first = await library.updateVaultCopy(current, seams: seams())
        XCTAssertEqual(first.replaced, ["Finals/IMG_0001.jpg"])
        XCTAssertEqual(try String(contentsOf: onVault, encoding: .utf8), "final two!")
        XCTAssertEqual(try String(contentsOf: onVault.appendingPathExtension("bak"), encoding: .utf8), "final one")

        try Data("final three".utf8).write(to: final)
        current = try XCTUnwrap(library.photoshoot(shoot.id))
        _ = await library.updateVaultCopy(current, seams: seams())
        XCTAssertEqual(try String(contentsOf: onVault, encoding: .utf8), "final three")
        XCTAssertEqual(try String(contentsOf: onVault.appendingPathExtension("bak"), encoding: .utf8), "final one", ".bak never overwritten")
        XCTAssertEqual(try String(contentsOf: vaultShoot.appending(path: "Finals/IMG_0001.jpg.bak2"), encoding: .utf8), "final two!")
        XCTAssertEqual(try String(contentsOf: final, encoding: .utf8), "final three", "the source untouched")

        XCTAssertNil(library.markNotComplete(current))
        XCTAssertNil(try record(library, shoot).completedAt)
        XCTAssertTrue(fm.fileExists(atPath: onVault.path), "copies stay")
    }

    func testUpdateVaultCopyAndMarkNotCompleteAreOnlyOfferedOnceCompleteAndSayWhyNot() async throws {
        let (library, shoot) = try await completedLibrary()
        XCTAssertEqual(library.updateVaultCopyRefusal(shoot), VaultPageButtons.notCompleteYet)
        XCTAssertNotNil(library.markNotCompleteRefusal(shoot))

        _ = await library.completePhotoshoot(shoot, seams: seams())
        let done = try XCTUnwrap(library.photoshoot(shoot.id))
        XCTAssertNil(library.updateVaultCopyRefusal(done))
        XCTAssertNil(library.markNotCompleteRefusal(done))

        library.vaultProgress[shoot.id] = "Copying"
        XCTAssertEqual(library.updateVaultCopyRefusal(done), VaultCopyWords.busy)
        XCTAssertEqual(library.markNotCompleteRefusal(done), VaultCopyWords.busy)
        library.vaultProgress[shoot.id] = nil

        XCTAssertNil(library.markNotComplete(done))
        let after = try XCTUnwrap(library.photoshoot(shoot.id))
        XCTAssertEqual(library.updateVaultCopyRefusal(after), VaultPageButtons.notCompleteYet)
    }

    // MARK: Review fixes

    private func completedLibrary() async throws -> (Library, Photoshoot) {
        try plugIn()
        let library = library()
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        return (library, try await shoot(in: library))
    }

    func testCompleteAndUpdateAreRefusedWhileTheWorkbenchOrFinalsCannotBeReached() async throws {
        let (library, shoot) = try await completedLibrary()
        let workbench = URL(fileURLWithPath: shoot.record.photoDumpPath), aside = root.appending(path: "Aside-\(UUID().uuidString)")
        try fm.moveItem(at: workbench, to: aside)
        let noBench = await library.completePhotoshoot(shoot, seams: seams())
        XCTAssertEqual(noBench.refused, VaultCopyWords.workbenchUnreachable)
        XCTAssertNil(try record(library, shoot).completedAt)
        XCTAssertFalse(fm.fileExists(atPath: vaultShoot.appending(path: "Finals").path), "nothing written")
        try fm.moveItem(at: aside, to: workbench)

        let finals = URL(fileURLWithPath: shoot.record.finalsPath)
        try fm.moveItem(at: finals, to: aside)
        let noFinals = await library.completePhotoshoot(shoot, seams: seams())
        XCTAssertEqual(noFinals.refused, VaultCopyWords.finalsUnreachable)
        XCTAssertNil(try record(library, shoot).completedAt)
        try fm.moveItem(at: aside, to: finals)

        _ = await library.completePhotoshoot(shoot, seams: seams())
        let current = try XCTUnwrap(library.photoshoot(shoot.id))
        try fm.moveItem(at: workbench, to: aside)
        let update = await library.updateVaultCopy(current, seams: seams())
        XCTAssertEqual(update.refused, VaultCopyWords.workbenchUnreachable)
    }

    func testLightroomOpenedDuringTheCatalogCopyLeavesTheCatalogPending() async throws {
        let (library, shoot) = try await completedLibrary()
        var s = seams()
        var calls = 0
        s.lightroomRunning = { calls += 1; return calls > 1 }
        let outcome = await library.completePhotoshoot(shoot, seams: s)
        XCTAssertTrue(outcome.line.contains(VaultCopyWords.lightroomOpened), outcome.line)
        XCTAssertTrue(try record(library, shoot).vaultCatalogPending)
    }

    func testNoRoomOnTheVaultStopsBeforeAnOldCopyIsKeptAsBak() async throws {
        let (library, shoot) = try await completedLibrary()
        _ = await library.completePhotoshoot(shoot, seams: seams())
        let current = try XCTUnwrap(library.photoshoot(shoot.id))
        try Data("final two!".utf8).write(to: URL(fileURLWithPath: shoot.record.finalsPath).appending(path: "IMG_0001.jpg"))
        try Data("unmatched two".utf8).write(to: URL(fileURLWithPath: shoot.record.finalsPath).appending(path: "Unrelated.jpg"))
        var s = seams()
        s.copy.freeSpace = { _ in 0 }
        let outcome = await library.updateVaultCopy(current, seams: s)
        XCTAssertTrue(outcome.line.contains("Not enough free space"), outcome.line)
        XCTAssertEqual(outcome.replaced, [])
        XCTAssertEqual(outcome.failed, [], "stopped, not carried on")
        XCTAssertFalse(fm.fileExists(atPath: vaultShoot.appending(path: "Finals/IMG_0001.jpg.bak").path), "no .bak without room for the new copy")
        XCTAssertEqual(try String(contentsOf: vaultShoot.appending(path: "Finals/IMG_0001.jpg"), encoding: .utf8), "final one")
    }

    func testCleanUpIsRefusedWhileTheVaultCopyRuns() async throws {
        let (library, shoot) = try await completedLibrary()
        library.vaultProgress[shoot.id] = "Copying"
        let refused = await library.startCleanup(shoot, seams: { var s = CleanupSeams(); s.lightroomRunning = { false }; return s }())
        XCTAssertEqual(refused, VaultCopyWords.cleanupBusy)
    }

    func testAReplacementVaultDriveIsUsedOnlyOnceConfirmed() throws {
        try plugIn(uuid: "VAULT-1")
        let places = StoragePlaces(folder: root.appending(path: "Settings/replace"))
        XCTAssertNil(places.setPhotographyVault(vault, probe: probe))
        XCTAssertFalse(places.canReplacePhotographyVaultDrive(probe: probe), "the recorded drive itself")
        mounted[vault.path] = VolumeFacts(mountPoint: vault.path, uuid: "NEW-2", isLocal: true)
        XCTAssertEqual(PhotographyVault.guarding(probe).state(of: vault.path, recorded: places.photographyVaultVolumeUUID), .wrongVolume, "refused until replaced")
        XCTAssertFalse(places.confirmPhotographyVault(probe: probe), "the automatic record never overwrites")
        XCTAssertTrue(places.canReplacePhotographyVaultDrive(probe: probe))
        XCTAssertEqual(places.photographyVaultVolumeUUID, "VAULT-1", "nothing changes before the confirm")
        XCTAssertNil(places.replacePhotographyVaultDrive(probe: probe))
        XCTAssertEqual(places.photographyVaultVolumeUUID, "NEW-2")
        XCTAssertEqual(StoragePlaces(folder: root.appending(path: "Settings/replace")).photographyVaultVolumeUUID, "NEW-2", "written")
        mounted[vault.path] = VolumeFacts(mountPoint: "/", uuid: "BOOT", isLocal: true)
        XCTAssertFalse(places.canReplacePhotographyVaultDrive(probe: probe), "never a plain folder standing in")
        XCTAssertNotNil(places.replacePhotographyVaultDrive(probe: probe))
        XCTAssertEqual(places.photographyVaultVolumeUUID, "NEW-2")
    }

    // MARK: Clean Up

    func testCleanUpChecksOnlyTheVaultWhenItIsSetAndNeverTheBackupDrive() async throws {
        let library = library()
        let backupDrive = root.appending(path: "Backup Drive", directoryHint: .isDirectory)
        try fm.createDirectory(at: backupDrive.appending(path: "Fixture Studio"), withIntermediateDirectories: true)
        var d = library.places.addBackup(name: "Backup Drive", root: FolderRef(backupDrive))
        d.enabled = true
        library.places.updateBackup(d)
        XCTAssertEqual(library.cleanupDestination()?.name, "Backup Drive", "no Vault: as before")

        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        XCTAssertEqual(library.cleanupDestination()?.id, PhotographyVault.destinationID, "unplugged Vault, still not Backup Drive")
        let shoot = try await shoot(in: library, backUp: false)
        let refused = await library.startCleanup(shoot, seams: { var s = CleanupSeams(); s.lightroomRunning = { false }; return s }())
        XCTAssertTrue(refused?.contains("is not connected") == true, refused ?? "not refused")
        XCTAssertNil(library.cleanupJob(for: shoot))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: backupDrive.appending(path: "Fixture Studio").path), [], "nothing written to Backup Drive")

        try plugIn()
        library.volumeProbe = probe
        XCTAssertEqual(library.cleanupDestination()?.id, PhotographyVault.destinationID)
    }
}
