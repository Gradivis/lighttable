//
//  AlphaThirtyTwoTests.swift
//  LightTableTests
//
//  Alpha 32: New Photoshoot. The location rule, the name rule and the refusals, offline backup destinations queued as
//  pending, any number of destinations, persona and client independent, and Create making exactly the photoshoot's own
//  folders, photoshoot.json and the gallery's gallery.json (through the Library, as today). Every folder is a fake one
//  in a temporary folder; persona and drive names are fixtures only.
//

import XCTest

@MainActor
final class AlphaThirtyTwoTests: XCTestCase {
    private var root: URL!
    private var icloud: URL!
    private var dump: URL!
    private var backupDrive: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        // Resolved, as a bookmark resolves it (/private/var rather than /var).
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTablePhotoshoots-\(UUID().uuidString)", directoryHint: .isDirectory)
        icloud = root.appending(path: "iCloud/Photography")
        dump = root.appending(path: "Photo Dump Folder")
        backupDrive = root.appending(path: "Backup Drive/Photography")
        for folder in [icloud.appending(path: "Dinidh O'Brien Photography"), icloud.appending(path: "Intrepid Libertine"),
                       icloud.appending(path: "Clients"), dump.appending(path: "Clients"),
                       backupDrive.appending(path: "Dinidh O'Brien Photography"), backupDrive.appending(path: "Clients")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }


    // MARK: Fixtures

    private func persona(_ id: String = "dinidh", folder: String = "Dinidh O'Brien Photography") -> Persona {
        var p = Persona(id: id, name: folder)
        p.finalsFolder = FolderRef(icloud.appending(path: folder))
        p.photoDumpFolder = FolderRef(dump)
        return p
    }

