//
//  CombinedArtemisAskTests.swift
//  LightTableTests
//
//  Combined pass, phase D2: every storage or registration change through the bridge
//  answers needs_confirmation and changes nothing; Don't drops it; Do It runs the window's own code. Fake drives and
//  folders under a unique temporary folder (AlphaSixtyThreeVaultTests' set-up); nothing is deleted.
//

import XCTest

@MainActor
final class CombinedArtemisAskTests: XCTestCase {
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
            .appending(path: "LightTableCombinedArtemisAsk/\(UUID().uuidString)", directoryHint: .isDirectory)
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

    private var sheetOpen = false

    private func tools(_ library: Library) -> ToolRegistry {
        let tools = ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: .init()),
                                 underSheet: { [unowned self] in sheetOpen })
        return try! tools.makeRegistry()
    }

    /// Asks, and checks the answer is needs_confirmation with a request waiting and its summary.
    @discardableResult
    private func ask(_ registry: ToolRegistry, _ library: Library, _ name: String, _ a: [String: JSON]) async throws -> String {
        guard case let .needsConfirmation(pending) = try await registry.tools[name]!.run(a) else { XCTFail("\(name) acted without asking"); return "" }
        XCTAssertEqual(library.artemisRequest?.id, pending.id)
        XCTAssertTrue(pending.summary.contains(ArtemisRequest.untouched))
        return pending.summary
    }

    private func refused(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async -> String? {
        do { _ = try await registry.tools[name]!.run(a); return nil } catch let error as ToolError { return error.message } catch { return "\(error)" }
    }

    /// Every file under the fake Mac's folder with its bytes, to show nothing changed.
    private func disk() throws -> [String: Data] {
        var out: [String: Data] = [:]
        for case let path as String in fm.enumerator(atPath: root.path) ?? NSEnumerator() {
            let url = root.appending(path: path)
            var dir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &dir), !dir.boolValue { out[path] = try Data(contentsOf: url) } else { out[path] = Data() }
        }
        return out
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testEveryAskChangesNothingUntilDoItAndDontDropsIt() async throws {
        let library = library()
        let registry = tools(library)
        let workbench = try folder("Pictures/RAW Workbench")
        let before = try disk()

        try await ask(registry, library, "set_storage_place", ["place": "raw_workbench", "folder": .string(workbench.path)])
        XCTAssertNil(library.places.rawWorkbench, "nothing set while it waits")
        XCTAssertEqual(try disk(), before, "nothing written while it waits")
        // ASK-UX-b: a second ask waits in the queue behind the first; Don't on the first shows it, and drops only the first.
        guard case .needsConfirmation(let queued) = try await registry.tools["set_clients_folder"]!.run(["place": "finals", "folder": .string(workbench.path)]) else {
            return XCTFail("acted without asking")
        }
        XCTAssertTrue(queued.summary.contains(ArtemisRequest.queued(1)), queued.summary)
        XCTAssertEqual(library.artemisQueue.map(\.id), [queued.id])

        library.declineArtemisRequest()
        XCTAssertEqual(library.artemisRequest?.id, queued.id, "the next one is shown")
        XCTAssertTrue(library.artemisQueue.isEmpty)
        library.declineArtemisRequest()
        XCTAssertNil(library.artemisRequest)
        XCTAssertNil(library.places.finalsClientsFolder)
        XCTAssertNil(library.places.rawWorkbench)
        XCTAssertEqual(try disk(), before, "Don't changes nothing")
        // Review fix: after Don't, Artemis waits a minute before asking again.
        let coolingDown = await refused(registry, "set_storage_place", ["place": "raw_workbench", "folder": .string(workbench.path)])
        XCTAssertTrue(coolingDown?.contains("Don't a moment ago") == true, coolingDown ?? "asked")
        library.artemisDeclinedAt = Date().addingTimeInterval(-ArtemisRequest.askAgainAfter - 1)

        try await ask(registry, library, "set_storage_place", ["place": "raw_workbench", "folder": .string(workbench.path)])
        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        XCTAssertEqual(library.places.rawWorkbench?.path, workbench.path, "Do It sets it, as Settings does")
        XCTAssertNil(library.artemisRequest)
    }

    func testFoldersAndDestinations() async throws {
        try plugIn()
        let library = library()
        let registry = tools(library)
        let clients = try folder("Photography/Clients")
        let nas = try folder("Volumes/NAS")

        try await ask(registry, library, "set_storage_place", ["place": "photography_vault", "folder": .string(vault.path)])
        XCTAssertNil(library.places.photographyVault)
        let answer2 = await library.confirmArtemisRequest()
        XCTAssertNil(answer2)
        XCTAssertEqual(library.places.photographyVault?.path, vault.path)
        XCTAssertEqual(library.places.photographyVaultVolumeUUID, "VAULT-1", "its drive recorded, as the window does")

        try await ask(registry, library, "set_persona_folder", ["persona": "fx-studio", "kind": "clients", "folder": .string(clients.path)])
        XCTAssertNil(library.personas.persona("fx-studio")?.clientsFolder)
        let answer3 = await library.confirmArtemisRequest()
        XCTAssertNil(answer3)
        XCTAssertEqual(library.personas.persona("fx-studio")?.clientsFolder?.path, clients.path)

        try await ask(registry, library, "set_clients_folder", ["place": "finals", "folder": .string(clients.path)])
        let answer4 = await library.confirmArtemisRequest()
        XCTAssertNil(answer4)
        XCTAssertEqual(library.places.finalsClientsFolder?.path, clients.path)

        try await ask(registry, library, "add_backup_destination", ["destination_name": "", "folder": .string(nas.path)])
        XCTAssertEqual(library.places.backups.count, 1, "only the Vault while it waits")
        let answer5 = await library.confirmArtemisRequest()
        XCTAssertNil(answer5)
        let added = try XCTUnwrap(library.places.backups.first { $0.root?.path == nas.path })
        XCTAssertEqual(added.name, "NAS")
        XCTAssertFalse(added.enabled, "switched off, as Add Backup Destination leaves it")
        let answer6 = await refused(registry, "add_backup_destination", ["destination_name": "Again", "folder": .string(nas.path)])
        XCTAssertNotNil(answer6, "listed once")

        let answer7 = await refused(registry, "remove_backup_destination", ["destination": .string(PhotographyVault.destinationID)])?.contains("own row") == true
        XCTAssertTrue(answer7)
        try await ask(registry, library, "remove_backup_destination", ["destination": .string(added.id)])
        let answer8 = await library.confirmArtemisRequest()
        XCTAssertNil(answer8)
        XCTAssertFalse(library.places.backups.contains { $0.id == added.id })
        XCTAssertTrue(fm.fileExists(atPath: nas.path), "nothing on it is touched")
    }

    func testForgetAndRegisterAgainTouchNothingOnDisk() async throws {
        let library = library()
        let registry = tools(library)
        let shoot = try shoot(in: library)
        let path = try XCTUnwrap(library.registrations.first { $0.kind == .photoshoot }?.path)
        let before = try disk()

        try await ask(registry, library, "forget_photoshoot", ["path": .string(path)])
        XCTAssertNotNil(library.photoshoot(shoot.id), "still listed while it waits")
        let answer9 = await library.confirmArtemisRequest()
        XCTAssertNil(answer9)
        XCTAssertNil(library.photoshoot(shoot.id))
        XCTAssertEqual(try disk(), before, "nothing on disk is touched")

        try await ask(registry, library, "register_photoshoot", ["folder": .string(shoot.folder.path)])
        let answer10 = await library.confirmArtemisRequest()
        XCTAssertNil(answer10)
        await library.refreshAll()
        XCTAssertTrue(library.photoshoots.contains { $0.record.id == shoot.record.id }, "listed again as it is")
        XCTAssertEqual(try disk(), before, "nothing written by listing it again")
    }

    /// Review fixes: the question says the side effects; names and paths with hidden characters are refused or plain;
    /// an old request expires and is never done; Do It takes the request at once.
    func testTheQuestionSaysWhatElseChangesAndOldRequestsExpire() async throws {
        try plugIn()
        let library = library()
        let registry = tools(library)
        let summary = try await ask(registry, library, "set_storage_place", ["place": "photography_vault", "folder": .string(vault.path)])
        XCTAssertTrue(summary.contains("switched on with it"), summary)
        // ASK-UX-a: a question title, one fact per line, the footer saying what does not change.
        let question = try XCTUnwrap(library.artemisRequest?.ask)
        XCTAssertEqual(question.title, "Change the \(PhotographyVault.name)?")
        XCTAssertEqual(question.facts.map(\.label), ["Folder", "Also"])
        XCTAssertEqual(question.footer, "Only the setting changes. " + ArtemisRequest.untouched)

        // Expired: a new request may take its place, and the old one is never done.
        let old = try XCTUnwrap(library.takeArtemisRequest())
        XCTAssertNil(library.artemisRequest, "taken at once")
        let late = await library.perform(old, now: Date().addingTimeInterval(ArtemisRequest.lifetime + 1))
        XCTAssertEqual(late, ArtemisRequest.expiredNote)
        XCTAssertNil(library.places.photographyVault, "an expired request is never done")

        let stale = ArtemisRequest(id: "old", summary: "s", action: .removeBackupDestination(id: "x"), asked: Date().addingTimeInterval(-ArtemisRequest.lifetime - 1))
        XCTAssertNil(library.ask(stale), "nothing waits")
        let fresh = ArtemisRequest(id: "new", summary: "s", action: .removeBackupDestination(id: "y"))
        XCTAssertNil(library.ask(fresh), "an expired request gives way")
        XCTAssertEqual(library.artemisRequest?.id, "new")
        library.artemisRequest = nil

        let bidi = vault.path + "\u{202E}"
        let hidden = await refused(registry, "set_storage_place", ["place": "photography_vault", "folder": .string(bidi)])
        XCTAssertNotNil(hidden)
        XCTAssertTrue(ArtemisTools.hasHiddenCharacters("a\u{200B}b"))
        XCTAssertFalse(ArtemisTools.hasHiddenCharacters("/Volumes/Photography Vault"))
    }

    func testRefusalsAskNothing() async throws {
        let library = library()
        let registry = tools(library)
        let plain = try folder("Plain Folder")
        let answer11 = await refused(registry, "set_storage_place", ["place": "raw_workbench", "folder": "relative/path"])
        XCTAssertNotNil(answer11)
        let answer12 = await refused(registry, "set_storage_place", ["place": "raw_workbench", "folder": .string(root.appending(path: "Not There").path)])
        XCTAssertNotNil(answer12)
        let answer13 = await refused(registry, "set_storage_place", ["place": "elsewhere", "folder": .string(plain.path)])
        XCTAssertNotNil(answer13)
        let answer14 = await refused(registry, "set_storage_place", ["place": "raw_workbench", "folder": .string(plain.path), "extra": "x"])
        XCTAssertNotNil(answer14)
        let answer15 = await refused(registry, "register_photoshoot", ["folder": .string(plain.path)])
        XCTAssertNotNil(answer15, "no photoshoot.json there")
        let answer16 = await refused(registry, "forget_gallery", ["path": "/nowhere"])
        XCTAssertNotNil(answer16)
        let answer17 = await refused(registry, "set_persona_folder", ["persona": "nobody", "kind": "finals", "folder": .string(plain.path)])
        XCTAssertNotNil(answer17)
        let answer18 = await refused(registry, "repoint", ["kind": "photoshoot", "path": "/nowhere", "folder": .string(plain.path)])
        XCTAssertNotNil(answer18)
        XCTAssertNil(library.artemisRequest, "nothing waits after a refusal")
        // ASK-UX-b: under a sheet or alert it is queued, not refused, and shown once that closes.
        sheetOpen = true
        guard case .needsConfirmation(let held) = try await registry.tools["set_clients_folder"]!.run(["place": "finals", "folder": .string(plain.path)]) else {
            return XCTFail("acted without asking")
        }
        XCTAssertTrue(held.summary.contains(ArtemisRequest.queued(0)), held.summary)
        XCTAssertNil(library.artemisRequest, "held back under the sheet")
        sheetOpen = false
        library.promoteArtemisRequest()
        XCTAssertEqual(library.artemisRequest?.id, held.id)
    }
}
