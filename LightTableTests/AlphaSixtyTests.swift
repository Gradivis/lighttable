//
//  AlphaSixtyTests.swift
//  LightTableTests
//
//  Alpha 60: Archive hides a photoshoot and Unarchive brings it back; the archive record
//  (with a copy of its record and its client's details) is kept in archive.json beside personas.json; nothing in the
//  photoshoot's folder, its RAW Workbench copy or its client's folder is written. Remove is alpha 56's Forget, renamed.
//  Content flags PhotoBomb can't be sure of are said as unknown, never as none. Fake photoshoots in a temporary folder of
//  the test's own; nothing is ever deleted or moved to the Trash.
//

import XCTest

@MainActor
final class AlphaSixtyTests: XCTestCase {
    private var root: URL!
    private var finals: URL!
    private var bench: URL!
    private var clientsDocs: URL!
    private var settings: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha60/\(UUID().uuidString)", directoryHint: .isDirectory)
        finals = root.appending(path: "iCloud/Photography")
        bench = root.appending(path: "Pictures/RAW Workbench")
        clientsDocs = root.appending(path: "iCloud/Clients")
        settings = root.appending(path: "Settings")
        for folder in [finals.appending(path: "Fixture Studio"), finals.appending(path: "Clients"), bench.appending(path: "Fixture Studio"),
                       bench.appending(path: "Clients"), clientsDocs!] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    private func library() -> Library {
        let registry = PersonaRegistry(folder: settings, keys: KeyStore.memory().store)
        if registry.persona("fx-studio") == nil {
            var p = registry.add(name: "Fixture Studio", id: "fx-studio")
            p.finalsFolder = FolderRef(finals.appending(path: "Fixture Studio"))
            p.photoDumpFolder = FolderRef(bench.appending(path: "Fixture Studio"))
            p.clientsFolder = FolderRef(clientsDocs)
            registry.update(p)
        }
        let places = StoragePlaces(folder: settings)
        places.finalsClientsFolder = FolderRef(finals.appending(path: "Clients"))
        places.photoDumpClientsFolder = FolderRef(bench.appending(path: "Clients"))
        return Library(persist: false, showDemo: false, personas: registry, places: places)
    }

