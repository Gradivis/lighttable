//
//  AlphaFortyTests.swift
//  LightTableTests
//
//  Alpha 40: Add an existing photoshoot. One folder chosen by the person becomes a photoshoot: photoshoot.json is
//  written in it (and gallery.json in its Finals folder only when it is added as a gallery), nothing is moved, renamed
//  or copied, and files already there (picks.json, originals.json, previews) are read as they are. Every folder is a
//  fake one in a temporary folder.
//

import ImageIO
import UniformTypeIdentifiers
import XCTest

@MainActor
final class AlphaFortyTests: XCTestCase {
    private var root: URL!
    private var shoot: URL!
    private var originals: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha40-\(UUID().uuidString)", directoryHint: .isDirectory)
        shoot = root.appending(path: "Photography/2024 Rooftops", directoryHint: .isDirectory)
        originals = root.appending(path: "External Drive/Rooftops originals", directoryHint: .isDirectory)
        try jpeg(shoot.appending(path: "Finals/Rooftops-01.jpg"))
        try jpeg(shoot.appending(path: "Finals/Rooftops-02.jpg"))
        try jpeg(originals.appending(path: "2024-05-01/IMG_0001.JPG"))
        try jpeg(originals.appending(path: "2024-05-01/IMG_0002.JPG"))
    }

    override func tearDownWithError() throws {
        guard let root else { return }
        try? fm.removeItem(at: root)
    }

    // MARK: Fixtures

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        registry.add(name: "Fixture Studio", id: "fx-studio")
        let places = StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)"))
        return Library(persist: false, showDemo: false, personas: registry, places: places)
    }

    private func persona(_ library: Library) throws -> Persona { try XCTUnwrap(library.personas.persona("fx-studio")) }

    private func plan(_ library: Library, name: String? = nil, folder: URL? = nil, originals: URL?? = nil, finals: URL?? = nil,
                      gallery: Bool = false, client: Client? = nil) throws -> ExistingPhotoshootPlan {
        let folder = folder ?? shoot!
        return ExistingPhotoshootPlan.make(folder: folder, name: name ?? folder.lastPathComponent, kind: .portfolio, persona: try persona(library),
                                           client: client, originals: originals ?? self.originals,
                                           finals: finals ?? folder.appending(path: "Finals", directoryHint: .isDirectory), addGallery: gallery,
                                           listed: library.isListedPhotoshoot(folder))
    }

    private func jpeg(_ url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0.6, green: 0.3, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    /// Every file and folder under the test's root, with its bytes, so a test can say exactly what changed.
    private func snapshot() -> [String: Data] {
        var out: [String: Data] = [:]
        for case let path as String in fm.enumerator(atPath: root.path) ?? NSEnumerator() where !path.hasPrefix("Settings") {
            let url = root.appending(path: path)
            var isFolder: ObjCBool = false
            fm.fileExists(atPath: url.path, isDirectory: &isFolder)
            out[path] = isFolder.boolValue ? Data() : (try? Data(contentsOf: url)) ?? Data()
        }
        return out
    }

    private func json(_ url: URL) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func added(_ library: Library) throws -> Photoshoot {
        try XCTUnwrap(library.photoshoots.first { $0.folder.standardizedFileURL.path == shoot.standardizedFileURL.path })
    }

    // MARK: What it writes

    func testAddingWritesOnlyPhotoshootJsonAndRemembersTheFolder() throws {
        let library = library()
        let plan = try plan(library)
        XCTAssertNil(plan.problem)
        XCTAssertEqual(plan.writes.map(\.path), [shoot.appending(path: "photoshoot.json").path])
        let before = snapshot()

        let (record, gallery) = try library.addExistingPhotoshoot(plan)

        XCTAssertNil(gallery)
        var after = snapshot()
        XCTAssertNotNil(after.removeValue(forKey: "Photography/2024 Rooftops/photoshoot.json"))
        XCTAssertEqual(after, before, "nothing but photoshoot.json is written, moved, renamed or copied")
        let raw = try json(shoot.appending(path: "photoshoot.json"))
        XCTAssertEqual(Set(raw.keys), ["version", "id", "name", "kind", "persona", "client", "created", "finalsPath", "photoDumpPath",
                                       "backups", "galleries", "notes", "content"])
        XCTAssertEqual(raw["name"] as? String, "2024 Rooftops")
        XCTAssertEqual(raw["kind"] as? String, "portfolio")
        XCTAssertEqual(raw["persona"] as? String, "fx-studio")
        XCTAssertTrue(raw["client"] is NSNull)
        XCTAssertTrue(raw["content"] is NSNull)
        XCTAssertEqual(raw["finalsPath"] as? String, shoot.appending(path: "Finals").path)
        XCTAssertEqual(raw["photoDumpPath"] as? String, originals.path)
        XCTAssertEqual((raw["backups"] as? [Any])?.count, 0)
        XCTAssertEqual((raw["galleries"] as? [Any])?.count, 0)
        XCTAssertEqual(raw["notes"] as? String, "")
        XCTAssertEqual(try added(library).record, record, "remembered by its folder, so it is on Home")
        XCTAssertEqual(library.originalsFolder(of: try added(library))?.path, originals.path)
    }

    func testTheNameIsTheRecordsOnlyAndTheFolderKeepsItsName() throws {
        let library = library()
        _ = try library.addExistingPhotoshoot(try plan(library, name: "  Rooftops at dusk "))
        XCTAssertEqual(try json(shoot.appending(path: "photoshoot.json"))["name"] as? String, "Rooftops at dusk")
        XCTAssertTrue(fm.fileExists(atPath: shoot.path), "the folder is never renamed")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: shoot.deletingLastPathComponent().path), ["2024 Rooftops"])
    }

    func testAddAsAGalleryWritesGalleryJsonInsideFinalsOnly() throws {
        let library = library()
        let plan = try plan(library, gallery: true)
        let finals = shoot.appending(path: "Finals")
        XCTAssertEqual(plan.writes.map(\.path), [shoot.appending(path: "photoshoot.json").path, finals.appending(path: "gallery.json").path])
        XCTAssertFalse(plan.keepsGallerySidecar)
        let before = snapshot()

        let (_, gallery) = try library.addExistingPhotoshoot(plan)

        var after = snapshot()
        for written in ["Photography/2024 Rooftops/photoshoot.json", "Photography/2024 Rooftops/Finals/gallery.json"] {
            XCTAssertNotNil(after.removeValue(forKey: written), written)
        }
        XCTAssertEqual(after, before)
        XCTAssertEqual(gallery?.folder.standardizedFileURL.path, finals.standardizedFileURL.path)
        let links = try json(shoot.appending(path: "photoshoot.json"))["galleries"] as? [[String: String]]
        XCTAssertEqual(links ?? [], [["folder": "Finals", "sidecar": "Finals/gallery.json"]])
        XCTAssertEqual(library.galleries(of: try added(library)).map(\.id), [gallery!.id])
    }

    func testAGalleryJsonAlreadyInFinalsIsKeptAsItIs() throws {
        let sidecar = shoot.appending(path: "Finals/gallery.json")
        let existing = Data(#"{"name": "Rooftops, by hand", "persona": "fx-studio", "laterKey": 7, "version": 1}"#.utf8)
        try existing.write(to: sidecar)
        let library = library()
        let plan = try plan(library, gallery: true)
        XCTAssertTrue(plan.keepsGallerySidecar)
        XCTAssertEqual(plan.writes.map(\.path), [shoot.appending(path: "photoshoot.json").path], "a kept gallery.json is not written")

        _ = try library.addExistingPhotoshoot(plan)

        XCTAssertEqual(try Data(contentsOf: sidecar), existing)
    }

    // MARK: What it refuses

    func testAPhotoshootJsonThatCannotBeParsedIsRefusedNotRelisted() throws {
        try Data("not json {".utf8).write(to: shoot.appending(path: "photoshoot.json"))
        let plan = try plan(library(), gallery: true)
        XCTAssertNotNil(plan.problem)
        XCTAssertFalse(plan.relists)
    }

    /// Alpha 56: a folder that already has a photoshoot.json, not listed now, is listed again as it is (so a Forget can
    /// always be undone); nothing is written, and once listed it is refused.
    func testAFolderThatAlreadyHasAPhotoshootJsonIsListedAsItIsAndNothingIsWritten() throws {
        let record = Data(#"{"id": "theirs", "name": "Already"}"#.utf8)
        try record.write(to: shoot.appending(path: "photoshoot.json"))
        let library = library()
        let plan = try plan(library, gallery: true)
        XCTAssertNil(plan.problem)
        XCTAssertTrue(plan.relists)
        XCTAssertEqual(plan.writes, [])
        let before = snapshot()
        _ = try library.addExistingPhotoshoot(plan)
        XCTAssertEqual(snapshot(), before)
        XCTAssertEqual(library.photoshoots.map(\.record.id), ["theirs"])
        let again = try self.plan(library, gallery: true)
        XCTAssertNotNil(again.problem)
        XCTAssertEqual(again.writes, [])
        for word in ["!", "error", "warning", "draft", "import"] {
            XCTAssertFalse(again.problem!.localizedCaseInsensitiveContains(word), "\(word) in \(again.problem!)")
        }
    }

    func testNamesAFolderCantTakeAreRefusedByAlpha39sRules() throws {
        let library = library()
        for name in ["", "   ", "Roof/tops", "Roof:tops", ".Rooftops", "Roof\u{7}tops"] {
            let plan = try plan(library, name: name, gallery: true)
            XCTAssertNotNil(plan.problem, name)
            XCTAssertEqual(plan.writes, [], name)
            XCTAssertThrowsError(try library.addExistingPhotoshoot(plan), name)
        }
        XCTAssertFalse(fm.fileExists(atPath: shoot.appending(path: "photoshoot.json").path))
    }

    func testOriginalsOrFinalsThatAreNotThereAreRefused() throws {
        let library = library()
        let gone = root.appending(path: "Unplugged Drive/Originals", directoryHint: .isDirectory)
        XCTAssertNotNil(try plan(library, originals: .some(gone)).problem)
        XCTAssertNotNil(try plan(library, finals: .some(shoot.appending(path: "Exports", directoryHint: .isDirectory))).problem)
        XCTAssertNotNil(try plan(library, folder: root.appending(path: "Not There", directoryHint: .isDirectory)).problem)
        XCTAssertFalse(fm.fileExists(atPath: shoot.appending(path: "photoshoot.json").path))
    }

    func testFinalsOutsideTheFolderOrOverlappingTheOriginalsIsRefused() throws {
        let library = library()
        let elsewhere = root.appending(path: "Elsewhere/Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        XCTAssertNotNil(try plan(library, finals: .some(elsewhere)).problem, "Finals must be the folder or inside it")
        XCTAssertNotNil(try plan(library, originals: .some(shoot)).problem, "Originals holding Finals would offer finals for deletion")
        XCTAssertNotNil(try plan(library, originals: .some(shoot.appending(path: "Finals", directoryHint: .isDirectory))).problem)
    }

    // MARK: What it allows

    func testNoOriginalsAndNoFinalsIsAPhotoshootToo() throws {
        let library = library()
        let plan = try plan(library, originals: .some(nil), finals: .some(nil), gallery: true)
        XCTAssertNil(plan.problem)
        XCTAssertEqual(plan.writes.map(\.lastPathComponent), ["photoshoot.json"], "no Finals, so no gallery")
        _ = try library.addExistingPhotoshoot(plan)
        let raw = try json(shoot.appending(path: "photoshoot.json"))
        XCTAssertEqual(raw["finalsPath"] as? String, "")
        XCTAssertEqual(raw["photoDumpPath"] as? String, "")
        XCTAssertEqual(PhotoshootSide.finals.listing(of: try added(library).record), .notRecorded)
    }

    func testFinalsMayBeTheFolderItselfOrASubfolderNotNamedFinals() throws {
        let exports = shoot.appending(path: "Lightroom/Exports", directoryHint: .isDirectory)
        try jpeg(exports.appending(path: "Rooftops-final.jpg"))
        let library = library()
        _ = try library.addExistingPhotoshoot(try plan(library, finals: .some(exports), gallery: true))
        let shootNow = try added(library)
        XCTAssertEqual(shootNow.record.finalsPath, exports.path)
        XCTAssertEqual(shootNow.record.galleries, [.init(folder: "Lightroom/Exports", sidecar: "Lightroom/Exports/gallery.json")])
        guard case let .files(_, files) = PhotoshootSide.finals.listing(of: shootNow.record) else { return XCTFail("the recorded Finals is read") }
        XCTAssertEqual(files.map(\.lastPathComponent), ["Rooftops-final.jpg"])

        let other = root.appending(path: "Photography/Loose", directoryHint: .isDirectory)
        try jpeg(other.appending(path: "Loose-01.jpg"))
        let itself = try ExistingPhotoshootPlan.make(folder: other, name: "Loose", kind: .client, persona: persona(library), client: nil,
                                                     originals: nil, finals: other, addGallery: true)
        XCTAssertNil(itself.problem)
        _ = try library.addExistingPhotoshoot(itself)
        let loose = try XCTUnwrap(library.photoshoots.first { $0.record.name == "Loose" })
        XCTAssertEqual(loose.record.galleries, [.init(folder: ".", sidecar: "gallery.json")])
        XCTAssertEqual(library.galleries(of: loose).count, 1)
    }

    func testPicksAndOriginalsAlreadyThereAreReadAndKeptWhateverTheirId() async throws {
        let picks = shoot.appending(path: "picks.json")
        let seeded = Data("""
        {"flags": {"deletion": {"files": {"2024-05-01/IMG_0002.JPG": {"flagged": "2024-05-02T10:00:00Z"}}}},
         "laterKey": true, "photoshoot": "someone-elses-id",
         "stages": {"editing": {"files": {"2024-05-01/IMG_0001.JPG": {"selected": "2024-05-02T09:00:00Z"}}}}, "version": 1}
        """.utf8)
        try seeded.write(to: picks)
        let index = Data(#"{"originals": {}, "photoshoot": "another-id", "version": 1}"#.utf8)
        try index.write(to: shoot.appending(path: "originals.json"))
        let library = library()

        let (record, _) = try library.addExistingPhotoshoot(try plan(library))

        XCTAssertNotEqual(record.id, "someone-elses-id", "a fresh id; the files keep theirs until their next write")
        XCTAssertEqual(try Data(contentsOf: picks), seeded, "adding reads picks.json, never writes it")
        XCTAssertEqual(try Data(contentsOf: shoot.appending(path: "originals.json")), index)
        let shootNow = try added(library)
        // Alpha 53: picks are read off the main thread, as the photoshoot's screen does on opening.
        await library.reloadPicks(of: shootNow)
        XCTAssertEqual(library.picks(.editing, of: shootNow), ["2024-05-01/IMG_0001.JPG"])
        XCTAssertEqual(library.flags(of: shootNow), ["2024-05-01/IMG_0002.JPG"])
        let plan = await library.batchDeletePlan()
        XCTAssertEqual(plan.flatMap(\.items).map(\.original.path), [originals.appending(path: "2024-05-01/IMG_0002.JPG").path],
                       "Batch delete sees the recorded Originals folder only")

        try await library.setPicked(["2024-05-01/IMG_0002.JPG"], true, stage: .editing, in: shootNow)
        let raw = try json(picks)
        XCTAssertEqual(raw["photoshoot"] as? String, record.id, "the first pick writes the record's id")
        XCTAssertEqual(raw["laterKey"] as? Bool, true)
        XCTAssertEqual(library.picks(.editing, of: shootNow), ["2024-05-01/IMG_0001.JPG", "2024-05-01/IMG_0002.JPG"])
    }

    // MARK: Navigation

    func testTheButtonAndItsSheetAreMapped() {
        // Alpha 48: the form is New Photoshoot's "Use an existing folder", no longer a button and sheet of its own.
        let sheet = NavigationMap.edges(from: .newPhotoshoot)
        XCTAssertEqual(NavigationMap.edges(from: .home).first { $0.input == .newPhotoshootButton }?.outcome, .to(.newPhotoshoot))
        XCTAssertEqual(sheet.first { $0.input == .existingFolderChoice }?.outcome, .stays)
        XCTAssertEqual(sheet.first { $0.input == .chooseExistingFolderButton }?.outcome, .stays)
        XCTAssertEqual(sheet.first { $0.input == .cancelButton }?.outcome, .to(.home))
    }
}
