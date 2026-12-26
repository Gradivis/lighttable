//
//  ShootRenameLibraryTests.swift
//  LightTableTests
//
//  LT-PHOTOSHOOT-RENAME: the Library's part of a rename: F5's re-point (the photoshoot's listing and its galleries'
//  follow the folder, PINs and links kept with the gallery's id) and S0's refusals (an earlier name, the example).
//  A throwaway photoshoot in a temporary folder, the Library not persisting (no record store, no bookmarks file).
//

import XCTest

/// S0 refuses a rename unless the photoshoot is on a connected Photography Vault: a stand-in Vault under `root`, with
/// this photoshoot's Originals recorded on it, so the window's tests reach the confirmation.
@MainActor
func putOnAStandInVault(_ shoot: Photoshoot, library: Library, root: URL) throws {
    let volumes = root.appending(path: "Volumes", directoryHint: .isDirectory)
    let vault = volumes.appending(path: "Test Vault", directoryHint: .isDirectory)
    let originals = vault.appending(path: "Fixture Studio/\(shoot.folder.lastPathComponent)/Originals", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: originals, withIntermediateDirectories: true)
    let facts = [vault.path: VolumeFacts(mountPoint: vault.path, uuid: "VAULT-1", isLocal: true)]
    let probe = VolumeProbe(volumesRoot: volumes, bootRoot: root.appending(path: "boot"), facts: { facts[$0.path] })
    library.volumeProbe = probe
    if library.places.photographyVault == nil { XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe)) }
    try BackupIndex.write(BackupIndex.Destination(path: originals.path), id: PhotographyVault.destinationID, in: shoot.folder, photoshoot: shoot.record.name)
}