    private func photoshoot(_ name: String, client: Client? = nil, in library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: name, kind: client == nil ? .portfolio : .client, persona: p,
                                                                           client: client, places: library.places))
        return try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
    }

    /// Every file under a folder with its bytes, to show nothing in it was written.
    private func contents(_ folder: URL) throws -> [String: Data] {
        var out: [String: Data] = [:]
        let e = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = e?.nextObject() as? URL {
            if (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
                out[String(url.path.dropFirst(folder.path.count))] = try Data(contentsOf: url)
            }
        }
        return out
    }

    private var archiveURL: URL { settings.appending(path: PhotoshootArchive.fileName) }

    private func entries() throws -> [[String: Any]] {
        try XCTUnwrap(JSONFile.read(archiveURL)?["photoshoots"] as? [[String: Any]])
    }

    private var scope: PersonaScope { .persona("fx-studio") }

    // MARK: Archive hides, writes nothing in the photoshoot, and Unarchive brings it back

    func testArchiveHidesAPhotoshootAndItsGalleryWritesNothingInItsFolderAndUnarchiveBringsItBack() async throws {
        let library = library()
        let shoot = try photoshoot("Rooftops", in: library)
        let other = try photoshoot("Harbour", in: library)
        let before = try contents(shoot.folder)
        let workbench = try contents(URL(fileURLWithPath: shoot.record.photoDumpPath))
        let gallery = try XCTUnwrap(library.galleries(of: shoot).first)
        XCTAssertTrue(library.home(HomeFilter(), onScreen: scope).galleries.contains { $0.id == gallery.id })

        let problem = await library.archive(shoot, now: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertNil(problem)
        let home = library.home(HomeFilter(), onScreen: scope)
        XCTAssertFalse(home.photoshoots.contains { $0.id == shoot.id }, "hidden from Photoshoots")
        XCTAssertTrue(home.photoshoots.contains { $0.id == other.id }, "the others stay")
        XCTAssertFalse(home.galleries.contains { $0.id == gallery.id }, "its gallery is hidden from Galleries too")
        XCTAssertTrue(library.isArchived(shoot))
        XCTAssertEqual(library.archivedShown(HomeFilter(), onScreen: scope).map(\.name), ["Rooftops"], "the visible list of archived photoshoots")
        XCTAssertTrue(library.registrations.contains { $0.kind == .photoshoot && $0.path == Library.pathKey(shoot.folder) },
                      "still listed in LightTable, only hidden")
        XCTAssertNotNil(library.photoshoot(shoot.id), "still known, so its screen and Unarchive work")
        XCTAssertEqual(try contents(shoot.folder), before, "nothing in the photoshoot's folder was written")
        XCTAssertEqual(try contents(URL(fileURLWithPath: shoot.record.photoDumpPath)), workbench, "nor in its RAW Workbench copy")

        let entry = try XCTUnwrap(entries().first)
        XCTAssertEqual(entry["folder"] as? String, Library.pathKey(shoot.folder))
        XCTAssertEqual(entry["id"] as? String, shoot.record.id)
        XCTAssertEqual(entry["name"] as? String, "Rooftops")
        XCTAssertEqual(entry["persona"] as? String, "fx-studio")
        XCTAssertEqual(entry["archived"] as? String, "2027-01-15T08:00:00Z")
        XCTAssertEqual(entry["online"] as? [String: Bool], ["archived": true], "the online side is only flagged")
        XCTAssertEqual((entry["record"] as? [String: Any])?["id"] as? String, shoot.record.id, "a copy of its record")
        XCTAssertEqual(JSONFile.read(archiveURL)?["version"] as? Int, 1)

        let again = await library.archive(shoot)
        XCTAssertEqual(again, ArchiveWords.already)
        XCTAssertEqual(try entries().count, 1, "never twice")

        let back = await library.unarchive(path: Library.pathKey(shoot.folder))
        XCTAssertNil(back)
        XCTAssertTrue(library.home(HomeFilter(), onScreen: scope).photoshoots.contains { $0.id == shoot.id })
        XCTAssertTrue(library.home(HomeFilter(), onScreen: scope).galleries.contains { $0.id == gallery.id })
        XCTAssertFalse(library.isArchived(shoot))
        XCTAssertEqual(try entries().count, 0)
        XCTAssertEqual(try contents(shoot.folder), before, "unarchiving wrote nothing in it either")
        let twice = await library.unarchive(path: Library.pathKey(shoot.folder))
        XCTAssertEqual(twice, ArchiveWords.notArchived)
    }

    func testAnArchivedPhotoshootStaysHiddenAfterARelaunch() async throws {
        let library = library()
        let shoot = try photoshoot("Rooftops", in: library)
        let archived = await library.archive(shoot)
        XCTAssertNil(archived)
        let relaunched = self.library()
        await relaunched.reloadArchive()
        XCTAssertEqual(relaunched.archived.map(\.folder), [Library.pathKey(shoot.folder)])
        XCTAssertEqual(relaunched.archived.first?.onlineArchived, true)
        XCTAssertEqual(relaunched.archivedShown(HomeFilter(), onScreen: scope).map(\.name), ["Rooftops"], "listed by name even before its folder is read")
        XCTAssertEqual(relaunched.archivedShown(HomeFilter(), onScreen: .unassigned), [], "under its own persona only")
    }

    // MARK: A client's photoshoot: record and client details go to the archive record

    func testArchivingAClientsPhotoshootKeepsItsRecordAndClientDetailsBesideThePersonaAndWritesNothingInTheClientFolder() async throws {
        let clientFolder = clientsDocs.appending(path: "ana-silva")
        try fm.createDirectory(at: clientFolder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["version": 1, "id": "ana-silva", "name": "Ana Silva", "email": "ana@example.com",
                                                    "phone": "+351 000 000 000", "zzTheirs": "kept"])
            .write(to: clientFolder.appending(path: ClientStore.fileName))
        let library = library()
        await library.refreshClients()
        let client = try XCTUnwrap(library.allClients.first { $0.id == "ana-silva" })
        let shoot = try photoshoot("Ana Silva Engagement", client: client, in: library)
        let clientBefore = try contents(clientFolder)
        let shootBefore = try contents(shoot.folder)

        let problem = await library.archive(shoot)
        XCTAssertNil(problem)
        let entry = try XCTUnwrap(entries().first)
        let details = try XCTUnwrap(entry["client"] as? [String: Any])
        XCTAssertEqual(details["name"] as? String, "Ana Silva")
        XCTAssertEqual(details["email"] as? String, "ana@example.com")
        XCTAssertEqual(details["phone"] as? String, "+351 000 000 000")
        XCTAssertEqual(details["zzTheirs"] as? String, "kept", "client.json as it is")
        let record = try XCTUnwrap(entry["record"] as? [String: Any])
        XCTAssertEqual(record["client"] as? String, "ana-silva")
        XCTAssertEqual(record["kind"] as? String, "client")
        XCTAssertEqual(try contents(clientFolder), clientBefore, "nothing in the client's folder was written")
        XCTAssertEqual(try contents(shoot.folder), shootBefore)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: settings.path).filter { $0.hasPrefix("archive") }, [PhotoshootArchive.fileName],
                       "the archive record sits beside personas.json")
    }

    func testAClientOnlyNamedInGalleriesIsKeptByItsNameEmailAndNotes() async throws {
        let library = library()
        let shoot = try photoshoot("Bea Costa", client: Client(id: "bea-costa", name: "Bea Costa", email: "bea@example.com", notes: "Morning light"), in: library)
        let problem = await library.archive(shoot)
        XCTAssertNil(problem)
        let details = try XCTUnwrap(entries().first?["client"] as? [String: String])
        XCTAssertEqual(details, ["id": "bea-costa", "name": "Bea Costa", "email": "bea@example.com", "notes": "Morning light"])
    }

    // MARK: archive.json is kept as LightTable's other stores are

    func testUnknownKeysInArchiveJsonAreKeptAndAnotherShapeOrANewerFileIsNeverWrittenOver() async throws {
        let library = library()
        let shoot = try photoshoot("Rooftops", in: library)
        let theirs: [String: Any] = ["folder": "/Volumes/Gone/Old Photoshoot", "name": "Old", "zzLater": ["x": 1]]
        try JSONSerialization.data(withJSONObject: ["version": 1, "zzTop": "kept", "photoshoots": [theirs]]).write(to: archiveURL)
        await library.reloadArchive()
        XCTAssertEqual(library.archived.map(\.name), ["Old"])

        let archived = await library.archive(shoot)
        XCTAssertNil(archived)
        var json = try XCTUnwrap(JSONFile.read(archiveURL))
        XCTAssertEqual(json["zzTop"] as? String, "kept")
        XCTAssertEqual(try entries().count, 2)
        XCTAssertEqual(try entries().first?["zzLater"] as? [String: Int], ["x": 1], "the other entry as it was")
        let back = await library.unarchive(path: Library.pathKey(shoot.folder))
        XCTAssertNil(back)
        json = try XCTUnwrap(JSONFile.read(archiveURL))
        XCTAssertEqual(json["zzTop"] as? String, "kept")
        XCTAssertEqual(try entries().map { $0["name"] as? String }, ["Old"])
        XCTAssertEqual(try entries().first?["zzLater"] as? [String: Int], ["x": 1])

        let odd = try JSONSerialization.data(withJSONObject: ["version": 1, "photoshoots": "another tool's"])
        try odd.write(to: archiveURL)
        await library.reloadArchive()
        let refused = await library.archive(shoot)
        XCTAssertNotNil(refused)
        XCTAssertEqual(try Data(contentsOf: archiveURL), odd, "another shape is never replaced")
        XCTAssertFalse(library.isArchived(shoot))

        let newer = try JSONSerialization.data(withJSONObject: ["version": 2, "photoshoots": [["folder": Library.pathKey(shoot.folder), "name": "Rooftops"]]])
        try newer.write(to: archiveURL)
        await library.reloadArchive()
        XCTAssertTrue(library.isArchived(shoot), "a newer file is still read, so what it hides stays hidden")
        let unarchive = await library.unarchive(path: Library.pathKey(shoot.folder))
        XCTAssertNotNil(unarchive)
        XCTAssertEqual(try Data(contentsOf: archiveURL), newer, "and never written over")
    }

    func testTheExampleIsNotArchivedAndArchiveIsRefusedWhileTheSettingsArePaused() async throws {
        let library = library()
        var demo = Photoshoot(folder: root.appending(path: "Example", directoryHint: .isDirectory),
                              record: PhotoshootRecord(json: ["id": "example", "name": "Example"]))
        demo.isDemo = true
        let refused = await library.archive(demo)
        XCTAssertEqual(refused, "Not for the example photoshoot.")
        XCTAssertFalse(fm.fileExists(atPath: archiveURL.path))

        let paused = self.library()
        let shoot = try photoshoot("Rooftops", in: paused)
        paused.personas.pause(waitingFor: root.appending(path: "iCloud/Settings"), iCloudRoot: root.appending(path: "iCloud"))
        let whilePaused = await paused.archive(shoot)
        XCTAssertEqual(whilePaused, SettingsLocation.paused)
        XCTAssertFalse(fm.fileExists(atPath: archiveURL.path), "nothing written while paused")
    }

    // MARK: Review fix: archive.json goes with the settings to iCloud Drive

    private var cloud: URL { root.appending(path: "Mobile Documents/com~apple~CloudDocs", directoryHint: .isDirectory) }
    private var cloudSettings: URL { cloud.appending(path: "LightTable Settings", directoryHint: .isDirectory) }

    private func archivedLibraryForCopy() async throws -> (Library, Photoshoot, SettingsPointer) {
        try fm.createDirectory(at: cloudSettings, withIntermediateDirectories: true)
        let library = library()
        let shoot = try photoshoot("Rooftops", in: library)
        let archived = await library.archive(shoot)
        XCTAssertNil(archived)
        let pointer = SettingsPointer.memory()
        let located = Library(persist: false, showDemo: false, personas: library.personas, places: library.places,
                              settings: SettingsLocation(local: settings, iCloudRoot: cloud, pointer: pointer))
        return (located, shoot, pointer)
    }

    func testCopyingTheSettingsToICloudDriveCarriesArchiveJsonSoArchivedPhotoshootsStayHidden() async throws {
        let (library, shoot, pointer) = try await archivedLibraryForCopy()
        let source = try Data(contentsOf: archiveURL)
        XCTAssertEqual(library.copySettingsToICloud(cloudSettings), .copied)
        XCTAssertEqual(pointer.get(), "LightTable Settings")
        XCTAssertEqual(try Data(contentsOf: archiveURL), source, "this Mac's archive.json is only read")
        let copied = try XCTUnwrap(JSONFile.read(cloudSettings.appending(path: PhotoshootArchive.fileName)))
        XCTAssertTrue(NSDictionary(dictionary: copied).isEqual(to: try XCTUnwrap(JSONFile.read(archiveURL))))
        await library.reloadArchive()
        XCTAssertTrue(library.isArchived(shoot), "still hidden once the settings are read from iCloud Drive")
        XCTAssertEqual(library.archivedShown(HomeFilter(), onScreen: scope).map(\.name), ["Rooftops"])
    }

    func testADifferentArchiveJsonAlreadyInICloudDriveIsNeverWrittenOver() async throws {
        let (library, _, pointer) = try await archivedLibraryForCopy()
        let theirs = Data("{\"version\": 1, \"photoshoots\": []}\n".utf8)
        try theirs.write(to: cloudSettings.appending(path: PhotoshootArchive.fileName))
        guard case .refused = library.copySettingsToICloud(cloudSettings) else { return XCTFail("a different archive.json must refuse the copy") }
        XCTAssertEqual(try Data(contentsOf: cloudSettings.appending(path: PhotoshootArchive.fileName)), theirs)
        XCTAssertFalse(fm.fileExists(atPath: cloudSettings.appending(path: SettingsLocation.fileName).path), "nothing copied")
        XCTAssertNil(pointer.get())
    }

    func testGuardSettingsWithNoArchiveJsonStillCopy() throws {
        try fm.createDirectory(at: cloudSettings, withIntermediateDirectories: true)
        let library = library()
        let pointer = SettingsPointer.memory()
        let located = Library(persist: false, showDemo: false, personas: library.personas, places: library.places,
                              settings: SettingsLocation(local: settings, iCloudRoot: cloud, pointer: pointer))
        XCTAssertEqual(located.copySettingsToICloud(cloudSettings), .copied)
        XCTAssertFalse(fm.fileExists(atPath: cloudSettings.appending(path: PhotoshootArchive.fileName).path), "none is made")
        XCTAssertTrue(fm.fileExists(atPath: cloudSettings.appending(path: SettingsLocation.fileName).path))
    }

    // MARK: Words

    func testRemoveIsTheWordForForgettingAListingAndTheArchiveWordsKeepTheVocabulary() {
        let r = Registration(kind: .photoshoot, path: "/x/Rooftops", state: .listed)
        XCTAssertEqual(RegistrationWords.forgetPhotoshoot, "Remove This Photoshoot\u{2026}")
        XCTAssertEqual(RegistrationWords.forgetGallery, "Remove Gallery\u{2026}")
        XCTAssertTrue(RegistrationWords.forgetQuestion(r).hasPrefix("Remove \u{201C}Rooftops\u{201D}? Nothing on disk is touched"))
        let words = [ArchiveWords.archive, ArchiveWords.unarchive, ArchiveWords.question("Rooftops"), ArchiveWords.listTitle, ArchiveWords.listNote,
                     ArchiveWords.already, ArchiveWords.notArchived, RegistrationWords.forgetQuestion(r)]
        for text in words {
            for word in ["project", "session", "import", " shoot ", "catalogue", "\u{2014}"] {
                XCTAssertFalse(text.lowercased().contains(word), "\(text): \(word)")
            }
        }
        XCTAssertTrue(ArchiveWords.question("Rooftops").contains("Nothing is deleted or moved"))
    }

    // MARK: Content flags PhotoBomb can't be sure of are unknown, never none

    private func finalsGallery(_ library: Library, picks: [String: Any]?, files: [String] = ["a.jpg", "b.jpg", "c.jpg"]) async throws -> Gallery {
        let shootFolder = root.appending(path: "Sintra-\(UUID().uuidString.prefix(6))", directoryHint: .isDirectory)
        let finals = shootFolder.appending(path: "Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
        for name in files { try Data([0xFF, 0xD8, 0xFF]).write(to: finals.appending(path: name)) }
        try JSONSerialization.data(withJSONObject: ["name": "Sintra", "type": "portfolio"]).write(to: finals.appending(path: Gallery.sidecarName))
        try JSONSerialization.data(withJSONObject: [
            "version": 1, "id": "shoot-\(UUID().uuidString)", "name": "Sintra", "finalsPath": finals.path,
            "galleries": [["folder": "Finals", "sidecar": "Finals/gallery.json"]],
        ]).write(to: shootFolder.appending(path: PhotoshootRecord.fileName))
        let url = shootFolder.appending(path: PhotoshootPicks.fileName)
        if let picks { try JSONSerialization.data(withJSONObject: picks).write(to: url) } else { try Data("{ not json".utf8).write(to: url) }
        let gallery = library.add(finals)
        await library.refreshAll(.explicit)
        return gallery
    }

    func testContentFlagsAreKnownWhenEveryFlaggedNameIsInTheFinals() async throws {
        let library = library()
        let gallery = try await finalsGallery(library, picks: ["version": 1, "photos": ["finals": ["a.jpg": ["content": ["nudity"]]]]])
        XCTAssertEqual(library.contentFlags(of: gallery), ["a.jpg": ["nudity"]])
        XCTAssertEqual(library.unknownContent(of: gallery), [], "b and c have no flags, and that is known")
    }

    func testContentFlagsAreUnknownWhenPicksCantBeRead() async throws {
        let library = library()
        let gallery = try await finalsGallery(library, picks: nil)
        XCTAssertEqual(library.unknownContent(of: gallery), Set(gallery.photos.map(\.id)), "never taken as safe for work")
        let plan = PhotoBomb.plan(gallery.photos.map(\.id), photos: gallery.photos, marks: gallery.marks, clientGallery: false, requirements: [],
                                  content: library.contentFlags(of: gallery), unknown: library.unknownContent(of: gallery))
        XCTAssertEqual(Set(plan.contentUnknown), Set(gallery.photos.map(\.url)))
        XCTAssertEqual(plan.content, [:])
    }

    func testContentFlagsAreUnknownForPhotosWithNoFlagsOnceAFlaggedNameIsNoLongerInTheFinals() async throws {
        let library = library()
        let gallery = try await finalsGallery(library, picks: ["version": 1, "photos": ["finals": ["a.jpg": ["content": ["sexual"]],
                                                                                                         "renamed-since.jpg": ["content": ["explicit"]]]]])
        XCTAssertEqual(library.contentFlags(of: gallery), ["a.jpg": ["sexual"]])
        XCTAssertEqual(library.unknownContent(of: gallery), ["b.jpg", "c.jpg"], "one of them may be the renamed one")
    }

    /// 207-A: a final with no flags of its own carries its original's (finals.json's row names the CR2).
    func testAFinalWithNoFlagsOfItsOwnCarriesItsOriginalsForPhotoBomb() async throws {
        let library = library()
        let gallery = try await finalsGallery(library, picks: ["version": 1, "photos": ["originals": ["IMG_1.CR2": ["content": ["explicit"]]]]])
        let shoot = try XCTUnwrap(library.photoshoot(of: gallery))
        let row = FinalRecord(original: "IMG_1.CR2", originalStamp: FileStamp(size: 1, modified: 1), sidecar: nil, sidecarStamp: nil,
                              edits: .none, exported: .now, engine: "test", finalStamp: FileStamp(size: 3, modified: 1), source: .lightTable)
        try FinalsRecord.write(["a.jpg": row], in: shoot.folder, photoshoot: shoot.record.id)
        XCTAssertEqual(library.contentFlags(of: gallery), ["a.jpg": ["explicit"]])
        XCTAssertEqual(library.unknownContent(of: gallery), [])
    }

    func testContentFlagsAreUnknownForAGalleryThatIsNotAPhotoshootsFinals() throws {
        let library = library()
        let folder = root.appending(path: "Loose Gallery", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([0xFF, 0xD8, 0xFF]).write(to: folder.appending(path: "x.jpg"))
        let gallery = library.add(folder)
        XCTAssertEqual(library.unknownContent(of: gallery), Set(gallery.photos.map(\.id)))
        XCTAssertFalse(gallery.photos.isEmpty)
    }

    // MARK: Artemis sees archived photoshoots and the marks

    func testArtemisListsArchivedPhotoshootsAndListPicksGivesQualityStarsAndContentFlags() async throws {
        let library = library()
        let shoot = try photoshoot("Rooftops", in: library)
        await library.reloadPicks(of: shoot)
        try await library.mark(["IMG_0001.CR3"], .rating(4), side: .originals, in: shoot).value
        try await library.mark(["IMG_0001.CR3"], .content(.nudity, true), side: .originals, in: shoot).value
        let archived = await library.archive(shoot)
        XCTAssertNil(archived)
        let tools = ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: .init()), underSheet: { false })
        let registry = try tools.makeRegistry()
        guard case let .ok(listed) = try await XCTUnwrap(registry.tools["list_photoshoots"]).run([:]) else { return XCTFail() }
        let first = try XCTUnwrap(listed["photoshoots"]?.arrayValue?.first)
        XCTAssertEqual(first["archived"], .bool(true))
        let id = try XCTUnwrap(first["id"]?.stringValue)
        guard case let .ok(picks) = try await XCTUnwrap(registry.tools["list_picks"]).run(["photoshoot": .string(id)]) else { return XCTFail() }
        let mark = try XCTUnwrap(picks["marks"]?["IMG_0001.CR3"])
        XCTAssertEqual(mark["stars"], 4)
        XCTAssertEqual(mark["content"]?.arrayValue?.compactMap(\.stringValue), ["nudity"])
    }
}
