//
//  AlphaSixtyNineTests.swift
//  LightTableTests
//
//  Alpha 69: two guards on Remove the Files Too?. The Vault is looked at again after the
//  count, so a Vault unplugged during it no longer vouches for the originals; and a place in Settings that is too
//  broad (home, /Users, /Volumes, a whole drive as a persona folder) is never a root anything may move from. Fake drives
//  only (VolumeProbe) and a stand-in Trash in the test's own temporary folder; nothing is deleted.
//

import XCTest

/// Answers "mounted" for the Vault's drive for the first `limit` looks, then "not there".
private final class VaultSwitch {
    var looks = 0
    var limit = Int.max
}

@MainActor
final class AlphaSixtyNineTests: XCTestCase {
    private var root: URL!
    private var volumes: URL!
    private var vault: URL!
    private var standIn: URL!
    private let fm = FileManager.default
    private var mounted: [String: VolumeFacts] = [:]
    private let vaultSwitch = VaultSwitch()

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha69/\(UUID().uuidString)", directoryHint: .isDirectory)
        volumes = root.appending(path: "Volumes", directoryHint: .isDirectory)
        vault = volumes.appending(path: "Test Vault 69", directoryHint: .isDirectory)
        standIn = root.appending(path: "Stand-in Trash", directoryHint: .isDirectory)
        for folder in [volumes!, standIn!, root.appending(path: "Photography/Fixture Studio"), root.appending(path: "Bench")] {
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
        let vaultPath = vault.path
        let gate = vaultSwitch
        return VolumeProbe(volumesRoot: volumes, bootRoot: root.appending(path: "boot"), facts: { url in
            if url.path == vaultPath {
                gate.looks += 1
                if gate.looks > gate.limit { return nil }
            }
            return facts[url.path]
        })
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
        s.copy.discard = { [standIn] url in try? FileManager.default.moveItem(at: url, to: standIn!.appending(path: UUID().uuidString + "-" + url.lastPathComponent)) }
        return s
    }

