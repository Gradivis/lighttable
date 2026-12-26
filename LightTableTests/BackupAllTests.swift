//
//  BackupAllTests.swift
//  LightTableTests
//
//  Slice backup-all: Back Up Now brings the whole photoshoot to the Photography Vault (VaultMirror), newest edit kept,
//  the replaced one in Previous Edits (one per file). Fake drives under a unique temporary folder (CombinedBackUpNowTests'
//  set-up); nothing is deleted here.
//

import XCTest

@MainActor
final class BackupAllTests: XCTestCase {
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
            .appending(path: "LightTableBackupAll/\(UUID().uuidString)", directoryHint: .isDirectory)
        volumes = root.appending(path: "Volumes", directoryHint: .isDirectory)
        vault = volumes.appending(path: "Test Vault 256", directoryHint: .isDirectory)
        trash = root.appending(path: "Stand-in Trash", directoryHint: .isDirectory)
        for folder in [volumes!, trash!, root.appending(path: "Photography/Fixture Studio"), root.appending(path: "Bench"),
                       vault.appending(path: "Fixture Studio")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        mounted = [root.appending(path: "boot").path: VolumeFacts(mountPoint: "/", uuid: "BOOT", isLocal: true),
                   vault.path: VolumeFacts(mountPoint: vault.path, uuid: "VAULT-1", isLocal: true)]
        Ingest.chunk = 1 << 20
    }

    override func tearDownWithError() throws {
        Ingest.chunk = 4 << 20
    }

    private var probe: VolumeProbe {
        let facts = mounted
        return VolumeProbe(volumesRoot: volumes, bootRoot: root.appending(path: "boot"), facts: { facts[$0.path] })
    }

    private var seams: BackupSeams {
        var s = BackupSeams()
        s.copy.discard = { [trash] url in try? FileManager.default.moveItem(at: url, to: trash!.appending(path: UUID().uuidString + "-" + url.lastPathComponent)) }
        s.lightroomRunning = { false }
        return s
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
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        return library
    }

