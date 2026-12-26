//
//  AlphaThirtyFourTests.swift
//  LightTableTests
//
//  Alpha 34: Organising first, the wider pass. Photoshoots are browsable on Home, found only from the photoshoot.json
//  records New Photoshoot made (remembered at Create, or beside a listed gallery; never by scanning a folder), with a
//  photoshoot with no gallery a normal state and a backup fact only once a destination is set up. Home's filters cross
//  personas (persona, client, tag, backup state, with or without a gallery). No word of project, catalogue, shoot,
//  session, import or draft reaches the person. Every folder is a fake one in a temporary folder; persona, client and
//  destination names are fixtures only.
//

import XCTest

@MainActor
final class AlphaThirtyFourTests: XCTestCase {
    private var root: URL!
    private var finals: URL!
    private var dump: URL!
    private var backupDrive: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha34-\(UUID().uuidString)", directoryHint: .isDirectory)
        finals = root.appending(path: "iCloud/Photography")
        dump = root.appending(path: "Photo Dump Folder")
        backupDrive = root.appending(path: "Backup Drive/Photography")
        for folder in [finals.appending(path: "Fixture Studio"), finals.appending(path: "Fixture Portfolio"), finals.appending(path: "Clients"),
                       dump.appending(path: "Clients"), backupDrive.appending(path: "Fixture Studio"), backupDrive.appending(path: "Clients")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }


    // MARK: Fixtures

