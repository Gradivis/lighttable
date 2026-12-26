//
//  AlphaThirtyFiveTests.swift
//  LightTableTests
//
//  Alpha 35: a persona opens on its photoshoots, with Galleries as a switch beside them (every gallery, sorted and
//  filtered, its persona shown under All personas); a photoshoot's own screen with the originals in the one folder its
//  photoshoot.json records; and the first stage of picks, "Selected for editing", kept in picks.json beside
//  photoshoot.json, keyed by file name, with room for a later finals stage. Every folder is a fake one in a temporary
//  folder; persona and client names are fixtures only.
//

import XCTest

@MainActor
final class AlphaThirtyFiveTests: XCTestCase {
    private var root: URL!
    private var finals: URL!
    private var dump: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha35-\(UUID().uuidString)", directoryHint: .isDirectory)
        finals = root.appending(path: "iCloud/Photography")
        dump = root.appending(path: "Photo Dump Folder")
        for folder in [finals.appending(path: "Fixture Studio"), finals.appending(path: "Fixture Portfolio"), finals.appending(path: "Clients"),
                       dump.appending(path: "Clients")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws {
        if let root { try? fm.removeItem(at: root) }
    }

    // MARK: Fixtures

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        for (id, folder) in [("fx-studio", "Fixture Studio"), ("fx-folio", "Fixture Portfolio")] {
            var p = registry.add(name: folder, id: id)
            p.finalsFolder = FolderRef(finals.appending(path: folder))
            p.photoDumpFolder = FolderRef(dump)
            registry.update(p)
        }
        let places = StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)"))
        places.finalsClientsFolder = FolderRef(finals.appending(path: "Clients"))
        places.photoDumpClientsFolder = FolderRef(dump.appending(path: "Clients"))
        return Library(persist: false, showDemo: false, personas: registry, places: places)
    }

    private func create(_ name: String, persona: String = "fx-studio", client: Client? = nil, in library: Library) throws -> (Photoshoot, Gallery) {
        let p = try XCTUnwrap(library.personas.persona(persona))
        let plan = PhotoshootPlan.make(name: name, kind: .portfolio, persona: p, client: client, places: library.places)
        let (record, gallery) = try library.createPhotoshootWithGallery(plan)
        return (try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id }), gallery)
    }

    private func write(_ names: [String], in folder: URL) throws {
        for name in names {
            let url = folder.appending(path: name)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: url)
        }
    }

    /// Every file under `folder` with its size and modification time, to show nothing was changed.
    private func snapshot(_ folder: URL) -> [String: [String]] {
        var out: [String: [String]] = [:]
        for case let url as URL in fm.enumerator(at: folder, includingPropertiesForKeys: nil)! {
            let a = (try? fm.attributesOfItem(atPath: url.path)) ?? [:]
            out[url.path] = ["\(a[.size] ?? "")", "\(a[.modificationDate] ?? "")"]
        }
        return out
    }

    // MARK: 1. Photoshoots first, Galleries a switch

    func testAPersonaOpensOnItsPhotoshootsAndGalleriesIsASwitchBesideThem() {
        let nav = Navigator(start: .personas)
        nav.choose(.persona("fx-studio"))
        XCTAssertEqual(nav.current, .home, "choosing a persona opens its photoshoots")
        XCTAssertTrue(Screen.home.isHome && Screen.galleries.isHome, "both are the persona's Home")
        typealias Map = NavigationMap
        func outcome(_ place: Map.Place, _ input: Map.Input) -> Map.Outcome? { Map.edges(from: place).first { $0.input == input }?.outcome }
        // Alpha 48: the switch became the sidebar's own Galleries item, beside Photoshoots.
        XCTAssertEqual(outcome(.home, .galleriesItem), .to(.galleries))
        XCTAssertEqual(outcome(.galleries, .photoshootsItem), .to(.home))
        XCTAssertEqual(outcome(.home, .photoshootCard), .to(.photoshoot))
        XCTAssertNil(outcome(.home, .galleryCard), "gallery cards are under Galleries now")
        XCTAssertEqual(outcome(.galleries, .galleryCard), .to(.photos))
        XCTAssertEqual(outcome(.photos, .breadcrumb), .to(.galleries), "a gallery's breadcrumb, Galleries, goes to Galleries")
        XCTAssertEqual(outcome(.photoshoot, .photoshootHeaderGallery), .to(.photos))
        XCTAssertEqual(outcome(.photoshoot, .pickKey), .stays)
        XCTAssertEqual(outcome(.galleries, .find), .to(.gallerySearch), "searching under Galleries stays on Galleries")
        XCTAssertEqual(outcome(.gallerySearch, .escape), .to(.galleries))
    }

    func testGalleriesListsEveryGalleryWhetherOrNotItHasAPhotoshoot() throws {
        let library = library()
        let (_, inShoot) = try create("Rooftops", in: library)
        let loose = finals.appending(path: "Fixture Studio/Loose Finals")
        try write(["A.jpg"], in: loose)
        let plain = library.add(loose, persona: "fx-studio")
        let shown = library.home(HomeFilter(), onScreen: .persona("fx-studio")).galleries.map(\.id)
        XCTAssertEqual(Set(shown), [inShoot.id, plain.id])
    }

    func testGalleriesSortByNameDateClientAndPhotoCount() throws {
        let library = library()
        var made: [Gallery] = []
        for (name, photos, client) in [("Bravo", 1, "Zed"), ("alpha", 3, nil), ("Charlie", 2, "Ann")] as [(String, Int, String?)] {
            let folder = finals.appending(path: "Fixture Studio/\(name)")
            try write((0..<photos).map { "P\($0).jpg" }, in: folder)
            let g = library.add(folder, persona: "fx-studio")
            g.client = client.map { Client(name: $0) }
            g.save()
            made.append(g)
        }
        // Written as the sidecar holds it, oldest first: Bravo, then alpha, then Charlie.
        for (at, g) in made.enumerated() {
            try JSONFile.write(g.sidecarURL, versionKey: "contract_version", version: Gallery.contractVersion) { var j = $0; j["created"] = "2026-0\(at + 1)-01T10:00:00Z"; return j }
        }
        let read = made.map { Gallery(folder: $0.folder) }
        func names(_ sort: GallerySort) -> [String] { sort.sorted(read).map(\.name) }
        XCTAssertEqual(names(.name), ["alpha", "Bravo", "Charlie"], "A to Z, ignoring case")
        XCTAssertEqual(names(.date), ["Charlie", "alpha", "Bravo"], "newest first")
        XCTAssertEqual(names(.client), ["Charlie", "Bravo", "alpha"], "by client, A to Z, those with none last")
        XCTAssertEqual(names(.photos), ["alpha", "Charlie", "Bravo"], "most photos first")
        XCTAssertEqual(GallerySort.allCases.map(\.label), ["Name", "Date", "Client", "Photo count"])
    }

    func testGalleryCardsShowTheirPersonaOnlyUnderAllPersonas() throws {
        let library = library()
        let folder = finals.appending(path: "Fixture Portfolio/Street")
        try write(["A.jpg"], in: folder)
        let g = library.add(folder, persona: "fx-folio")
        XCTAssertFalse(HomeFilter().showsPersonaOnCards)
        XCTAssertFalse(HomeFilter(persona: .only(.persona("fx-folio"))).showsPersonaOnCards)
        XCTAssertTrue(HomeFilter(persona: .all).showsPersonaOnCards)
        XCTAssertEqual(library.personaName(of: g), "Fixture Portfolio")
    }

    // MARK: 2. The photoshoot's own screen

    func testTheOriginalsAreTheImageFilesInTheOneRecordedFolderOnly() throws {
        let library = library()
        let (shoot, _) = try create("Studio Day", in: library)
        let originals = try XCTUnwrap(library.originalsFolder(of: shoot))
        XCTAssertEqual(originals.standardizedFileURL.path, URL(fileURLWithPath: shoot.record.photoDumpPath).standardizedFileURL.path,
                       "the working copy's folder New Photoshoot made and recorded")
        try write(["IMG_0002.CR3", "IMG_0001.CR3", "IMG_0010.jpg", "notes.txt", "clip.mov", ".hidden.jpg", "2026-11-15/IMG_0003.CR3"], in: originals)
        try write(["IMG_9999.jpg"], in: originals.deletingLastPathComponent())
        guard case let .files(folder, files) = Originals.list(shoot.record.photoDumpPath) else { return XCTFail("listed") }
        XCTAssertEqual(folder.standardizedFileURL, originals.standardizedFileURL)
        // Alpha 36: and the date folders one level down, sorted by their path in the folder.
        XCTAssertEqual(files.map { Originals.key($0, in: folder) }, ["2026-11-15/IMG_0003.CR3", "IMG_0001.CR3", "IMG_0002.CR3", "IMG_0010.jpg"],
                       "images in that folder and one level down, as Finder sorts them; no sibling, video, text or hidden file")
    }

    func testAnEmptyOrMissingOriginalsFolderIsSaidNeutrally() throws {
        let library = library()
        let (shoot, _) = try create("Quiet", in: library)
        XCTAssertEqual(Originals.list(shoot.record.photoDumpPath), .empty(URL(fileURLWithPath: shoot.record.photoDumpPath)))
        XCTAssertEqual(Originals.list(""), .notRecorded)
        let gone = root.appending(path: "Offline/Nowhere").path
        XCTAssertEqual(Originals.list(gone), .unreachable(URL(fileURLWithPath: gone)))
        for listing in [Originals.list(shoot.record.photoDumpPath), .notRecorded, Originals.list(gone)] {
            let text = listing.message ?? ""
            XCTAssertFalse(text.isEmpty)
            for word in ["!", "warning", "error", "missing", "publish", "draft"] {
                XCTAssertFalse(text.localizedCaseInsensitiveContains(word), "\"\(text)\" says \(word)")
            }
        }
    }

    func testAPhotoshootIsFoundByItsIDForItsScreen() throws {
        let library = library()
        let (shoot, gallery) = try create("Beach", in: library)
        XCTAssertEqual(library.photoshoot(shoot.id)?.record.id, shoot.record.id)
        XCTAssertEqual(library.galleries(of: shoot).map(\.id), [gallery.id], "the screen lists its galleries")
        XCTAssertEqual(Motion.depth(.photoshoot(shoot.id)), 2)
    }

    // MARK: 3. Picks, stage 1: selected for editing

    func testPicksAreKeptInPicksJSONBesideThePhotoshootKeyedByFileName() async throws {
        let library = library()
        let (shoot, gallery) = try create("Rooftops", in: library)
        let originals = try XCTUnwrap(library.originalsFolder(of: shoot))
        try write(["IMG_0001.CR3", "IMG_0002.CR3", "IMG_0003.CR3"], in: originals)
        let sidecarBefore = try Data(contentsOf: gallery.sidecarURL)
        let recordBefore = try Data(contentsOf: shoot.folder.appending(path: PhotoshootRecord.fileName))
        let filesBefore = snapshot(originals)

        try await library.setPicked(["IMG_0001.CR3", "IMG_0003.CR3"], true, stage: .editing, in: shoot)
        XCTAssertEqual(library.picks(.editing, of: shoot), ["IMG_0001.CR3", "IMG_0003.CR3"])

        let url = shoot.folder.appending(path: PhotoshootPicks.fileName)
        XCTAssertEqual(url.lastPathComponent, "picks.json")
        let json = try XCTUnwrap(JSONFile.read(url))
        XCTAssertEqual(json["version"] as? Int, 1)
        XCTAssertEqual(json["photoshoot"] as? String, shoot.record.id)
        let stage = try XCTUnwrap((json["stages"] as? [String: Any])?["editing"] as? [String: Any], "a stage key, so finals can sit beside it")
        XCTAssertEqual(stage["label"] as? String, "Selected for editing")
        XCTAssertEqual(stage["folder"] as? String, originals.path)
        let files = try XCTUnwrap(stage["files"] as? [String: Any])
        XCTAssertEqual(Set(files.keys), ["IMG_0001.CR3", "IMG_0003.CR3"])
        XCTAssertNotNil((files["IMG_0001.CR3"] as? [String: Any])?["selected"] as? String, "when it was selected, ISO 8601")
        XCTAssertTrue(String(decoding: try Data(contentsOf: url), as: UTF8.self).contains("\n  "), "pretty-printed, readable by hand")

        try await library.setPicked(["IMG_0001.CR3"], false, stage: .editing, in: shoot)
        XCTAssertEqual(library.picks(.editing, of: shoot), ["IMG_0003.CR3"])
        XCTAssertEqual(PhotoshootPicks.read(in: shoot.folder).names(.editing), ["IMG_0003.CR3"], "read back from the file")

        XCTAssertEqual(try Data(contentsOf: gallery.sidecarURL), sidecarBefore, "gallery.json is not touched")
        XCTAssertEqual(try Data(contentsOf: shoot.folder.appending(path: PhotoshootRecord.fileName)), recordBefore, "photoshoot.json is not touched")
        XCTAssertEqual(snapshot(originals), filesBefore, "no original is copied, moved, renamed or changed")
    }

    func testAPickRewriteKeepsAnotherStageAndKeysItDoesNotKnow() async throws {
        let library = library()
        let (shoot, _) = try create("Later", in: library)
        let url = shoot.folder.appending(path: PhotoshootPicks.fileName)
        try JSONFile.write(url, version: PhotoshootPicks.version) { _ in
            ["version": 1, "byHand": "kept",
             "stages": ["finals": ["files": ["IMG_0001.jpg": ["selected": "2026-11-15T10:00:00Z"]]]]]
        }
        try await library.setPicked(["IMG_0001.CR3"], true, stage: .editing, in: shoot)
        let json = try XCTUnwrap(JSONFile.read(url))
        XCTAssertEqual(json["byHand"] as? String, "kept")
        let stages = try XCTUnwrap(json["stages"] as? [String: Any])
        XCTAssertNotNil(stages["finals"], "a later stage is left exactly as it is")
        XCTAssertEqual(PhotoshootPicks.read(in: shoot.folder).names(.editing), ["IMG_0001.CR3"])
    }

    func testSelectingAgainKeepsTheFirstTimeAndUnpickingSomethingNotPickedIsNothing() async throws {
        let library = library()
        let (shoot, _) = try create("Twice", in: library)
        try await library.setPicked(["A.CR3"], true, stage: .editing, in: shoot, now: Date(timeIntervalSince1970: 0))
        try await library.setPicked(["A.CR3"], true, stage: .editing, in: shoot, now: Date(timeIntervalSince1970: 86_400))
        XCTAssertEqual(PhotoshootPicks.read(in: shoot.folder).stages[.editing]?["A.CR3"], Date(timeIntervalSince1970: 0))
        try await library.setPicked(["B.CR3"], false, stage: .editing, in: shoot)
        XCTAssertEqual(library.picks(.editing, of: shoot), ["A.CR3"])
    }

    func testTheCountAndThePickedFilter() {
        let files = ["A.CR3", "B.CR3", "C.CR3"].map { URL(fileURLWithPath: "/fixture/\($0)") }
        let picks: Set<String> = ["B.CR3", "Gone.CR3"]
        let folder = URL(fileURLWithPath: "/fixture")
        XCTAssertEqual(OriginalsFilter.all.apply(files, in: folder, picks: picks).map(\.lastPathComponent), ["A.CR3", "B.CR3", "C.CR3"])
        XCTAssertEqual(OriginalsFilter.picked.apply(files, in: folder, picks: picks).map(\.lastPathComponent), ["B.CR3"])
        // Alpha 36: a pick whose file has gone is not counted, and is said to be missing.
        XCTAssertEqual(OriginalsFilter.count(files, in: folder, picks: picks), "1 of 3 selected for editing · 1 missing")
    }

    func testAnExamplePhotoshootsPicksStayInMemory() async throws {
        let library = library()
        let demo = Photoshoot(folder: root.appending(path: "Example"), record: PhotoshootRecord(
            id: "example", name: "Example", kind: .client, persona: "", client: nil, created: .now, finalsPath: "", photoDumpPath: "",
            backups: [], galleries: []), isDemo: true)
        try await library.setPicked(["A.jpg"], true, stage: .editing, in: demo)
        XCTAssertEqual(library.picks(.editing, of: demo), ["A.jpg"])
        XCTAssertFalse(fm.fileExists(atPath: demo.folder.appending(path: PhotoshootPicks.fileName).path), "never written")
    }

    // MARK: Artemis, read only

    func testArtemisListsPhotoshootsAndTheirPicks() async throws {
        let library = library()
        let (shoot, _) = try create("Rooftops", in: library)
        try write(["IMG_0001.CR3", "IMG_0002.CR3"], in: try XCTUnwrap(library.originalsFolder(of: shoot)))
        try await library.setPicked(["IMG_0002.CR3"], true, stage: .editing, in: shoot)
        let tools = ArtemisTools(library: library, navigator: Navigator(start: .home, scope: .persona("fx-studio")),
                                 switches: ArtemisSwitches(values: ArtemisSwitches.Values()))
        let registry = try tools.makeRegistry()
        XCTAssertTrue(ArtemisTools.readTools.contains("list_photoshoots") && ArtemisTools.readTools.contains("list_picks"))
        guard case let .ok(listed) = try await XCTUnwrap(registry.tools["list_photoshoots"]).run([:]) else { return XCTFail() }
        let first = try XCTUnwrap(listed["photoshoots"]?.arrayValue?.first)
        XCTAssertEqual(first["name"], "Rooftops")
        let id = try XCTUnwrap(first["id"]?.stringValue)
        XCTAssertFalse(id.contains("/"), "an id, not a path")
        guard case let .ok(picks) = try await XCTUnwrap(registry.tools["list_picks"]).run(["photoshoot": .string(id)]) else { return XCTFail() }
        XCTAssertEqual(picks["stage"], "editing")
        XCTAssertEqual(picks["files"]?.arrayValue?.compactMap(\.stringValue), ["IMG_0002.CR3"])
        XCTAssertEqual(picks["originals"], 2)
    }
}