@MainActor
final class ShootRenameLibraryTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var finals: URL!
    private var bench: URL!

    override func setUpWithError() throws {
        let real = realpath(fm.temporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true).appending(path: "LightTableShootRenameLibrary/\(UUID().uuidString)", directoryHint: .isDirectory)
        finals = root.appending(path: "iCloud/Photography")
        bench = root.appending(path: "Pictures/RAW Workbench")
        for folder in [finals.appending(path: "Fixture Studio"), finals.appending(path: "Clients"), bench.appending(path: "Fixture Studio"), bench.appending(path: "Clients")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws { try? fm.removeItem(at: root) }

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
        let library = Library(persist: false, showDemo: false, personas: registry, places: places)
        library.photosLock = PhotosSyncLock(folder: root.appending(path: "fps"))
        return library
    }

    private func photoshoot(_ name: String, in library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: name, kind: .portfolio, persona: p, client: nil, places: library.places))
        return try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
    }

    private func journal(_ shoot: Photoshoot, to: URL) -> ShootRename.Journal {
        ShootRename.Journal(photoshoot: shoot.record.id, from: shoot.record.name, to: "Forest Cabin (Elba)", folderName: to.lastPathComponent,
                            slug: "forest-cabin-elba", prefix: .init(old: ["Juniper-"], new: "Forest-Cabin-Elba-"), started: "2026-12-18T10:00:00Z",
                            stamp: "20261218-100000", step: .f5, state: .running, finals: shoot.record.finalsPath, settings: nil, vaultFinals: nil,
                            files: [], records: [:], folders: ["F3": .init(from: shoot.folder.path, to: to.path, done: true)])
    }

    func testF5MovesThePhotoshootsListingAndItsGalleriesWithTheirPINs() throws {
        let library = library()
        let shoot = try photoshoot("Juniper", in: library)
        let gallery = try XCTUnwrap(library.galleries(of: shoot).first, "a new photoshoot lists its Finals as a gallery")
        gallery.master.pin = "4826"
        gallery.save()
        let galleryID = try XCTUnwrap(gallery.galleryID)
        let relative = String(Library.pathKey(gallery.folder).dropFirst(Library.pathKey(shoot.folder).count))

        let to = shoot.folder.deletingLastPathComponent().appending(path: "Forest Cabin Elba", directoryHint: .isDirectory)
        try fm.moveItem(at: shoot.folder, to: to)
        XCTAssertNil(library.renameRepoint(journal(shoot, to: to), back: false))

        let now = try XCTUnwrap(library.photoshoots.first { $0.record.id == shoot.record.id })
        XCTAssertEqual(Library.pathKey(now.folder), Library.pathKey(to))
        XCTAssertFalse(library.registrations.contains { $0.kind == .photoshoot && $0.path == Library.pathKey(shoot.folder) })
        let moved = try XCTUnwrap(library.galleries.first { $0.galleryID == galleryID })
        XCTAssertEqual(Library.pathKey(moved.folder), Library.pathKey(to) + relative)
        XCTAssertEqual(moved.master.pin, "4826", "the Keychain owner follows the gallery")

        // And back, as a rollback does.
        try fm.moveItem(at: to, to: shoot.folder)
        XCTAssertNil(library.renameRepoint(journal(shoot, to: to), back: true))
        XCTAssertEqual(library.photoshoots.first { $0.record.id == shoot.record.id }.map { Library.pathKey($0.folder) }, Library.pathKey(shoot.folder))
    }

    func testARenameIsRefusedForANameAnotherPhotoshootHadAndForTheExample() throws {
        let library = library()
        let other = try photoshoot("Morning Beach", in: library)
        XCTAssertNil(PhotoshootRecord.setName("Morning Beach Combined", in: other.folder))
        library.reloadPhotoshoots()
        let shoot = try photoshoot("Juniper", in: library)
        let renamed = try XCTUnwrap(library.photoshoots.first { $0.record.id == other.record.id })
        XCTAssertEqual(renamed.record.aliases, ["Morning Beach"])
        XCTAssertTrue(library.nameTaken("morning beach", except: shoot), "an earlier name counts")
        let saved = RecordStore.current
        defer { RecordStore.current = saved }
        RecordStore.current = try RecordStore(root: root.appending(path: "Records", directoryHint: .isDirectory))
        XCTAssertEqual(library.renameRefusal(shoot, newName: "Morning Beach"), "Another photoshoot is called that, or was, so nothing was renamed.")
        XCTAssertEqual(library.settingsRename(shoot, typed: "Morning Beach"), .refused("Another photoshoot is called that, or was, so nothing was renamed."),
                       "LT-RENAME-UI: the Settings field refuses as the job does")
        RecordStore.current = nil
        XCTAssertEqual(library.renameRefusal(shoot, newName: "Forest Cabin (Elba)"),
                       "LightTable's record store isn't on, so the rename has nowhere to keep its journal. Nothing was changed.")
    }

    // MARK: LT-RENAME-UI: Settings › About's name field goes through the job

    func testReturnWithANewNameAsksFirstAndWritesNothing() throws {
        let library = library()
        let shoot = try photoshoot("Juniper", in: library)
        let saved = RecordStore.current
        defer { RecordStore.current = saved }
        RecordStore.current = try RecordStore(root: root.appending(path: "Records", directoryHint: .isDirectory))
        try putOnAStandInVault(shoot, library: library, root: root)
        let record = shoot.folder.appending(path: PhotoshootRecord.fileName)
        let before = try Data(contentsOf: record)
        XCTAssertEqual(library.settingsRename(shoot, typed: "  Juniper "), .unchanged)
        XCTAssertEqual(library.settingsRename(shoot, typed: " Forest Cabin (Elba) "), .confirm("Forest Cabin (Elba)"))
        try fm.createDirectory(at: library.photosLock.folder, withIntermediateDirectories: true)
        let sync = PhotosSyncLock(folder: library.photosLock.folder)
        XCTAssertTrue(sync.take())
        XCTAssertEqual(library.settingsRename(shoot, typed: "Forest Cabin (Elba)"), .refused(ShootRenameWords.syncRunning), "while the sync runs")
        sync.release()
        XCTAssertEqual(library.settingsRename(shoot, typed: "a/b"), .refused(try XCTUnwrap(PhotoshootName.problem("a/b"))))
        XCTAssertEqual(try Data(contentsOf: record), before, "nothing written: no PhotoshootRecord.setName before Start")
        XCTAssertEqual(library.photoshoots.first { $0.id == shoot.id }?.record.name, "Juniper")
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: shoot.folder.path).contains { $0.contains(".before-rename-") }, "not even the record's copy")
    }

    func testTheSheetsPlanIsTheJobsAndWritesNothing() async throws {
        let library = library()
        let shoot = try photoshoot("Juniper", in: library)
        let saved = RecordStore.current
        defer { RecordStore.current = saved }
        RecordStore.current = try RecordStore(root: root.appending(path: "Records", directoryHint: .isDirectory))
        try putOnAStandInVault(shoot, library: library, root: root)
        let before = try Data(contentsOf: shoot.folder.appending(path: PhotoshootRecord.fileName))
        let plan = await library.planRename(shoot, newName: "Forest Cabin (Elba)", folderName: ShootRename.defaultFolderName("Forest Cabin (Elba)"))
        XCTAssertNil(plan.refusal, plan.refusal ?? "")
        let journal = try XCTUnwrap(plan.journal)
        XCTAssertEqual(journal.folderName, "Forest Cabin Elba")
        XCTAssertNotNil(journal.folders["F3"])
        let lines = ShootRenameWords.planLines(journal)
        XCTAssertTrue(lines.contains { $0.hasPrefix("iCloud folder: Juniper to Forest Cabin Elba") }, "\(lines)")
        XCTAssertTrue(lines.contains("No finals are renamed."), "a new photoshoot has no finals yet")
        XCTAssertEqual(try Data(contentsOf: shoot.folder.appending(path: PhotoshootRecord.fileName)), before)
        XCTAssertNil(ShootRename.read(try XCTUnwrap(Library.renameJournalURL(id: shoot.record.id))), "no journal until Start")
    }

    func testTheExampleAndAnArchivedPhotoshootAreStillRefused() async throws {
        let library = library()
        let shoot = try photoshoot("Juniper", in: library)
        var example = shoot
        example.isDemo = true
        XCTAssertEqual(library.settingsRename(example, typed: "Other"), .refused("Not for the example photoshoot."))
        let archived = await library.archive(shoot)
        try XCTSkipIf(archived != nil, "could not archive in this fixture: \(archived ?? "")")
        let now = try XCTUnwrap(library.photoshoot(shoot.id))
        XCTAssertEqual(library.settingsRename(now, typed: "Other"), .refused("An archived photoshoot can't be renamed. Unarchive it first."))
    }
}