    private func places(backupDriveClients: Bool = true) -> StoragePlaces {
        let places = StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)"))
        places.finalsClientsFolder = FolderRef(icloud.appending(path: "Clients"))
        places.photoDumpClientsFolder = FolderRef(dump.appending(path: "Clients"))
        places.addBackup(name: "Backup Drive", root: FolderRef(backupDrive),
                         clientsFolder: backupDriveClients ? FolderRef(backupDrive.appending(path: "Clients")) : nil)
        return places
    }

    /// Every file and folder under the fake roots, relative to them, leaving out the settings folder.
    private func tree() -> Set<String> {
        let base = root.standardizedFileURL.path + "/"
        let all = fm.enumerator(at: root, includingPropertiesForKeys: nil)!.compactMap { ($0 as? URL)?.standardizedFileURL.path }
        return Set(all.map { String($0.dropFirst(base.count)) }.filter { !$0.hasPrefix("Settings") })
    }

    private func library(places: StoragePlaces) -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry"), keys: KeyStore.memory().store)
        return Library(persist: false, showDemo: false, personas: registry, places: places)
    }

    // MARK: Names

    func testTheNameIsKeptAsTypedButForWhatAFolderNameCannotHold() {
        XCTAssertEqual(PhotoshootName.clean("Wedding Anna and Tomas"), "Wedding Anna and Tomas")
        XCTAssertEqual(PhotoshootName.clean("  Beach/Shoot: Day 2  "), "BeachShoot Day 2")
        XCTAssertEqual(PhotoshootName.clean("..hidden"), "hidden")
        XCTAssertEqual(PhotoshootName.clean(" . ./ : "), "")
        XCTAssertEqual(PhotoshootName.clean("2026-11-15 Headshots"), "2026-11-15 Headshots", "no date prefix is added or removed")
    }

    // MARK: The location rule

    func testWithNoClientThePersonasFoldersAreUsed() {
        let plan = PhotoshootPlan.make(name: "Headshots", kind: .portfolio, persona: persona(), client: nil, places: places())
        XCTAssertNil(plan.problem)
        XCTAssertEqual(plan.finals.folder?.path, icloud.appending(path: "Dinidh O'Brien Photography/Headshots").path)
        XCTAssertEqual(plan.finalsFolder.path, icloud.appending(path: "Dinidh O'Brien Photography/Headshots/Finals").path)
        XCTAssertEqual(plan.photoDump.folder?.path, dump.appending(path: "Headshots").path)
        XCTAssertEqual(plan.backups.map(\.folder?.path), [backupDrive.appending(path: "Dinidh O'Brien Photography/Headshots").path])
        XCTAssertEqual(plan.backups.first?.originals?.path, backupDrive.appending(path: "Dinidh O'Brien Photography/Headshots/Originals").path)
        XCTAssertEqual(([plan.finals, plan.photoDump] + plan.backups).map(\.state), [.willCreate, .willCreate, .willCreate])
    }

    func testWithAClientEachPlacesClientsFolderIsUsed() {
        let client = Client(name: "Thornbury")
        let plan = PhotoshootPlan.make(name: "Rooftop Portraits", kind: .client, persona: persona(), client: client, places: places())
        XCTAssertNil(plan.problem)
        XCTAssertEqual(plan.finals.folder?.path, icloud.appending(path: "Clients/Thornbury/Rooftop Portraits").path)
        XCTAssertEqual(plan.photoDump.folder?.path, dump.appending(path: "Clients/Thornbury/Rooftop Portraits").path)
        // Alpha 51 review fix 10 (his layout): <root>/<persona>/<client>/ on a destination; its Clients folder is unused.
        XCTAssertEqual(plan.backups.first?.folder?.path, backupDrive.appending(path: "Dinidh O'Brien Photography/Thornbury/Rooftop Portraits").path)
        XCTAssertEqual(plan.finals.clientFolderToMake?.path, icloud.appending(path: "Clients/Thornbury").path,"one client level, made only inside a Clients folder")
    }

    func testAClientWithAFolderKeepsItsFolderName() {
        var client = Client(id: "thornbury", name: "Thornbury Rowan")
        client.folder = root.appending(path: "Elsewhere/thornbury-rowan")
        let plan = PhotoshootPlan.make(name: "Rooftop", kind: .client, persona: persona(), client: client, places: places())
        XCTAssertEqual(plan.finals.folder?.path, icloud.appending(path: "Clients/thornbury-rowan/Rooftop").path)
    }

    // MARK: Refusals

    func testAnEmptyNameIsRefused() {
        let plan = PhotoshootPlan.make(name: " ./ ", kind: .client, persona: persona(), client: nil, places: places())
        XCTAssertNotNil(plan.problem)
        XCTAssertThrowsError(try PhotoshootMaker.create(plan))
    }

    func testARootNotSetIsShownAndRefused() throws {
        var noFinals = persona()
        noFinals.finalsFolder = nil
        let plan = PhotoshootPlan.make(name: "Headshots", kind: .portfolio, persona: noFinals, client: nil, places: places())
        XCTAssertEqual(plan.finals.state, .notSet)
        XCTAssertNotNil(plan.problem)

        let noClients = places()
        noClients.finalsClientsFolder = nil
        let client = PhotoshootPlan.make(name: "Rooftop", kind: .client, persona: persona(), client: Client(name: "Thornbury"), places: noClients)
        XCTAssertEqual(client.finals.state, .notSet)
        XCTAssertNotNil(client.problem)

        let backupDriveWithoutClients = PhotoshootPlan.make(name: "Rooftop", kind: .client, persona: persona(), client: Client(name: "Thornbury"),
                                                      places: places(backupDriveClients: false))
        // Alpha 51: a destination with no Clients folder keeps a client's photoshoot under <persona>/<client>/ (the user's
        // rule); Create makes nothing there either way.
        XCTAssertEqual(backupDriveWithoutClients.backups.first?.folder?.path.hasSuffix("Photography/Thornbury/Rooftop"), true)
        XCTAssertNil(backupDriveWithoutClients.problem, "a destination not set up for it is left out, never a reason to stop")
        let record = try PhotoshootMaker.create(backupDriveWithoutClients)
        XCTAssertEqual(record.backups.map(\.folderCreated), [false])
        XCTAssertFalse(fm.fileExists(atPath: backupDrive.appending(path: "Clients/Thornbury").path))
    }

    func testAnExistingFolderIsNeverReused() throws {
        try fm.createDirectory(at: dump.appending(path: "Headshots"), withIntermediateDirectories: false)
        let before = tree()
        let plan = PhotoshootPlan.make(name: "Headshots", kind: .portfolio, persona: persona(), client: nil, places: places())
        XCTAssertEqual(plan.photoDump.state, .exists)
        XCTAssertNotNil(plan.problem)
        XCTAssertThrowsError(try PhotoshootMaker.create(plan))
        XCTAssertEqual(tree(), before, "nothing is made when Create is refused")
    }

    func testAPersonaFolderMissingOnADestinationIsNeverMade() {
        let plan = PhotoshootPlan.make(name: "Nimbus", kind: .portfolio, persona: persona("il", folder: "Intrepid Libertine"),
                                       client: nil, places: places())
        XCTAssertEqual(plan.backups.first?.state, .missingParent)
        XCTAssertNil(plan.problem, "left out, and said plainly")
        XCTAssertFalse(plan.backups[0].refuses)
    }

    // MARK: Backup destinations

    func testAnOfflineDestinationIsQueuedAsPending() throws {
        let places = places()
        places.addBackup(name: "Unplugged drive", root: FolderRef(root.appending(path: "Unplugged")), clientsFolder: nil)
        let plan = PhotoshootPlan.make(name: "Headshots", kind: .portfolio, persona: persona(), client: nil, places: places)
        XCTAssertNil(plan.problem, "an offline destination never blocks")
        XCTAssertEqual(plan.backups.map(\.state), [.willCreate, .offline])
        let record = try PhotoshootMaker.create(plan)
        XCTAssertEqual(record.backups.map(\.state), [.pending, .pending])
        XCTAssertEqual(record.backups.map(\.folderCreated), [false, false], "alpha 51: Create makes nothing on a destination")
        XCTAssertEqual(record.backups.last?.name, "Unplugged drive")
        XCTAssertFalse(fm.fileExists(atPath: root.appending(path: "Unplugged").path), "an offline root is never made")
    }

    func testASecondDestinationNeedsNoChange() throws {
        let second = root.appending(path: "External HDD")
        try fm.createDirectory(at: second.appending(path: "Dinidh O'Brien Photography"), withIntermediateDirectories: true)
        let places = places()
        places.addBackup(name: "External HDD", root: FolderRef(second), clientsFolder: nil)
        XCTAssertEqual(places.backups.count, 2)
        let plan = PhotoshootPlan.make(name: "Headshots", kind: .portfolio, persona: persona(), client: nil, places: places)
        _ = try PhotoshootMaker.create(plan)
        // Alpha 51: Create makes nothing on a destination; the BackupJob makes the photoshoot's folder there.
        XCTAssertFalse(fm.fileExists(atPath: second.appending(path: "Dinidh O'Brien Photography/Headshots").path))
        places.removeBackup(places.backups[1].id)
        XCTAssertEqual(places.backups.map(\.name), ["Backup Drive"])
        XCTAssertEqual(StoragePlaces(folder: places.folder).backups.map(\.name), ["Backup Drive"], "the list is saved")
    }

    func testOnlyNetworkVolumesNotYetUsedAreSuggested() {
        let places = places()
        let mounted = [backupDrive!, root.appending(path: "Air Disk"), root.appending(path: "USB Stick")]
        let suggested = places.suggestedVolumes(mounted: mounted) { $0.lastPathComponent != "USB Stick" }
        XCTAssertEqual(suggested, [root.appending(path: "Air Disk")])
    }

    // MARK: Persona and client

    func testPersonaAndClientAreIndependent() throws {
        var client = Client(id: "thornbury", name: "Thornbury")
        client.persona = "dinidh"
        let il = persona("il", folder: "Intrepid Libertine")
        let plan = PhotoshootPlan.make(name: "Editorial", kind: .press, persona: il, client: client, places: places())
        XCTAssertNil(plan.problem, "a client photoshoot goes in the Clients folders, whoever's persona it is")
        let record = try PhotoshootMaker.create(plan)
        XCTAssertEqual(record.persona, "il")
        XCTAssertEqual(record.client, "thornbury")
    }

    func testTheClientsLastPersonaIsOnlyASuggestion() {
        let places = places()
        var client = Client(id: "thornbury", name: "Thornbury")
        client.persona = "dinidh"
        XCTAssertEqual(PhotoshootPlan.persona(for: client, current: "il", picked: false, places: places), "dinidh")
        places.lastPersona["thornbury"] = "il"
        XCTAssertEqual(PhotoshootPlan.persona(for: client, current: "dinidh", picked: false, places: places), "il")
        XCTAssertEqual(PhotoshootPlan.persona(for: client, current: "dinidh", picked: true, places: places), "dinidh",
                       "a persona the person picked is never replaced")
        XCTAssertEqual(PhotoshootPlan.persona(for: nil, current: "dinidh", picked: false, places: places), "dinidh")
    }

    // MARK: Create

    func testCreateMakesExactlyThePhotoshootsFolders() throws {
        let library = library(places: places())
        let plan = PhotoshootPlan.make(name: "Rooftop Portraits", kind: .client, persona: persona(), client: Client(name: "Thornbury"),
                                       places: library.places)
        let before = tree()
        let record = try library.createPhotoshoot(plan)
        let made = tree().subtracting(before)
        XCTAssertEqual(made, [
            "iCloud/Photography/Clients/Thornbury",
            "iCloud/Photography/Clients/Thornbury/Rooftop Portraits",
            "iCloud/Photography/Clients/Thornbury/Rooftop Portraits/photoshoot.json",
            "iCloud/Photography/Clients/Thornbury/Rooftop Portraits/Finals",
            // FIN3: no gallery.json; New Photoshoot makes no gallery.
            // Alpha 62: New Photoshoot makes an empty Collages folder beside Finals.
            "iCloud/Photography/Clients/Thornbury/Rooftop Portraits/Collages",
            // The Videos folder pass: and an empty Videos folder beside Collages.
            "iCloud/Photography/Clients/Thornbury/Rooftop Portraits/Videos",
            // Alpha 51: the Lightroom catalogue folder inside the photoshoot's own folder, and nothing on Backup Drive.
            // Alpha 52: no Catalogue in the photoshoot's own folder (alpha 51 made one); it is in the RAW Workbench.
            "Photo Dump Folder/Clients/Thornbury",
            "Photo Dump Folder/Clients/Thornbury/Rooftop Portraits",
        ])
        XCTAssertTrue(before.isSubset(of: tree()), "nothing already there is moved or removed")
        XCTAssertTrue(library.galleries.isEmpty, "FIN3: no gallery is made")
        XCTAssertEqual(record.galleries, [], "FIN3: and none is linked")
        XCTAssertEqual(library.places.lastPersona["thornbury"], "dinidh")

        // FIN3: Send finals to gallery makes the gallery as Create used to, and links it.
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        let gallery = try library.sendFinalsToGallery(shoot)
        XCTAssertEqual(gallery.folder.standardizedFileURL, plan.finalsFolder.standardizedFileURL)
        XCTAssertTrue(library.galleries.contains(gallery))
        XCTAssertEqual(PhotoshootRecord.read(shoot.folder.appending(path: PhotoshootRecord.fileName))?.galleries,
                       [PhotoshootRecord.GalleryLink(folder: "Finals", sidecar: "Finals/gallery.json")])
        let sidecar = try XCTUnwrap(JSONFile.read(gallery.sidecarURL))
        XCTAssertEqual(sidecar["persona"] as? String, "dinidh")
        XCTAssertEqual(sidecar["type"] as? String, "client")
        XCTAssertEqual(sidecar["name"] as? String, "Rooftop Portraits")
        XCTAssertEqual((sidecar["client"] as? [String: Any])?["id"] as? String, "thornbury")
    }

    func testTheRecordIsAnAllowListAndRoundTrips() throws {
        let plan = PhotoshootPlan.make(name: "Headshots", kind: .portfolio, persona: persona(), client: nil, places: places())
        let record = try PhotoshootMaker.create(plan)
        let url = plan.finals.folder!.appending(path: PhotoshootRecord.fileName)
        let json = try XCTUnwrap(JSONFile.read(url))
        XCTAssertEqual(Set(json.keys), ["version", "id", "name", "kind", "persona", "client", "created", "finalsPath",
                                        "photoDumpPath", "backups", "galleries", "notes", "content"])
        XCTAssertTrue(json["content"] is NSNull, "content is reserved, not set")
        XCTAssertEqual(json["version"] as? Int, 1)
        XCTAssertTrue(json["client"] is NSNull)
        XCTAssertEqual(Set(((json["backups"] as? [[String: Any]])?.first ?? [:]).keys),
                       ["destination", "name", "path", "state", "folderCreated"])
        XCTAssertEqual(PhotoshootRecord.read(url), record)
        let text = try String(contentsOf: url, encoding: .utf8)
        for photo in [".CR2", ".CR3", ".jpg", ".JPG", "IMG_"] { XCTAssertFalse(text.contains(photo)) }

        // A record from a later version, or edited by hand, still opens; what it lacks falls back.
        try Data(#"{"name": "Old", "kind": "press", "future": true, "backups": [{"path": "/x", "state": "verified"}]}"#.utf8).write(to: url)
        let old = try XCTUnwrap(PhotoshootRecord.read(url))
        XCTAssertEqual(old.name, "Old")
        XCTAssertEqual(old.kind, .press)
        XCTAssertEqual(old.backups.first?.state, .verified)
        XCTAssertNil(old.client)
        XCTAssertEqual(old.galleries, [], "a photoshoot with no gallery is a normal state")
    }

    func testUnknownKeysAndContentSurviveARewrite() throws {
        let plan = PhotoshootPlan.make(name: "Headshots", kind: .portfolio, persona: persona(), client: nil, places: places())
        _ = try PhotoshootMaker.create(plan)
        let folder = plan.finals.folder!, url = folder.appending(path: PhotoshootRecord.fileName)
        try JSONFile.write(url, version: PhotoshootRecord.currentVersion) { old in
            var out = old
            out["later"] = ["kept": true]
            out["content"] = "nudity"
            return out
        }
        var record = try XCTUnwrap(PhotoshootRecord.read(url))
        XCTAssertEqual(record.content, "nudity")
        record.name = "Headshots again"
        try record.write(in: folder)
        let json = try XCTUnwrap(JSONFile.read(url))
        XCTAssertEqual((json["later"] as? [String: Any])?["kept"] as? Bool, true, "a key this version does not know is kept")
        XCTAssertEqual(json["content"] as? String, "nudity")
        XCTAssertEqual(json["name"] as? String, "Headshots again")
    }

    func testAFailureAfterTheWorkbenchFolderNamesTheEmptyFolderLeftBehind() throws {
        let plan = PhotoshootPlan.make(name: "Headshots", kind: .portfolio, persona: persona(), client: nil, places: places())
        XCTAssertNil(plan.problem)
        // The persona's Finals folder is moved aside between the plan and Create: nothing is in the way, but the
        // photoshoot's own folder can't be made once the RAW Workbench folder is.
        let persona = icloud.appending(path: "Dinidh O'Brien Photography")
        try fm.moveItem(at: persona, to: root.appending(path: "Moved aside"))
        let workbench = dump.appending(path: "Headshots")
        XCTAssertThrowsError(try PhotoshootMaker.create(plan)) { error in
            let message = (error as? PhotoshootMaker.Failure)?.message ?? "\(error)"
            XCTAssertTrue(message.contains("Couldn't make \(PhotoshootPlan.shown(persona.appending(path: "Headshots")))"), message)
            XCTAssertTrue(message.contains("Left behind, with no files in them: \(PhotoshootPlan.shown(workbench))."), message)
        }
        XCTAssertTrue(PhotoshootPlan.isFolder(workbench), "the RAW Workbench folder was made first")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: workbench.path), [], "and is empty, as the error says")
        XCTAssertFalse(fm.fileExists(atPath: persona.path), "nothing above the photoshoot's folder is made")
        XCTAssertEqual(plan.creates.first?.path, workbench.path, "creates lists the RAW Workbench folder first, as Create makes it")
    }

    func testCreateMakesNothingWhenAFolderIsInTheWay() throws {
        let plan = PhotoshootPlan.make(name: "Headshots", kind: .portfolio, persona: persona(), client: nil, places: places())
        // Taken between the plan and Create: the working copy's folder appears in the meantime.
        try fm.createDirectory(at: dump.appending(path: "Headshots"), withIntermediateDirectories: false)
        XCTAssertThrowsError(try PhotoshootMaker.create(plan)) { error in
            XCTAssertTrue((error as? PhotoshootMaker.Failure)?.message.contains("Headshots") ?? false)
        }
        // MCP slice 1 review (item 7): every place is looked at first, so a folder in the way stops Create before it makes
        // anything (before, Finals was made and left, then Create stopped at the working copy).
        XCTAssertFalse(fm.fileExists(atPath: plan.finalsFolder.path), "nothing is made")
        XCTAssertFalse(fm.fileExists(atPath: backupDrive.appending(path: "Dinidh O'Brien Photography/Headshots").path), "and nothing after it")
    }
}
