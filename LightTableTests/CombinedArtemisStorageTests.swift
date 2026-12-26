//
//  CombinedArtemisStorageTests.swift
//  LightTableTests
//
//  Combined pass, phase D1: Artemis reads the storage places, each persona's folders,
//  a photoshoot's backup state and the drive of each registration, as Settings shows them, and writes nothing. Fake
//  drives under a unique temporary folder (AlphaSixtyThreeVaultTests' set-up); nothing is deleted.
//

import XCTest

@MainActor
final class CombinedArtemisStorageTests: XCTestCase {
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
            .appending(path: "LightTableCombinedArtemisStorage/\(UUID().uuidString)", directoryHint: .isDirectory)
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

    private func run(_ library: Library, _ name: String, _ arguments: [String: JSON] = [:]) async throws -> [String: JSON] {
        let tools = ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: .init()))
        guard case let .ok(out) = try await tools.makeRegistry().tools[name]!.run(arguments) else { throw ToolError("needs confirmation") }
        return try XCTUnwrap(out.objectValue)
    }

    private func files(in folder: URL) -> [String] {
        (FileManager.default.enumerator(atPath: folder.path)?.allObjects as? [String] ?? []).sorted()
    }

    func testStoragePlacesAreWhatSettingsShows() async throws {
        try plugIn()
        let library = library()
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        library.places.finalsClientsFolder = FolderRef(root.appending(path: "Photography/Clients"))
        let before = files(in: root)
        let out = try await run(library, "get_storage_places")
        let v = try XCTUnwrap(out["photography_vault"]?.objectValue)
        XCTAssertEqual(v["path"], .string(vault.path))
        XCTAssertEqual(v["state"], "connected")
        XCTAssertEqual(v["volume_uuid_matches"], .bool(true))
        XCTAssertEqual(v["volume_uuid_recorded"], .bool(true))
        let destinations = try XCTUnwrap(out["backup_destinations"]?.arrayValue)
        XCTAssertEqual(destinations.count, 1)
        XCTAssertEqual(destinations[0].objectValue?["name"], .string(PhotographyVault.name))
        XCTAssertEqual(destinations[0].objectValue?["back_up_originals"], .bool(true))
        XCTAssertEqual(destinations[0].objectValue?["photography_vault"], .bool(true))
        XCTAssertEqual(out["clients_folders"]?.objectValue?["finals"], .string(root.appending(path: "Photography/Clients").path))
        XCTAssertEqual(out["clients_folders"]?.objectValue?["raw_workbench"], .null)
        XCTAssertEqual(out["raw_workbench"]?.objectValue?["path"], .null)

        mounted[vault.path] = VolumeFacts(mountPoint: vault.path, uuid: "OTHER", isLocal: true)
        library.volumeProbe = probe
        let other = try await run(library, "get_storage_places")
        XCTAssertEqual(other["photography_vault"]?.objectValue?["volume_uuid_matches"], .bool(false))
        XCTAssertEqual(other["photography_vault"]?.objectValue?["state"], "wrong_volume")
        XCTAssertEqual(files(in: root), before, "nothing written")
    }

    func testPersonaFoldersAndTheReleaseForm() async throws {
        let library = library()
        let out = try await run(library, "get_persona_folders")
        let persona = try XCTUnwrap(out["personas"]?.arrayValue?.compactMap(\.objectValue).first { $0["id"] == "fx-studio" })
        XCTAssertEqual(persona["finals_folder"], .string(root.appending(path: "Photography/Fixture Studio").path))
        XCTAssertEqual(persona["raw_workbench_folder"], .string(root.appending(path: "Bench").path))
        XCTAssertEqual(persona["clients_folder"], .null)
        XCTAssertEqual(persona["templates_folder"], .null)
        XCTAssertEqual(persona["blank_release_form_set"], .bool(false))
    }

    func testBackupStatusCountsClipsAndEachDestination() async throws {
        try plugIn()
        let library = library()
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        let shoot = try shoot(in: library)
        let id = JSON.string(ArtemisTools.id(of: shoot))
        let before = try await run(library, "get_backup_status", ["photoshoot": id])
        XCTAssertEqual(before["originals"], .number(2))
        XCTAssertEqual(before["videos"], .number(0))
        XCTAssertEqual(before["destinations"]?.arrayValue?.first?.objectValue?["not_backed_up"], .number(2))
        XCTAssertNil(library.startBackup(shoot, seams: seams))
        await library.backupJob(for: shoot)?.finished()
        let after = try await run(library, "get_backup_status", ["photoshoot": id])
        let vaultRow = try XCTUnwrap(after["destinations"]?.arrayValue?.first?.objectValue)
        XCTAssertEqual(vaultRow["verified"], .number(2))
        XCTAssertEqual(vaultRow["not_backed_up"], .number(0))
        XCTAssertEqual(vaultRow["failed"], .number(0))
        do { _ = try await run(library, "get_backup_status", ["photoshoot": "s000000000000"]); XCTFail("an unknown id") } catch {}
    }

    func testRegistrationsSayTheirDriveAndWhyOneIsMissing() async throws {
        let library = library()
        _ = try shoot(in: library)
        let out = try await run(library, "list_registrations")
        let rows = try XCTUnwrap(out["registrations"]?.arrayValue?.compactMap(\.objectValue))
        XCTAssertFalse(rows.isEmpty)
        for row in rows {
            XCTAssertEqual(row["volume"], "This Mac", "a temporary folder is on this Mac")
            XCTAssertEqual(row["reason"], .null)
        }
        XCTAssertEqual(ArtemisTools.volumeName("/Volumes/Photography Vault/Clients/A"), "Photography Vault")
        XCTAssertEqual(ArtemisTools.volumeName("/Users/x/Pictures"), "This Mac")
    }
}