    private func write(_ text: String, _ url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// A photoshoot with two originals ingested and backed up to the fake Vault, removed from the listing.
    private func removedShoot(_ library: Library, name: String = "Rooftops") async throws -> Photoshoot {
        try fm.createDirectory(at: vault.appending(path: "Fixture Studio"), withIntermediateDirectories: true)
        mounted[vault.path] = VolumeFacts(mountPoint: vault.path, uuid: "VAULT-69", isLocal: true)
        library.volumeProbe = probe
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: name, kind: .portfolio, persona: p, client: nil, places: library.places))
        var shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        let card = root.appending(path: "Card-\(name)", directoryHint: .isDirectory)
        var files: [URL] = []
        for n in 1...2 {
            let url = card.appending(path: String(format: "DCIM/100TEST/IMG_%04d.CR2", n))
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((0..<(100_000 + n)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ n) }).write(to: url)
            files.append(url)
        }
        XCTAssertEqual(Ingest.run(files, from: card, into: shoot).copied.count, 2)
        XCTAssertNil(library.startBackup(shoot, seams: backupSeams))
        await library.backupJob(for: shoot)?.finished()
        await library.endedRefresh?.value
        shoot = try XCTUnwrap(library.photoshoot(shoot.id))
        XCTAssertNil(library.forget(Registration(kind: .photoshoot, path: Library.pathKey(shoot.folder), state: .listed)))
        return shoot
    }

    private func choice(_ ticked: Set<PhotoshootFiles.Place>, card: Bool = false, name: String = "Rooftops") -> PhotoshootFiles.Choice {
        PhotoshootFiles.Choice(ticked: ticked, cardHasPhotos: card, typedName: name)
    }

    // MARK: Fix 1: the Vault is looked at again after the count

    func testAVaultUnpluggedDuringTheCountNoLongerVouchesForTheOriginals() async throws {
        let library = library()
        let shoot = try await removedShoot(library)
        let dump = URL(fileURLWithPath: shoot.record.photoDumpPath)

        // How many looks at the Vault's drive one plan takes; the drive answers for exactly those, then is gone.
        vaultSwitch.looks = 0
        let plan = await library.filesPlan(shoot)
        XCTAssertTrue(plan.vaultHoldsOriginals, "mounted while the plan is made")
        XCTAssertNil(PhotoshootFiles.confirmRefusal(plan, choice([.workbench])))
        vaultSwitch.limit = vaultSwitch.looks
        vaultSwitch.looks = 0

        let trash = FakeTrash69(standIn)
        let outcome = await library.trashFiles(shoot, choice([.workbench]), trash: trash.closure)
        XCTAssertEqual(outcome.refused, PhotoshootFilesWords.workbenchNeedsCopy)
        XCTAssertEqual(trash.moved, [])
        XCTAssertTrue(fm.fileExists(atPath: dump.path))

        // The Vault copy itself is refused too once its drive is gone; the card tick still lets the originals go.
        vaultSwitch.looks = 0
        let vaultOnly = await library.trashFiles(shoot, choice([.vault]), trash: trash.closure)
        XCTAssertNotNil(vaultOnly.refused)
        XCTAssertEqual(trash.moved, [])
        vaultSwitch.looks = 0
        let withCard = await library.trashFiles(shoot, choice([.workbench], card: true), trash: trash.closure)
        XCTAssertNil(withCard.refused, withCard.refused ?? "")
        XCTAssertEqual(trash.moved.map(\.lastPathComponent), [dump.lastPathComponent])
        XCTAssertFalse(fm.fileExists(atPath: dump.path))
    }

    func testAVaultStillThereAfterTheCountStillVouches() async throws {
        let library = library()
        let shoot = try await removedShoot(library)
        let trash = FakeTrash69(standIn)
        let outcome = await library.trashFiles(shoot, choice([.workbench]), trash: trash.closure)
        XCTAssertNil(outcome.refused, outcome.refused ?? "")
        XCTAssertEqual(trash.moved.count, 1)
    }

    // MARK: Fix 3: places too broad to move from

    func testBroadPlacesAreNeverRoots() throws {
        let guarding = VolumeGuard(name: "card", probe: probe)
        let home = NSHomeDirectory()
        let broad = [home, home + "/", "/Users", "/Users/someone", "/Users/someone/Pictures", "/Volumes", "/Volumes/Some Drive", "/", "/System",
                     "/Applications", "/private", volumes.path, volumes.appending(path: "Persona Drive").path]
            + ["Documents", "Desktop", "Downloads", "Pictures", "Movies", "Music", "Library"].map { home + "/" + $0 }
        for path in broad {
            XCTAssertTrue(PhotoshootFiles.broad(path, volumes: guarding), path)
        }
        for path in [root.appending(path: "Bench").path, root.appending(path: "Photography/Fixture Studio").path, "/Volumes/Some Drive/Photography",
                     home + "/Pictures/Photography", volumes.appending(path: "Persona Drive/Finals").path] {
            XCTAssertFalse(PhotoshootFiles.broad(path, volumes: guarding), path)
        }
        // The RAW Workbench and Photography Vault places are whole drives by design: allowed as roots, never as the item.
        XCTAssertFalse(PhotoshootFiles.broad("/Volumes/RAW Workbench", volumes: VolumeGuard(name: "card"), wholeDriveAllowed: true))
        XCTAssertTrue(PhotoshootFiles.broad("/Volumes", volumes: VolumeGuard(name: "card"), wholeDriveAllowed: true))
        XCTAssertTrue(PhotoshootFiles.broad(home, volumes: VolumeGuard(name: "card"), wholeDriveAllowed: true))
    }

    func testBroadPersonaFoldersAreDroppedFromTheRoots() throws {
        let library = library()
        var p = try XCTUnwrap(library.personas.persona("fx-studio"))
        p.finalsFolder = FolderRef(URL(fileURLWithPath: NSHomeDirectory()))
        p.photoDumpFolder = FolderRef(URL(fileURLWithPath: "/Users"))
        library.personas.update(p)
        let second = library.personas.add(name: "Second", id: "fx-second")
        var q = second
        q.finalsFolder = FolderRef(URL(fileURLWithPath: "/Volumes"))
        q.photoDumpFolder = FolderRef(root.appending(path: "Bench"))
        library.personas.update(q)
        let roots = library.filesRoots
        let all = roots.values.flatMap { $0 }.map { VolumeGuard.clean($0.path) }
        for broad in [NSHomeDirectory(), "/Users", "/Volumes"] {
            XCTAssertFalse(all.contains(VolumeGuard.clean(broad)), broad)
        }
        XCTAssertTrue(roots[.workbench]?.contains { $0.path == root.appending(path: "Bench").path } == true, "the narrow folder stays")
    }

    func testAWholeDriveAsAPersonaFolderOffersNothingInsideIt() async throws {
        let library = library()
        let drive = volumes.appending(path: "Persona Drive", directoryHint: .isDirectory)
        mounted[drive.path] = VolumeFacts(mountPoint: drive.path, uuid: "PERSONA-1", isLocal: true)
        library.volumeProbe = probe
        var p = try XCTUnwrap(library.personas.persona("fx-studio"))
        p.finalsFolder = FolderRef(drive)
        library.personas.update(p)
        try write("final", drive.appending(path: "Wide/Finals/IMG_0001.jpg"))
        try write("raw", root.appending(path: "Bench/Wide/IMG_0001.CR2"))

        let folder = root.appending(path: "Photography/Fixture Studio/Wide", directoryHint: .isDirectory)
        let record = PhotoshootRecord(id: "wide", name: "Wide", kind: .portfolio, persona: "fx-studio", client: nil, created: .now,
                                      finalsPath: drive.appending(path: "Wide/Finals").path, photoDumpPath: root.appending(path: "Bench/Wide").path,
                                      backups: [], galleries: [])
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try record.write(in: folder)
        let shoot = Photoshoot(folder: folder, record: record)

        let plan = await library.filesPlan(shoot)
        XCTAssertEqual(plan.option(.finals).refusal?.hasSuffix(PhotoshootFilesWords.outsidePlaces), true, plan.option(.finals).refusal ?? "")
        XCTAssertNil(plan.option(.workbench).refusal, "the narrow RAW Workbench folder is still offered")
        let trash = FakeTrash69(standIn)
        let outcome = await library.trashFiles(shoot, choice([.finals], name: "Wide"), trash: trash.closure)
        XCTAssertNotNil(outcome.refused)
        XCTAssertEqual(trash.moved, [])
        XCTAssertTrue(fm.fileExists(atPath: drive.appending(path: "Wide/Finals/IMG_0001.jpg").path))
    }
}

/// The stand-in Trash: moves each folder into the test's own folder and records it.
private final class FakeTrash69 {
    let folder: URL
    var moved: [URL] = []

    init(_ folder: URL) { self.folder = folder }

    var closure: (URL) throws -> Void {
        { [self] url in
            try FileManager.default.moveItem(at: url, to: folder.appending(path: UUID().uuidString + "-" + url.lastPathComponent))
            moved.append(url.standardizedFileURL)
        }
    }
}