    private func places(backups: Bool) -> StoragePlaces {
        let places = StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)"))
        places.finalsClientsFolder = FolderRef(finals.appending(path: "Clients"))
        places.photoDumpClientsFolder = FolderRef(dump.appending(path: "Clients"))
        if backups {
            places.addBackup(name: "Fixture Drive", root: FolderRef(backupDrive), clientsFolder: FolderRef(backupDrive.appending(path: "Clients")))
        }
        return places
    }

    private func library(backups: Bool = true) -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        for (id, folder) in [("fx-studio", "Fixture Studio"), ("fx-folio", "Fixture Portfolio")] {
            var p = registry.add(name: folder, id: id)
            p.finalsFolder = FolderRef(finals.appending(path: folder))
            p.photoDumpFolder = FolderRef(dump)
            registry.update(p)
        }
        return Library(persist: false, showDemo: false, personas: registry, places: places(backups: backups))
    }

    private let client = Client(id: "fixture-client", name: "Fixture Client")

    @discardableResult
    private func create(_ name: String, persona: String, client: Client? = nil, in library: Library) throws -> (Photoshoot, Gallery) {
        let p = try XCTUnwrap(library.personas.persona(persona))
        let plan = PhotoshootPlan.make(name: name, kind: .portfolio, persona: p, client: client, places: library.places)
        let (record, gallery) = try library.createPhotoshootWithGallery(plan)
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id }, "Create lists the photoshoot")
        return (shoot, gallery)
    }

    /// A photoshoot.json made the way Create makes it, but not through this library.
    private func madeElsewhere(_ name: String, persona: String, in library: Library) throws -> URL {
        let p = try XCTUnwrap(library.personas.persona(persona))
        let plan = PhotoshootPlan.make(name: name, kind: .client, persona: p, client: nil, places: library.places)
        _ = try PhotoshootMaker.create(plan)
        // FIN3: Create links no gallery now; a photoshoot from before FIN3 names its Finals gallery.
        XCTAssertNil(PhotoshootRecord.linkGallery(.of("Finals"), in: try XCTUnwrap(plan.finals.folder)))
        return plan.finalsFolder
    }

    // MARK: 1. Photoshoots on Home

    func testCreateListsThePhotoshootWithItsGallery() throws {
        let library = library()
        let (shoot, gallery) = try create("Rooftops", persona: "fx-studio", in: library)
        XCTAssertEqual(library.photoshoots.count, 1)
        XCTAssertEqual(library.galleries(of: shoot).map(\.id), [gallery.id])
        XCTAssertEqual(library.photoshoot(of: gallery)?.id, shoot.id)
        let summary = library.summary(of: shoot)
        XCTAssertEqual(summary.name, "Rooftops")
        XCTAssertEqual(summary.persona, "Fixture Studio", "the persona's own name, from the registry")
        XCTAssertEqual(summary.kind, "Portfolio")
        XCTAssertNil(summary.client)
        XCTAssertEqual(summary.galleries.map(\.name), ["Rooftops"])
    }

    func testAClientPhotoshootShowsItsClient() throws {
        let library = library()
        let (shoot, _) = try create("Beach Day", persona: "fx-folio", client: client, in: library)
        XCTAssertEqual(library.summary(of: shoot).client, "Fixture Client")
        XCTAssertEqual(library.summary(of: shoot).persona, "Fixture Portfolio")
    }

    func testAPhotoshootBesideAListedGalleryIsFoundAndNothingIsScanned() throws {
        let library = library()
        let listed = try madeElsewhere("Listed", persona: "fx-studio", in: library)
        _ = try madeElsewhere("Never Listed", persona: "fx-studio", in: library)
        XCTAssertTrue(library.photoshoots.isEmpty, "nothing is found by looking in folders")
        library.add(listed)
        XCTAssertEqual(library.photoshoots.map(\.record.name), ["Listed"], "only the one beside a listed gallery")
    }

    func testAPhotoJSONThatDoesNotNameTheGalleryIsNotItsPhotoshoot() throws {
        let library = library()
        let folder = finals.appending(path: "Fixture Studio/Loose")
        try fm.createDirectory(at: folder.appending(path: "Selects"), withIntermediateDirectories: true)
        let record = PhotoshootRecord(id: "x", name: "Loose", kind: .client, persona: "fx-studio", client: nil, created: .now,
                                      finalsPath: "", photoDumpPath: "", backups: [], galleries: [.init(folder: "Finals", sidecar: "Finals/gallery.json")])
        try record.write(in: folder)
        library.add(folder.appending(path: "Selects"))
        XCTAssertTrue(library.photoshoots.isEmpty)
    }

    func testAPhotoshootWithNoGalleryIsNormalAndCarriesNoWarning() throws {
        let library = library()
        let (shoot, gallery) = try create("Studio Day", persona: "fx-studio", in: library)
        library.remove(gallery)
        XCTAssertEqual(library.photoshoots.map(\.id), [shoot.id], "forgetting its gallery keeps the photoshoot")
        let summary = library.summary(of: library.photoshoots[0])
        XCTAssertTrue(summary.galleries.isEmpty)
        for line in summary.lines {
            for word in ["gallery", "galleries", "warning", "publish", "draft", "missing", "empty", "!"] {
                XCTAssertFalse(line.localizedCaseInsensitiveContains(word), "\"\(line)\" says \(word)")
            }
        }
    }

    func testTheBackupFactShowsOnlyOnceADestinationIsSetUp() throws {
        let none = library(backups: false)
        let (bare, _) = try create("No Destinations", persona: "fx-studio", in: none)
        XCTAssertNil(none.summary(of: bare).backup, "no destination set up: no backup line at all")

        let library = library()
        let (shoot, _) = try create("With Destination", persona: "fx-studio", in: library)
        XCTAssertEqual(library.summary(of: shoot).backup, "No backup copy yet")
        var record = shoot.record
        record.backups[0].state = .verified
        try record.write(in: shoot.folder)
        library.reloadPhotoshoots()
        XCTAssertEqual(library.summary(of: library.photoshoots[0]).backup, "1 backup copy: Fixture Drive")
    }

    func testAPhotoshootNamingNoKnownPersonaIsUnassigned() {
        let record = PhotoshootRecord(id: "y", name: "Orphan", kind: .press, persona: "gone", client: nil, created: .now,
                                      finalsPath: "", photoDumpPath: "", backups: [], galleries: [])
        let library = library()
        XCTAssertEqual(library.summary(of: Photoshoot(folder: root, record: record)).persona, "Unassigned")
    }

    // MARK: 2. Filters across the whole library

    private func mixedLibrary() throws -> (Library, studio: Photoshoot, folio: Photoshoot, bare: Photoshoot, loose: Gallery) {
        let library = library()
        let (studio, studioGallery) = try create("Studio Wedding", persona: "fx-studio", client: client, in: library)
        studioGallery.tags = ["Wedding"]
        let (folio, folioGallery) = try create("Folio Street", persona: "fx-folio", in: library)
        folioGallery.tags = ["Street"]
        let (bare, bareGallery) = try create("Folio Empty", persona: "fx-folio", in: library)
        library.remove(bareGallery)
        var record = folio.record
        record.backups[0].state = .verified
        try record.write(in: folio.folder)
        let looseFolder = finals.appending(path: "Fixture Studio/Loose Finals")
        try fm.createDirectory(at: looseFolder, withIntermediateDirectories: true)
        let loose = library.add(looseFolder, persona: "fx-studio")
        library.reloadPhotoshoots()
        return (library, studio, folio, bare, loose)
    }

    private func names(_ items: Library.HomeItems) -> [String] {
        items.photoshoots.map(\.record.name) + items.galleries.map(\.name)
    }

    func testHomeShowsThePersonaOnScreenUntilThePersonaFilterSaysOtherwise() throws {
        let (library, _, _, _, _) = try mixedLibrary()
        let studio = PersonaScope.persona("fx-studio")
        XCTAssertEqual(Set(names(library.home(HomeFilter(), onScreen: studio))), ["Studio Wedding", "Loose Finals"])
        XCTAssertFalse(HomeFilter().isActive)
        let all = HomeFilter(persona: .all)
        XCTAssertTrue(all.isActive)
        XCTAssertEqual(Set(names(library.home(all, onScreen: studio))),
                       ["Studio Wedding", "Folio Street", "Folio Empty", "Loose Finals"], "every persona's, from one Home")
        XCTAssertEqual(Set(names(library.home(HomeFilter(persona: .only(.persona("fx-folio"))), onScreen: studio))),
                       ["Folio Street", "Folio Empty"])
    }

    func testClientAndTagFiltersReachPhotoshootsThroughTheirGalleries() throws {
        let (library, _, _, _, _) = try mixedLibrary()
        let here = PersonaScope.persona("fx-studio")
        XCTAssertEqual(Set(names(library.home(HomeFilter(client: .client(client.id), persona: .all), onScreen: here))), ["Studio Wedding"])
        XCTAssertEqual(Set(names(library.home(HomeFilter(tags: [Tags.key("street")], persona: .all), onScreen: here))), ["Folio Street"])
        XCTAssertEqual(Set(names(library.home(HomeFilter(search: "fixture client", persona: .all), onScreen: here))), ["Studio Wedding"])
    }

    func testTheBackupFilter() throws {
        let (library, _, _, _, _) = try mixedLibrary()
        let here = PersonaScope.persona("fx-studio")
        XCTAssertEqual(Set(names(library.home(HomeFilter(persona: .all, backup: .backedUp), onScreen: here))), ["Folio Street"])
        XCTAssertEqual(Set(names(library.home(HomeFilter(persona: .all, backup: .notYet), onScreen: here))),
                       ["Studio Wedding", "Folio Empty"], "a gallery outside any photoshoot has no backup state to match")
    }

    func testWithOrWithoutAGallery() throws {
        let (library, _, _, _, _) = try mixedLibrary()
        let here = PersonaScope.persona("fx-studio")
        XCTAssertEqual(Set(names(library.home(HomeFilter(persona: .all, gallery: .without), onScreen: here))), ["Folio Empty"])
        XCTAssertEqual(Set(names(library.home(HomeFilter(persona: .all, gallery: .with), onScreen: here))),
                       ["Studio Wedding", "Folio Street", "Loose Finals"])
    }

    func testBackupFiltersAreOfferedOnlyWithADestination() throws {
        XCTAssertFalse(library(backups: false).offersBackupFilter)
        XCTAssertTrue(library().offersBackupFilter)
    }

    // MARK: 3. Words

    func testNoAvoidedWordReachesThePerson() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        // Alpha 52: the folder is the RAW Workbench now; "Photo Dump" and "working copy" are its old names, banned too.
        // 212-W1 (the user's GENERAL CHANGES p2): "import" is the shown word for ingest now, so it is no longer avoided.
        let avoided = try NSRegularExpression(pattern: #"\b(projects?|catalogues?|catalogs?|shoots?|sessions?|drafts?|unpublished|not yet published|photo dump|working cop(?:y|ies))\b"#,
                                              options: [.caseInsensitive])
        let literal = try NSRegularExpression(pattern: #""((?:[^"\\\n]|\\.)*)""#)
        let interpolation = try NSRegularExpression(pattern: #"\\\((?:[^()]|\([^()]*\))*\)"#)
        // Stored contract values, a reserved server folder name, and a web visitor's login session (another sense).
        // Alpha 45: Adobe's own name for Lightroom's file, only as "Lightroom catalog"; "catalogue" stays banned.
        let allowed: Set<String> = ["draft", "sessions", "every visitor's session", "library.import", "Lightroom catalog"]
        // Alpha 45: stored keys, never shown: photoshoot.json's `lightroom.catalog` and the hand-off's `catalog=` line.
        // Allowed only as these exact literals.
        // Alpha 48: The user's own label for the Galleries page's button, allowed as this one exact literal only
        // (`PhotoshootWords.importGallery`); "import" stays banned everywhere else.
        let exactly: Set<String> = ["catalog", #"catalog=\(catalog.precomposedStringWithCanonicalMapping)"#,
                                     #"catalogNFD=\(catalog.decomposedStringWithCanonicalMapping)"#, "Import Gallery",
                                     // S6: The user's own label for the photoshoot page's card-import button, this one exact literal only.
                                     "Import from SD/folder…",
                                     // Alpha 51: the folder the user named Catalogue (inside the photoshoot's own folder) and
                                     // its one button, as these exact literals only; "catalogue" stays banned elsewhere.
                                     "Catalogue", "Make the Catalogue Folder",
                                     // S3a: lightcraft-cli's own flag, passed in an argument list and never shown.
                                     "--import",
                                     // Presets slice: lightcraft-cli's own method name, passed in an argument list and never shown.
                                     "preset.import",
                                     // PRE1b: the engine's other method name, never shown; and the File menu labels of the
                                     // spec the user approved ("File > Import Lightroom Preset…"), these exact literals only.
                                     "profile.import", "Import Lightroom Preset…", "Import LUT Profile…"]
        var hits: [String] = []
        for folder in ["LightTable/Views", "LightTable/Model"] {
            for file in try fm.contentsOfDirectory(at: repo.appending(path: folder), includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
                let text = try String(contentsOf: file, encoding: .utf8)
                for line in text.split(separator: "\n") where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                    let line = String(line)
                    for match in literal.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                        let string = (line as NSString).substring(with: match.range(at: 1))
                        // Alpha 65: code inside an interpolation, such as `\(group.shoots.count)`, is never shown.
                        let shown = interpolation.stringByReplacingMatches(in: string, range: NSRange(string.startIndex..., in: string), withTemplate: "")
                        for word in avoided.matches(in: shown, range: NSRange(shown.startIndex..., in: shown)) {
                            let found = (shown as NSString).substring(with: word.range)
                            if exactly.contains(string) || allowed.contains(string) || allowed.contains(where: { $0.contains(found.lowercased()) && string.contains($0) }) { continue }
                            hits.append("\(file.lastPathComponent): \(string)")
                        }
                    }
                }
            }
        }
        XCTAssertEqual(hits, [])
    }
}
