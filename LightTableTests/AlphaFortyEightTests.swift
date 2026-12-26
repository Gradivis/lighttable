//
//  AlphaFortyEightTests.swift
//  LightTableTests
//
//  Alpha 48: the UI rework. Photoshoot cards with a featured image drawn from previews only,
//  Galleries as its own destination in the sidebar, New Photoshoot's words and its "Use an existing folder" choice,
//  Delete on the checked originals, and the photoshoot's settings panel. Every photoshoot, card and file is a fake one
//  in a temporary folder; no test reaches the real Trash.
//

import ImageIO
import UniformTypeIdentifiers
import XCTest

@MainActor
final class AlphaFortyEightTests: XCTestCase {
    typealias Map = NavigationMap
    private var root: URL!
    private var finals: URL!
    private var dump: URL!
    private var trashFolder: URL!
    private let fm = FileManager.default
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha48-\(UUID().uuidString)", directoryHint: .isDirectory)
        finals = root.appending(path: "iCloud/Photography")
        dump = root.appending(path: "Photo Dump Folder")
        trashFolder = root.appending(path: "Test Trash")
        for folder in [finals.appending(path: "Fixture Studio"), finals.appending(path: "Clients"), dump.appending(path: "Clients"), trashFolder!] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws {
        guard let root else { return }
        if let walk = fm.enumerator(atPath: root.path) {
            for case let path as String in walk { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appending(path: path).path) }
        }
        try? fm.removeItem(at: root)
    }

    // MARK: Fixtures

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(finals.appending(path: "Fixture Studio"))
        p.photoDumpFolder = FolderRef(dump)
        registry.update(p)
        let places = StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)"))
        places.finalsClientsFolder = FolderRef(finals.appending(path: "Clients"))
        places.photoDumpClientsFolder = FolderRef(dump.appending(path: "Clients"))
        return Library(persist: false, showDemo: false, personas: registry, places: places)
    }

    private func jpeg(_ url: URL, taken: String, shade: CGFloat = 0.5) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: shade, green: 0.3, blue: 1 - shade, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, context.makeImage()!,
                                   [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: taken]] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    /// A photoshoot with three originals copied in by Add from a Card or Folder (indexed, with previews), and an XMP
    /// sidecar beside the first.
    private func ingested(in library: Library) throws -> (Photoshoot, URL) {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Rooftops", kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        let dcim = root.appending(path: "Fake Card/DCIM/100TEST")
        try jpeg(dcim.appending(path: "IMG_0001.JPG"), taken: "2026:11:14 10:00:00")
        try jpeg(dcim.appending(path: "IMG_0002.JPG"), taken: "2026:11:14 10:01:00", shade: 0.2)
        try jpeg(dcim.appending(path: "IMG_0003.JPG"), taken: "2026:11:14 10:02:00", shade: 0.8)
        let card = root.appending(path: "Fake Card")
        XCTAssertEqual(Ingest.run(Ingest.candidates(in: card), from: card, into: shoot).copied.count, 3)
        // Alpha 50: the copy makes no previews; the photoshoot's PreviewJob does, afterwards (here, fillNow).
        XCTAssertEqual(PreviewCache.fillNow(.originals, shoot).count, 3)
        let working = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        try Data("<x:xmpmeta/>".utf8).write(to: working.appending(path: "2026-11-14/IMG_0001.xmp"))
        return (shoot, working)
    }

    private func current(_ shoot: Photoshoot, in library: Library) throws -> Photoshoot {
        try XCTUnwrap(library.photoshoot(shoot.id))
    }

    private final class TestTrash {
        var given: [URL] = []
        let folder: URL
        init(_ folder: URL) { self.folder = folder }
        func handler() -> (URL) throws -> Void {
            { url in
                self.given.append(url)
                try FileManager.default.moveItem(at: url, to: self.folder.appending(path: "\(UUID().uuidString)-\(url.lastPathComponent)"))
            }
        }
    }

    private func json(_ url: URL) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func source(_ path: String) throws -> String { try String(contentsOf: repo.appending(path: path), encoding: .utf8) }

    // MARK: 1. The featured image

    func testTheFeaturedImageIsTheFirstFinalThenTheFirstPickThenTheFirstOriginal() {
        let o = ["2026-11-14/IMG_0001.JPG", "2026-11-14/IMG_0002.JPG"]
        XCTAssertEqual(FeaturedImage.candidates(featured: nil, finals: ["IMG_0002.jpg", "IMG_0003.jpg"], editing: ["2026-11-14/IMG_0002.JPG"], originals: o),
                       [.finals("IMG_0002.jpg"), .originals("2026-11-14/IMG_0002.JPG"), .originals("2026-11-14/IMG_0001.JPG")])
        XCTAssertEqual(FeaturedImage.candidates(featured: nil, finals: [], editing: ["2026-11-14/IMG_0002.JPG"], originals: o).first,
                       .originals("2026-11-14/IMG_0002.JPG"), "no final: the first selected for editing")
        XCTAssertEqual(FeaturedImage.candidates(featured: nil, finals: [], editing: [], originals: o), [.originals("2026-11-14/IMG_0001.JPG")])
        XCTAssertEqual(FeaturedImage.candidates(featured: nil, finals: [], editing: [], originals: []), [], "nothing: the placeholder")
        XCTAssertEqual(FeaturedImage.candidates(featured: .originals("2026-11-14/IMG_0002.JPG"), finals: ["IMG_0003.jpg"], editing: [], originals: o).first,
                       .originals("2026-11-14/IMG_0002.JPG"), "his choice comes first")
    }

    func testTheStoredFeaturedValueNamesItsFolderAndItsPathInIt() {
        XCTAssertEqual(FeaturedImage.stored(.finals("Set A/IMG_0002.jpg")), "Finals/Set A/IMG_0002.jpg")
        XCTAssertEqual(FeaturedImage.stored(.originals("2026-11-14/IMG_0001.JPG")), "Originals/2026-11-14/IMG_0001.JPG")
        XCTAssertEqual(FeaturedImage.parse("Finals/Set A/IMG_0002.jpg"), .finals("Set A/IMG_0002.jpg"))
        XCTAssertEqual(FeaturedImage.parse("Originals/2026-11-14/IMG_0001.JPG"), .originals("2026-11-14/IMG_0001.JPG"))
        for nonsense in [nil, "", "Finals/", "Elsewhere/IMG.jpg", "/abs/IMG.jpg", "Finals/../x.jpg"] as [String?] {
            XCTAssertNil(FeaturedImage.parse(nonsense), nonsense ?? "nil")
        }
    }

    func testTheCardShowsAPreviewNeverAnOriginal() async throws {
        let library = library()
        let (shoot, working) = try ingested(in: library)
        let first = try XCTUnwrap(FeaturedImage.preview(of: shoot))
        XCTAssertEqual(first.pathExtension, "webp")
        XCTAssertTrue(first.path.hasPrefix(PreviewCache.folder(for: shoot).path + "/"), "alpha 49: a preview in the cache, not \(first.path)")
        XCTAssertTrue(first.lastPathComponent.hasPrefix("IMG_0001.JPG-"), "no final and no pick: the first original's preview")
        XCTAssertFalse(first.path.hasPrefix(working.path))

        try await library.setPicked(["2026-11-14/IMG_0003.JPG"], true, stage: .editing, in: shoot)
        XCTAssertTrue(try XCTUnwrap(FeaturedImage.preview(of: shoot)).lastPathComponent.hasPrefix("IMG_0003.JPG-"), "the first pick")

        let final = URL(fileURLWithPath: shoot.record.finalsPath).appending(path: "IMG_0002.jpg")
        try jpeg(final, taken: "2026:11:14 10:01:00", shade: 0.9)
        XCTAssertTrue(try XCTUnwrap(FeaturedImage.preview(of: shoot)).lastPathComponent.hasPrefix("IMG_0003.JPG-"),
                      "a final with no preview yet is passed over; a card never decodes a full-size file")
        _ = PreviewCache.fillNow(.finals, shoot)
        let byFinal = try XCTUnwrap(FeaturedImage.preview(of: shoot))
        XCTAssertTrue(byFinal.path.hasPrefix(PreviewCache.folder(for: shoot).appending(path: "finals").path + "/"), byFinal.path)
    }

    func testANoPreviewPhotoshootHasThePlaceholder() throws {
        let library = library()
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Empty", kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        XCTAssertNil(FeaturedImage.preview(of: shoot))
        // An original copied in by hand, with no originals.json row and no preview, is never drawn from the file itself.
        try jpeg(URL(fileURLWithPath: shoot.record.photoDumpPath).appending(path: "IMG_9.JPG"), taken: "2026:11:14 10:00:00")
        XCTAssertNil(FeaturedImage.preview(of: shoot))
    }

    func testUseAsFeaturedImageIsKeptInPhotoshootJSONAndWinsUntilReset() throws {
        let library = library()
        let (shoot, _) = try ingested(in: library)
        let file = shoot.folder.appending(path: PhotoshootRecord.fileName)
        var raw = try json(file)
        raw["laterKey"] = ["kept": true]
        try JSONSerialization.data(withJSONObject: raw).write(to: file)

        XCTAssertNil(library.setFeatured(.originals("2026-11-14/IMG_0002.JPG"), of: shoot))
        raw = try json(file)
        XCTAssertEqual(raw["featured"] as? String, "Originals/2026-11-14/IMG_0002.JPG")
        XCTAssertEqual(raw["version"] as? Int, 1, "an optional, additive field: no version change")
        XCTAssertNotNil(raw["laterKey"], "unknown keys kept")
        XCTAssertFalse(fm.fileExists(atPath: file.path + ".v1.bak"), "no migration, so no copy")
        let now = try current(shoot, in: library)
        XCTAssertEqual(now.record.featured, "Originals/2026-11-14/IMG_0002.JPG")
        XCTAssertTrue(try XCTUnwrap(FeaturedImage.preview(of: now)).lastPathComponent.hasPrefix("IMG_0002.JPG-"))

        // Any other write of the record keeps it.
        try now.record.write(in: now.folder)
        XCTAssertEqual(try json(file)["featured"] as? String, "Originals/2026-11-14/IMG_0002.JPG")
        XCTAssertNil(library.linkLightroomCatalog("/Users/me/Rooftops.lrcat", of: now))
        XCTAssertEqual(try json(file)["featured"] as? String, "Originals/2026-11-14/IMG_0002.JPG")

        // A choice whose file has gone falls back to the default, and the record is left as it is.
        XCTAssertNil(library.setFeatured(.originals("2026-11-14/GONE.JPG"), of: now))
        XCTAssertTrue(try XCTUnwrap(FeaturedImage.preview(of: try current(shoot, in: library))).lastPathComponent.hasPrefix("IMG_0001.JPG-"))

        XCTAssertNil(library.setFeatured(nil, of: try current(shoot, in: library)))
        raw = try json(file)
        XCTAssertNil(raw["featured"], "reset removes the key")
        XCTAssertNotNil(raw["laterKey"])
        XCTAssertNil(try current(shoot, in: library).record.featured)
    }

    func testFeaturedIsRefusedOnARecordFromANewerLightTable() throws {
        let library = library()
        let (shoot, _) = try ingested(in: library)
        let file = shoot.folder.appending(path: PhotoshootRecord.fileName)
        var raw = try json(file)
        raw["version"] = 2
        let newer = try JSONSerialization.data(withJSONObject: raw)
        try newer.write(to: file)
        XCTAssertNotNil(library.setFeatured(.originals("2026-11-14/IMG_0002.JPG"), of: shoot))
        XCTAssertEqual(try Data(contentsOf: file), newer)
    }

    func testAnOldPhotoshootJSONWithoutFeaturedReadsAndRewritesUnchanged() throws {
        let fixtures = repo.appending(path: "LightTableTests/Fixtures/compat")
        for alpha in ["alpha32", "alpha40", "alpha45", "alpha46"] {
            let folder = root.appending(path: "compat-\(alpha)", directoryHint: .isDirectory)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: PhotoshootRecord.fileName)
            try fm.copyItem(at: fixtures.appending(path: "\(alpha)/photoshoot.json"), to: file)
            let before = try json(file)
            XCTAssertNil(before["featured"], alpha)
            let record = try XCTUnwrap(PhotoshootRecord.read(file), alpha)
            XCTAssertNil(record.featured, alpha)
            try record.write(in: folder)
            let after = try json(file)
            XCTAssertNil(after["featured"], "\(alpha): a rewrite adds no featured key")
            for key in before.keys { XCTAssertNotNil(after[key], "\(alpha): \(key) kept") }
            XCTAssertEqual(PhotoshootRecord.read(file)?.name, record.name, alpha)
        }
    }

    // MARK: 2. Galleries in the sidebar

    func testGalleriesIsASidebarDestinationOfItsOwn() {
        XCTAssertEqual(Map.sidebar, [.personasItem, .photoshootsItem, .galleriesItem, .clientsItem, .collagesItem, .vaultItem, .settingsItem],
                       "Galleries beside Photoshoots, Settings last")
        for place in Map.barPlaces {
            let expected: Map.Outcome = switch place {
            case .start, .gallerySearch: .stays
            case .search: .to(.gallerySearch)
            default: .to(.galleries)
            }
            XCTAssertEqual(Map.edges(from: place).first { $0.input == .galleriesItem }?.outcome, expected, "\(place)")
        }
    }

    func testThereIsNoGalleriesSwitchUnderPhotoshoots() {
        XCTAssertFalse(Map.Input.allCases.contains { $0.rawValue.contains("switch") && $0.rawValue.contains("Home") }, "no Home switch left")
        XCTAssertFalse(Map.edges(from: .home).contains { $0.outcome == .to(.galleries) && $0.input != .galleriesItem })
        XCTAssertFalse(try source("LightTable/Views/HomeView.swift").contains("HomeSwitch("))
        XCTAssertTrue(Map.reachable(from: .start) { !$0.isKey }.contains(.galleries))
    }

    func testImportGalleryIsTheGalleriesPagesButtonAndTheOnlyImport() throws {
        XCTAssertEqual(PhotoshootWords.importGallery, "Import Gallery")
        let home = try source("LightTable/Views/HomeView.swift")
        XCTAssertTrue(home.contains("PhotoshootWords.importGallery"))
        XCTAssertFalse(home.contains("\"Open Folder\""), "the old label is gone")
    }

    // MARK: 3 and 4. The New Photoshoot sheet

    func testNewPhotoshootLabelsItsTypeAndAsksForAName() throws {
        XCTAssertEqual(PhotoshootWords.typeLabel, "Type")
        XCTAssertEqual(PhotoshootWords.namePlaceholder, "Give this photoshoot a name\u{2026}")
        let sheet = try source("LightTable/Views/NewPhotoshoot.swift")
        XCTAssertTrue(sheet.contains("Text(PhotoshootWords.typeLabel)"), "Type is a row label of its own")
        XCTAssertTrue(sheet.contains("prompt: Text(PhotoshootWords.namePlaceholder)"))
        XCTAssertFalse(sheet.contains("Wedding Anna and Tomas"), "the old placeholder is gone")
    }

    func testNewPhotoshootOffersAnExistingFolderAndNothingElseDoes() throws {
        XCTAssertEqual(NewPhotoshootMode.allCases.map(\.label), ["New folders", "Use an existing folder"])
        let sheet = Map.edges(from: .newPhotoshoot)
        XCTAssertEqual(sheet.first { $0.input == .existingFolderChoice }?.outcome, .stays)
        XCTAssertEqual(sheet.first { $0.input == .chooseExistingFolderButton }?.outcome, .stays)
        XCTAssertFalse(Map.Place.allCases.map(\.rawValue).contains("Add an existing photoshoot sheet"), "no sheet of its own")
        XCTAssertFalse(Map.Input.allCases.map(\.rawValue).contains("Add an existing photoshoot button"), "no button of its own")
        XCTAssertFalse(try source("LightTable/App/LightTableApp.swift").contains("Add an Existing Photoshoot"), "nor a menu item")
        XCTAssertFalse(try source("LightTable/Views/HomeView.swift").contains("addExistingAsked"))
        XCTAssertTrue(try source("LightTable/Views/NewPhotoshoot.swift").contains("AddExistingPhotoshootSheet("),
                      "the existing-folder form, with its rules, inside New Photoshoot")
    }

    /// FBB1: New Photoshoot stays the accented primary action; a photoshoot makes its gallery itself, so Import Gallery
    /// is tucked into a quiet menu, still there.
    func testNewPhotoshootIsTheAccentedPrimaryButtonAndImportGalleryIsTucked() throws {
        let home = try source("LightTable/Views/HomeView.swift")
        let shoot = try XCTUnwrap(home.range(of: "\"newPhotoshoot\""))
        XCTAssertTrue(home[home.index(shoot.lowerBound, offsetBy: -400)..<shoot.lowerBound].contains("PrimaryButtonStyle"))
        let gallery = try XCTUnwrap(home.range(of: "\"importGallery\""))
        let before = home[home.index(gallery.lowerBound, offsetBy: -700)..<gallery.lowerBound]
        XCTAssertFalse(before.contains("PrimaryButtonStyle"), "Import Gallery is no longer accented")
        XCTAssertTrue(before.contains("Menu {") && before.contains("action: openFolder"), "it is a menu item")
    }

    // MARK: 7. Delete

    func testDeleteIsDisabledWithNothingCheckedUnderFinalsAndForAnExample() {
        XCTAssertFalse(CheckedDelete.available(side: .originals, checked: 0, isExample: false))
        XCTAssertTrue(CheckedDelete.available(side: .originals, checked: 2, isExample: false))
        XCTAssertFalse(CheckedDelete.available(side: .finals, checked: 2, isExample: false), "finals are never deleted here")
        XCTAssertFalse(CheckedDelete.available(side: .originals, checked: 2, isExample: true))
        XCTAssertEqual(PhotoshootWords.delete, "Delete")
    }

    func testOneConfirmNamesTheCountAndWarnsOfPicksAndFinals() async throws {
        let library = library()
        let (shoot, _) = try ingested(in: library)
        try await library.setPicked(["2026-11-14/IMG_0001.JPG"], true, stage: .editing, in: shoot)
        try jpeg(URL(fileURLWithPath: shoot.record.finalsPath).appending(path: "IMG_0002.jpg"), taken: "2026:11:14 10:01:00")
        let groupPlan = await library.deletePlan(["2026-11-14/IMG_0001.JPG", "2026-11-14/IMG_0002.JPG"], of: shoot)
        let group = try XCTUnwrap(groupPlan)
        let question = CheckedDelete.question(group)
        XCTAssertEqual(question.title, "Move 2 originals to the Trash?")
        XCTAssertTrue(question.message.contains("1 is selected for editing"), question.message)
        XCTAssertTrue(question.message.contains("1 has a final in Finals"), question.message)
        XCTAssertTrue(question.message.contains("with their sidecars,"), question.message)
        XCTAssertFalse(question.message.contains("preview"), "alpha 49: previews never go to the Trash")
        XCTAssertEqual(question.button, "Move to the Trash")
        let onePlan = await library.deletePlan(["2026-11-14/IMG_0003.JPG"], of: shoot)
        let one = try XCTUnwrap(onePlan)
        XCTAssertEqual(CheckedDelete.question(one).title, "Move 1 original to the Trash?")
        XCTAssertFalse(CheckedDelete.question(one).message.contains("selected for editing"))
        for word in ["!", "error", "warning", "draft", "import", "shoot "] {
            XCTAssertFalse((question.title + question.message).localizedCaseInsensitiveContains(word), word)
        }
    }

    /// Alpha 48b (review): checked originals the filter hides are named in the confirmation, so the count never surprises.
    func testTheConfirmationSaysHowManyCheckedOriginalsTheFilterHides() async throws {
        let library = library()
        let (shoot, _) = try ingested(in: library)
        let groupPlan = await library.deletePlan(["2026-11-14/IMG_0001.JPG", "2026-11-14/IMG_0002.JPG", "2026-11-14/IMG_0003.JPG"], of: shoot)
        let group = try XCTUnwrap(groupPlan)
        XCTAssertTrue(CheckedDelete.question(group, hidden: 2).message.contains("2 of these are hidden by the filter."),
                      CheckedDelete.question(group, hidden: 2).message)
        XCTAssertTrue(CheckedDelete.question(group, hidden: 1).message.contains("1 of these is hidden by the filter."))
        XCTAssertFalse(CheckedDelete.question(group, hidden: 0).message.contains("hidden"), "nothing hidden, nothing said")
        XCTAssertEqual(CheckedDelete.question(group, hidden: 2).title, "Move 3 originals to the Trash?", "the count is unchanged")
        XCTAssertTrue(try source("LightTable/Views/PhotoshootView.swift").contains("hidden: checked.hidden(shown: shown)"),
                      "the screen passes what the filter hides")
    }

    func testDeleteMovesTheCheckedOriginalsWithTheirSidecarsAndPreviewsToTheGivenTrash() async throws {
        let library = library()
        let (shoot, working) = try ingested(in: library)
        let trash = TestTrash(trashFolder)
        let groupPlan = await library.deletePlan(["2026-11-14/IMG_0001.JPG"], of: shoot)
        let group = try XCTUnwrap(groupPlan)
        let outcome = await library.runDelete(group, trash: trash.handler())
        XCTAssertEqual(outcome.moved, 1)
        XCTAssertEqual(outcome.companions, 1, "its XMP (alpha 49: its preview stays in the cache)")
        XCTAssertEqual(outcome.failures, [])
        XCTAssertFalse(fm.fileExists(atPath: working.appending(path: "2026-11-14/IMG_0001.JPG").path))
        XCTAssertTrue(fm.fileExists(atPath: working.appending(path: "2026-11-14/IMG_0002.JPG").path), "only what was checked")
        XCTAssertEqual(trash.given.count, 2)
        XCTAssertTrue(trash.given.allSatisfy { $0.path.hasPrefix(working.path + "/") }, "the working copy's files only")
        let index = try json(shoot.folder.appending(path: OriginalsIndex.fileName))["originals"] as? [String: Any]
        XCTAssertNotNil((index?["2026-11-14/IMG_0001.JPG"] as? [String: Any])?["removed"], "its row is kept, marked removed")
    }

    func testDeleteKeepsBatchDeletesRefusals() async throws {
        let library = library()
        let (shoot, working) = try ingested(in: library)
        let trash = TestTrash(trashFolder)
        // A link in the working copy, pointing out of it.
        let outside = working.deletingLastPathComponent().appending(path: "Elsewhere/IMG_9.JPG")
        try jpeg(outside, taken: "2026:11:14 10:00:00")
        try fm.createSymbolicLink(at: working.appending(path: "2026-11-14/LINK.JPG"), withDestinationURL: outside)
        let groupPlan = await library.deletePlan(["2026-11-14/LINK.JPG", "../Elsewhere/IMG_9.JPG", "2026-11-14/IMG_0002.JPG"], of: shoot)
        let group = try XCTUnwrap(groupPlan)
        let refused = group.items.filter { $0.refusal != nil }.map(\.key)
        XCTAssertEqual(Set(refused), ["2026-11-14/LINK.JPG", "../Elsewhere/IMG_9.JPG"])
        XCTAssertTrue(CheckedDelete.question(group).title.hasPrefix("Move 1 original"), "only what may move is counted")
        XCTAssertTrue(CheckedDelete.question(group).message.contains("2 won't be moved"), CheckedDelete.question(group).message)
        let outcome = await library.runDelete(group, trash: trash.handler())
        XCTAssertEqual(outcome.moved, 1)
        XCTAssertTrue(fm.fileExists(atPath: outside.path), "a link's target is never touched")
        XCTAssertFalse(trash.given.contains { $0.lastPathComponent == "LINK.JPG" || $0.lastPathComponent == "IMG_9.JPG" })

        // A working copy inside a backup destination, or on a card, is refused whole.
        _ = library.places.addBackup(name: "Backup Drive", root: FolderRef(dump))
        let guardedPlan = await library.deletePlan(["2026-11-14/IMG_0003.JPG"], of: try current(shoot, in: library))
        let guarded = try XCTUnwrap(guardedPlan)
        XCTAssertEqual(guarded.items.first?.refusal, "in a backup destination")
        let guardedOutcome = await library.runDelete(guarded, trash: trash.handler())
        XCTAssertEqual(guardedOutcome.moved, 0)
        XCTAssertTrue(fm.fileExists(atPath: working.appending(path: "2026-11-14/IMG_0003.JPG").path))
    }

    // MARK: B5 delete nits

    func testDeletedOriginalsAreNoLongerSelectedForEditing() async throws {
        let library = library()
        let (shoot, _) = try ingested(in: library)
        try await library.setPicked(["2026-11-14/IMG_0001.JPG", "2026-11-14/IMG_0002.JPG"], true, stage: .editing, in: shoot)
        let groupPlan = await library.deletePlan(["2026-11-14/IMG_0001.JPG"], of: shoot)
        let outcome = await library.runDelete(try XCTUnwrap(groupPlan), trash: TestTrash(trashFolder).handler())
        XCTAssertEqual(outcome.moved, 1)
        let picks = try json(shoot.folder.appending(path: PhotoshootPicks.fileName))
        let editing = ((picks["stages"] as? [String: Any])?[PickStage.editing.rawValue] as? [String: Any])?["files"] as? [String: Any]
        XCTAssertNil(editing?["2026-11-14/IMG_0001.JPG"], "a deleted original is not shown as a missing pick")
        XCTAssertNotNil(editing?["2026-11-14/IMG_0002.JPG"], "the others stay picked")
    }

    func testAConfirmWithNothingThatCanMoveOffersNoMove() async throws {
        let library = library()
        let (shoot, working) = try ingested(in: library)
        let outside = working.deletingLastPathComponent().appending(path: "Elsewhere/IMG_9.JPG")
        try jpeg(outside, taken: "2026:11:14 10:00:00")
        try fm.createSymbolicLink(at: working.appending(path: "2026-11-14/LINK.JPG"), withDestinationURL: outside)
        let groupPlan = await library.deletePlan(["2026-11-14/LINK.JPG"], of: shoot)
        let question = CheckedDelete.question(try XCTUnwrap(groupPlan))
        XCTAssertFalse(question.canMove)
        XCTAssertEqual(question.title, DeleteWords.nothingMovable)
        XCTAssertFalse(question.title.contains("Move 0"))
        let movablePlan = await library.deletePlan(["2026-11-14/IMG_0002.JPG"], of: shoot)
        XCTAssertTrue(CheckedDelete.question(try XCTUnwrap(movablePlan)).canMove)
        XCTAssertTrue(try source("LightTable/Views/PhotoshootView.swift").contains("if CheckedDelete.question(group).canMove"),
                      "the alert offers the move only when something can move")
    }

    func testTheResultSaysWhenNothingMoved() {
        XCTAssertEqual(BatchDelete.Outcome(moved: 0).title, DeleteWords.nothingMoved)
        XCTAssertEqual(BatchDelete.Outcome(moved: 2).title, DeleteWords.moved)
        for text in DeleteWords.all {
            for banned in ["project", "shoot", "session", "import", "catalog", "draft", "\u{2014}"] {
                XCTAssertFalse(text.lowercased().contains(banned), "\(text): \(banned)")
            }
        }
    }

    func testTheRealTrashIsNeverReachedFromTheTests() async throws {
        let library = library()
        let (shoot, working) = try ingested(in: library)
        let groupPlan = await library.deletePlan(["2026-11-14/IMG_0002.JPG"], of: shoot)
        let group = try XCTUnwrap(groupPlan)
        let realTrash = await library.runDelete(group)
        XCTAssertEqual(realTrash.moved, 0)
        XCTAssertTrue(fm.fileExists(atPath: working.appending(path: "2026-11-14/IMG_0002.JPG").path))
    }

    /// Alpha 48b: the third alpha 48 run never opened Batch delete, as its branch came after the tag lookup and the
    /// menu item has no tag.
    func testTheCheckOpensBatchDeleteBeforeLookingForATag() throws {
        let check = try source("LightTable/App/NavigationCheck.swift")
        let branch = try XCTUnwrap(check.range(of: "if input == .batchDeleteMenuItem {"))
        let lookup = try XCTUnwrap(check.range(of: "guard let tag = tags[input] else { return false }"))
        XCTAssertLessThan(branch.lowerBound, lookup.lowerBound)
    }

    func testTheBatchDeleteButtonIsGoneAndTheMenuItemOpensItsSheet() throws {
        XCTAssertFalse(try source("LightTable/Views/HomeView.swift").contains("batchDeleteAsked"), "no Batch Delete button on the page")
        XCTAssertTrue(try source("LightTable/App/LightTableApp.swift").contains("Button(\"Batch Delete…\")"))
        XCTAssertEqual(Map.edges(from: .home).first { $0.input == .batchDeleteMenuItem }?.outcome, .to(.batchDelete))
        XCTAssertEqual(Map.edges(from: .photoshoot).first { $0.input == .batchDeleteMenuItem }?.outcome, nil)
    }

    // MARK: 8. The photoshoot's settings panel

    func testTheSettingsPanelHoldsEverythingTheOldMenuDid() {
        for action in ["Link a Lightroom catalog…", "Unlink the Lightroom catalog", "Adopt existing finals…", "Use the Default Featured Image"] {
            XCTAssertTrue(PhotoshootSettingsContent.actions.contains(action), action)
        }
        // Alpha 51: a Backup card after Folders.
        XCTAssertEqual(PhotoshootSettingsContent.cards, ["About this photoshoot", "Folders", "Backup", "Lightroom catalog", "Finals", "Galleries"])
        XCTAssertEqual(PhotoshootWords.defaultFeatured, "Use the Default Featured Image")
        XCTAssertEqual(PhotoshootWords.useAsFeatured, "Use as Featured Image")
    }

    func testTheSettingsPanelShowsTheRecordReadOnly() throws {
        let library = library()
        let (shoot, working) = try ingested(in: library)
        let info = PhotoshootSettingsContent.info(shoot, summary: library.summary(of: shoot),
                                                  counts: .init(originals: 3, editing: 1, flagged: 0, finals: 2))
        let rows = Dictionary(uniqueKeysWithValues: info.map { ($0.label, $0.value) })
        XCTAssertEqual(info.map(\.label), ["Name", "Persona", "Type", "Client", "Photoshoot folder", "Originals location", "Finals", "Counts"], "alpha 51: Originals location")
        XCTAssertEqual(rows["Name"], "Rooftops")
        XCTAssertEqual(rows["Persona"], "Fixture Studio")
        XCTAssertEqual(rows["Type"], GalleryType.portfolio.label)
        XCTAssertEqual(rows["Client"], "No client")
        XCTAssertEqual(rows["Photoshoot folder"], PhotoshootPlan.shown(shoot.folder))
        XCTAssertEqual(rows["Originals location"], PhotoshootPlan.shown(working))
        XCTAssertEqual(rows["Counts"], "3 originals · 1 selected for editing · 0 rejected · 2 finals")
        let unknown = PhotoshootSettingsContent.info(shoot, summary: library.summary(of: shoot), counts: nil)
        XCTAssertEqual(unknown.last?.value, "Counting\u{2026}")
    }

    func testThePhotoshootsSettingsIsATabBesideItsPhotos() {
        XCTAssertEqual(Map.edges(from: .photoshoot).first { $0.input == .photoshootSettingsTab }?.outcome, .to(.photoshootSettings))
        XCTAssertEqual(Map.edges(from: .photoshootSettings).first { $0.input == .photoshootPhotosTab }?.outcome, .to(.photoshoot))
        XCTAssertNil(Map.Input.allCases.first { $0.rawValue == "Photoshoot Settings at the right of the photoshoot's header" }, "the menu is gone")
        // BUG1: Back (and Delete) from a photoshoot's Settings goes to its Photos, inside the photoshoot.
        XCTAssertEqual(Map.edges(from: .photoshootSettings).first { $0.input == .delete }?.outcome, .to(.photoshoot))
        XCTAssertEqual(Map.edges(from: .photoshootSettings).first { $0.input == .escape }?.outcome, .stays)
    }
}