    private func shoot(in library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Rooftops", kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        let card = root.appending(path: "Card", directoryHint: .isDirectory)
        let url = card.appending(path: "DCIM/100TEST/IMG_0001.CR2")
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<150_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: url)
        XCTAssertEqual(Ingest.run([url], from: card, into: shoot).copied.count, 1)
        return library.photoshoots.first { $0.record.id == record.id } ?? shoot
    }

    private func write(_ text: String, _ relative: String, in folder: URL, at date: Date? = nil) throws {
        let url = folder.appending(path: relative)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        if let date { try fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path) }
    }

    private func text(_ url: URL) -> String? { (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } }

    private func backUpNow(_ library: Library, _ shoot: Photoshoot) async throws -> BackupResult {
        XCTAssertNil(library.startBackup(shoot, only: PhotographyVault.destinationID, seams: seams))
        let job = try XCTUnwrap(library.backupJob(for: shoot))
        await job.finished()
        return try XCTUnwrap(job.result)
    }

    func testBackUpNowBringsTheWholePhotoshootAndAgainIsANoOp() async throws {
        let library = library()
        let shoot = try shoot(in: library)
        let workbench = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        let original = try XCTUnwrap(OriginalsIndex.read(in: shoot.folder).values.first)
        try write("final", "Finals/a.jpg", in: shoot.folder)
        try write("v1", "V1 Finals/b.jpg", in: shoot.folder)
        try write("v2", "V2 Finals/deep/c.jpg", in: shoot.folder)
        try write("collage", "Collages/d.png", in: shoot.folder)
        try write("anything", "Notes/plan.txt", in: shoot.folder)
        try write("junk", "Finals/.DS_Store", in: shoot.folder)
        try write("partial", "Finals/.a.jpg.X.lighttable-partial", in: shoot.folder)
        try write("stub", "Finals/.e.jpg.icloud", in: shoot.folder)
        let xmp = (original.path as NSString).deletingPathExtension + ".xmp"
        try write("<xmp/>", xmp, in: workbench)

        let first = try await backUpNow(library, shoot)
        XCTAssertNil(first.problem)
        let vaultShoot = vault.appending(path: "Fixture Studio/\(shoot.folder.lastPathComponent)", directoryHint: .isDirectory)
        XCTAssertTrue(fm.fileExists(atPath: vaultShoot.appending(path: "Originals/" + original.path).path), "the original, as before")
        XCTAssertEqual(text(vaultShoot.appending(path: "Originals/" + xmp)), "<xmp/>", "its sidecar beside it")
        for (path, body) in [("Finals/a.jpg", "final"), ("V1 Finals/b.jpg", "v1"), ("V2 Finals/deep/c.jpg", "v2"), ("Collages/d.png", "collage"),
                             ("Notes/plan.txt", "anything")] {
            XCTAssertEqual(text(vaultShoot.appending(path: path)), body, path)
        }
        XCTAssertTrue(fm.fileExists(atPath: vaultShoot.appending(path: PhotoshootRecord.fileName).path))
        for skipped in ["Finals/.DS_Store", "Finals/.a.jpg.X.lighttable-partial", "Finals/.e.jpg.icloud", BackupIndex.fileName] {
            XCTAssertFalse(fm.fileExists(atPath: vaultShoot.appending(path: skipped).path), skipped)
        }
        let folder = try XCTUnwrap(first.folder)
        XCTAssertEqual(folder.waiting, ["Finals/e.jpg"], "an iCloud placeholder is said, never read")
        XCTAssertTrue(folder.failed.isEmpty, "\(folder.failed)")

        let againRun = try await backUpNow(library, shoot)
        let again = try XCTUnwrap(againRun.folder)
        XCTAssertEqual(again.copied, [])
        XCTAssertEqual(again.replaced, [])
        XCTAssertEqual(again.unchanged, folder.copied.count)
        XCTAssertFalse(fm.fileExists(atPath: vaultShoot.appending(path: VaultMirror.previousFolderName).path), "nothing displaced")
    }

    /// HIDDEN-AUDIT: a final or a sidecar carrying the Finder hidden flag (UF_HIDDEN) is backed up like any other and
    /// counted on the re-run; the flag is not set on the Vault's copy, nor cleared on the source.
    func testBackUpNowBringsFilesWithTheFinderHiddenFlag() async throws {
        let library = library()
        let shoot = try shoot(in: library)
        let workbench = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        let original = try XCTUnwrap(OriginalsIndex.read(in: shoot.folder).values.first)
        let xmp = (original.path as NSString).deletingPathExtension + ".xmp"
        try write("final", "Finals/a.png", in: shoot.folder)
        try write("<xmp/>", xmp, in: workbench)
        for var url in [shoot.folder.appending(path: "Finals/a.png"), workbench.appending(path: xmp)] {
            var values = URLResourceValues()
            values.isHidden = true
            try url.setResourceValues(values)
        }

        let first = try await backUpNow(library, shoot)
        XCTAssertNil(first.problem)
        let vaultShoot = vault.appending(path: "Fixture Studio/\(shoot.folder.lastPathComponent)", directoryHint: .isDirectory)
        XCTAssertEqual(text(vaultShoot.appending(path: "Finals/a.png")), "final")
        XCTAssertEqual(text(vaultShoot.appending(path: "Originals/" + xmp)), "<xmp/>")
        let folder = try XCTUnwrap(first.folder)
        XCTAssertTrue(folder.copied.contains("Finals/a.png") && folder.copied.contains("Originals/" + xmp), "\(folder.copied)")
        var source = shoot.folder.appending(path: "Finals/a.png")
        source.removeAllCachedResourceValues()
        XCTAssertEqual(try source.resourceValues(forKeys: [.isHiddenKey]).isHidden, true, "the source's flag is left as it was")

        let againRun = try await backUpNow(library, shoot)
        let again = try XCTUnwrap(againRun.folder)
        XCTAssertEqual(again.copied, [])
        XCTAssertEqual(again.unchanged, folder.copied.count, "both counted as backed up")
    }

    func testTheAutomaticBackupStaysOriginalsOnly() async throws {
        let library = library()
        let shoot = try shoot(in: library)
        try write("final", "Finals/a.jpg", in: shoot.folder)
        XCTAssertNil(library.startBackup(shoot, seams: seams))
        let job = try XCTUnwrap(library.backupJob(for: shoot))
        await job.finished()
        XCTAssertNil(job.result?.folder)
        let vaultShoot = vault.appending(path: "Fixture Studio/\(shoot.folder.lastPathComponent)", directoryHint: .isDirectory)
        XCTAssertFalse(fm.fileExists(atPath: vaultShoot.appending(path: "Finals").path))
    }

    func testNewestWinsAndOnePreviousEditIsKept() async throws {
        let library = library()
        let shoot = try shoot(in: library)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try write("one", "Finals/a.jpg", in: shoot.folder, at: start)
        try write("same", "Finals/same.jpg", in: shoot.folder, at: start)
        try write("vault keeps", "Finals/old.jpg", in: shoot.folder, at: start)
        try write("full", "Finals/empty.jpg", in: shoot.folder, at: start)
        _ = try await backUpNow(library, shoot)
        let vaultShoot = vault.appending(path: "Fixture Studio/\(shoot.folder.lastPathComponent)", directoryHint: .isDirectory)
        let previous = vaultShoot.appending(path: VaultMirror.previousFolderName + "/Finals/a.jpg")

        try write("two", "Finals/a.jpg", in: shoot.folder, at: start + 60)
        try write("same", "Finals/same.jpg", in: shoot.folder, at: start + 60)
        try write("older edit", "Finals/old.jpg", in: shoot.folder, at: start - 60)
        try write("", "Finals/empty.jpg", in: shoot.folder, at: start + 60)
        let secondRun = try await backUpNow(library, shoot)
        let second = try XCTUnwrap(secondRun.folder)
        XCTAssertEqual(second.replaced, ["Finals/a.jpg"])
        XCTAssertEqual(text(vaultShoot.appending(path: "Finals/a.jpg")), "two", "the newer edit takes the place")
        XCTAssertEqual(text(previous), "one", "the replaced one is kept in Previous Edits at the same path")
        XCTAssertEqual(text(vaultShoot.appending(path: "Finals/same.jpg")), "same", "same contents, other date: left")
        XCTAssertFalse(fm.fileExists(atPath: vaultShoot.appending(path: VaultMirror.previousFolderName + "/Finals/same.jpg").path))
        XCTAssertEqual(second.vaultNewer, ["Finals/old.jpg"])
        XCTAssertEqual(text(vaultShoot.appending(path: "Finals/old.jpg")), "vault keeps", "an older source never displaces the Vault's copy")
        XCTAssertEqual(second.held, ["Finals/empty.jpg"])
        XCTAssertEqual(text(vaultShoot.appending(path: "Finals/empty.jpg")), "full", "an empty file never displaces one with something in it")
        XCTAssertTrue(Library.notice(BackupResult(folder: second))?.contains("empty") == true, "said on the photoshoot's screen")

        try write("three", "Finals/a.jpg", in: shoot.folder, at: start + 120)
        let thirdRun = try await backUpNow(library, shoot)
        let third = try XCTUnwrap(thirdRun.folder)
        XCTAssertEqual(third.replaced, ["Finals/a.jpg"])
        XCTAssertEqual(text(vaultShoot.appending(path: "Finals/a.jpg")), "three")
        XCTAssertEqual(text(previous), "two", "one earlier edit per file: the newer displaced one replaces it")
        let kept = try fm.contentsOfDirectory(atPath: previous.deletingLastPathComponent().path).filter { !$0.hasPrefix(".") }
        XCTAssertEqual(kept, ["a.jpg"], "nothing else is left beside it")
    }

    func testTheSamePathInTwoPlacesResolvesToTheNewer() async throws {
        let library = library()
        let shoot = try shoot(in: library)
        // A Finals folder kept outside the photoshoot's folder maps to the Vault's Finals too.
        let elsewhere = root.appending(path: "Elsewhere/Finals", directoryHint: .isDirectory)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try write("in the photoshoot", "Finals/a.jpg", in: shoot.folder, at: start)
        try write("elsewhere, newer", "a.jpg", in: elsewhere, at: start + 60)
        var record = shoot.record
        record.finalsPath = elsewhere.path
        let listed = VaultMirror.items(record, shootFolder: shoot.folder, vaultShoot: vault)
        let item = try XCTUnwrap(listed.items.first { $0.label == "Finals/a.jpg" })
        XCTAssertEqual(item.source.standardizedFileURL.path, elsewhere.appending(path: "a.jpg").standardizedFileURL.path)
    }
}
