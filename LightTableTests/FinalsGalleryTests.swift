//
//  FinalsGalleryTests.swift
//  LightTableTests
//
//  FIN3: New Photoshoot makes no gallery and writes no link; Send
//  finals to gallery makes one from the whole Finals folder and links it, or opens the linked one; the confirm text.
//  Every folder is a fake one in a temporary folder; persona names are fixtures only.
//

import XCTest

extension Library {
    /// For tests written before FIN3 that need the gallery New Photoshoot used to make: Create, then Send finals to
    /// gallery, returning the record as photoshoot.json now has it.
    func createPhotoshootWithGallery(_ plan: PhotoshootPlan, shootDay: String? = nil) throws -> (PhotoshootRecord, Gallery) {
        let record = try createPhotoshoot(plan, shootDay: shootDay)
        guard let folder = plan.finals.folder, let shoot = photoshoot(folder.standardizedFileURL) else {
            throw PhotoshootMaker.Failure(message: "The new photoshoot is not listed.")
        }
        let gallery = try sendFinalsToGallery(shoot, client: plan.client)
        return (photoshoot(shoot.id)?.record ?? record, gallery)
    }
}

@MainActor
final class FinalsGalleryTests: XCTestCase {
    private var root: URL!
    private var finals: URL!
    private var dump: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableFIN3-\(UUID().uuidString)", directoryHint: .isDirectory)
        finals = root.appending(path: "iCloud/Photography")
        dump = root.appending(path: "Photo Dump Folder")
        for folder in [finals.appending(path: "Fixture Studio"), dump!] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(finals.appending(path: "Fixture Studio"))
        p.photoDumpFolder = FolderRef(dump)
        registry.update(p)
        let places = StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)"))
        return Library(persist: false, showDemo: false, personas: registry, places: places)
    }

    private func create(_ name: String, in library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let record = try library.createPhotoshoot(PhotoshootPlan.make(name: name, kind: .portfolio, persona: p, client: nil, places: library.places))
        return try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
    }

    private func recordOnDisk(_ shoot: Photoshoot) -> PhotoshootRecord? {
        PhotoshootRecord.read(shoot.folder.appending(path: PhotoshootRecord.fileName))
    }

    private func addFinal(_ name: String, to shoot: Photoshoot) throws {
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: URL(fileURLWithPath: shoot.record.finalsPath).appending(path: name))
    }

    // MARK: Creation makes no gallery

    func testCreateMakesNoGalleryAndWritesNoLink() throws {
        let library = library()
        let shoot = try create("Rooftops", in: library)
        XCTAssertTrue(library.galleries.isEmpty)
        XCTAssertEqual(shoot.record.galleries, [])
        XCTAssertEqual(recordOnDisk(shoot)?.galleries, [])
        XCTAssertFalse(fm.fileExists(atPath: URL(fileURLWithPath: shoot.record.finalsPath).appending(path: Gallery.sidecarName).path))
        XCTAssertTrue(library.galleries(of: shoot).isEmpty, "so the header shows no Open Linked Gallery")
        let json = try XCTUnwrap(JSONFile.read(shoot.folder.appending(path: PhotoshootRecord.fileName)))
        XCTAssertEqual((json["galleries"] as? [Any])?.count, 0)
    }

    // MARK: Send finals to gallery

    func testSendMakesAndLinksOneGalleryOfTheWholeFinalsFolder() throws {
        let library = library()
        let shoot = try create("Rooftops", in: library)
        try addFinal("Rooftops-1.jpg", to: shoot)
        try addFinal("Rooftops-2.jpg", to: shoot)
        let finalsFolder = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        let before = try fm.contentsOfDirectory(atPath: finalsFolder.path).sorted()

        let gallery = try library.sendFinalsToGallery(shoot)
        XCTAssertEqual(gallery.folder.standardizedFileURL, finalsFolder.standardizedFileURL, "the whole Finals folder")
        XCTAssertEqual(library.galleries, [gallery])
        XCTAssertEqual(recordOnDisk(shoot)?.galleries, [PhotoshootRecord.GalleryLink(folder: "Finals", sidecar: "Finals/gallery.json")])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finalsFolder.path).sorted(), (before + [Gallery.sidecarName]).sorted(),
                       "nothing copied or moved: only gallery.json added")
        let sidecar = try XCTUnwrap(JSONFile.read(gallery.sidecarURL))
        XCTAssertEqual(sidecar["name"] as? String, "Rooftops")
        XCTAssertEqual(sidecar["persona"] as? String, "fx-studio")
        XCTAssertEqual(sidecar["type"] as? String, "portfolio")
        let listed = try XCTUnwrap(library.photoshoot(shoot.id))
        XCTAssertEqual(library.galleries(of: listed), [gallery], "linked: Open Linked Gallery now shows")

        // Again: the linked one comes back, and nothing more is written.
        let record = try Data(contentsOf: shoot.folder.appending(path: PhotoshootRecord.fileName))
        XCTAssertIdentical(try library.sendFinalsToGallery(listed), gallery)
        XCTAssertEqual(library.galleries.count, 1)
        XCTAssertEqual(try Data(contentsOf: shoot.folder.appending(path: PhotoshootRecord.fileName)), record)
    }

    func testSendKeepsEveryOtherKeyAndGalleryEntry() throws {
        let library = library()
        let shoot = try create("Rooftops", in: library)
        let url = shoot.folder.appending(path: PhotoshootRecord.fileName)
        try JSONFile.write(url, version: PhotoshootRecord.currentVersion) { old in
            var out = old
            out["handAdded"] = "kept"
            out["galleries"] = [["folder": "Selects", "sidecar": "Selects/gallery.json", "extra": 1]]
            return out
        }
        XCTAssertNil(PhotoshootRecord.linkGallery(.of("Finals"), in: shoot.folder))
        let json = try XCTUnwrap(JSONFile.read(url))
        XCTAssertEqual(json["handAdded"] as? String, "kept")
        let entries = try XCTUnwrap(json["galleries"] as? [[String: Any]])
        XCTAssertEqual(entries.compactMap { $0["folder"] as? String }, ["Selects", "Finals"])
        XCTAssertEqual(entries.first?["extra"] as? Int, 1)
        XCTAssertNil(PhotoshootRecord.linkGallery(.of("Finals"), in: shoot.folder))
        XCTAssertEqual((try XCTUnwrap(JSONFile.read(url))["galleries"] as? [Any])?.count, 2, "never added twice")
    }

    func testGalleryLinkPaths() {
        let shoot = URL(fileURLWithPath: "/x/Rooftops", isDirectory: true)
        XCTAssertEqual(PhotoshootRecord.GalleryLink.relative(shoot.appending(path: "Finals"), in: shoot), "Finals")
        XCTAssertEqual(PhotoshootRecord.GalleryLink.relative(shoot, in: shoot), ".")
        XCTAssertNil(PhotoshootRecord.GalleryLink.relative(URL(fileURLWithPath: "/y/Finals"), in: shoot))
        XCTAssertEqual(PhotoshootRecord.GalleryLink.of("."), .init(folder: ".", sidecar: "gallery.json"))
        XCTAssertEqual(PhotoshootRecord.GalleryLink.of("Lightroom/Exports"), .init(folder: "Lightroom/Exports", sidecar: "Lightroom/Exports/gallery.json"))
    }

    // MARK: The confirm text

    func testConfirmTextForANewGallery() throws {
        let library = library()
        let shoot = try create("Rooftops", in: library)
        let plan = library.finalsGalleryPlan(shoot, finals: 12)
        XCTAssertTrue(plan.makesGallery)
        XCTAssertEqual(plan.title, "Send finals to a new gallery?")
        XCTAssertEqual(plan.confirm, "Make Gallery")
        XCTAssertTrue(plan.message.contains("\u{201C}Rooftops\u{201D}"))
        XCTAssertTrue(plan.message.contains("12 finals"))
        XCTAssertTrue(plan.message.contains("whole Finals folder"))
        XCTAssertNil(plan.refusal(isDemo: false))
        XCTAssertTrue(library.galleries.isEmpty, "working out the plan writes nothing")
        XCTAssertEqual(recordOnDisk(shoot)?.galleries, [])
    }

    func testConfirmTextForTheLinkedGallery() throws {
        let library = library()
        let shoot = try create("Rooftops", in: library)
        _ = try library.sendFinalsToGallery(shoot)
        let plan = library.finalsGalleryPlan(try XCTUnwrap(library.photoshoot(shoot.id)), finals: 1)
        XCTAssertFalse(plan.makesGallery)
        XCTAssertEqual(plan.linked, "Rooftops")
        XCTAssertEqual(plan.title, "Open the linked gallery?")
        XCTAssertEqual(plan.confirm, "Open Gallery")
        XCTAssertTrue(plan.message.contains("1 final now"))
        XCTAssertTrue(plan.message.contains("Nothing is written"))
    }

    func testDimmedWithItsReason() {
        XCTAssertEqual(FinalsGalleryPlan(photoshoot: "A", finals: 0, linked: nil).refusal(isDemo: false), FinalsGalleryPlan.noFinals)
        XCTAssertEqual(FinalsGalleryPlan(photoshoot: "A", finals: 3, linked: nil).refusal(isDemo: true), FinalsGalleryPlan.demo)
    }

    func testVisibleWordsAvoidTheBannedOnes() {
        let plans = [FinalsGalleryPlan(photoshoot: "A", finals: 2, linked: nil), FinalsGalleryPlan(photoshoot: "A", finals: 2, linked: "B")]
        let words = plans.flatMap { [$0.title, $0.confirm, $0.message] }
            + [FinalsGalleryPlan.button, FinalsGalleryPlan.help, FinalsGalleryPlan.noFinals, FinalsGalleryPlan.demo,
               FinalsGalleryPlan.noFolder, FinalsGalleryPlan.outside]
        for text in words {
            let lower = text.lowercased()
            let tokens = lower.split { !$0.isLetter }
            XCTAssertFalse(tokens.contains("shoot"), text)
            XCTAssertFalse(tokens.contains("import"), text)
            XCTAssertFalse(lower.contains("working copy"), text)
            XCTAssertFalse(text.contains("\u{2014}"), text)
        }
    }
}
