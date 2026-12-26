//
//  AlphaThirtyNineTests.swift
//  LightTableTests
//
//  Alpha 39: missing picks only under their own filter, the Originals | Finals switch with Finals read from the
//  photoshoot's own Finals folder (previews cached beside it, never in it), stage-2 finals picks in picks.json under
//  stages.finals, and New Photoshoot's location, exact paths and name rules. Every folder is a fake one in a
//  temporary folder.
//

import ImageIO
import UniformTypeIdentifiers
import XCTest

@MainActor
final class AlphaThirtyNineTests: XCTestCase {
    private var root: URL!
    private var finals: URL!
    private var dump: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha39-\(UUID().uuidString)", directoryHint: .isDirectory)
        finals = root.appending(path: "iCloud/Photography")
        dump = root.appending(path: "Photo Dump Folder")
        for folder in [finals.appending(path: "Fixture Studio"), finals.appending(path: "Clients"), dump.appending(path: "Clients"),
                       root.appending(path: "Elsewhere")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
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

    private func persona(_ library: Library) throws -> Persona { try XCTUnwrap(library.personas.persona("fx-studio")) }

    private func photoshoot(_ name: String = "Rooftops", in library: Library) throws -> Photoshoot {
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: name, kind: .portfolio, persona: persona(library), client: nil,
                                                                            places: library.places))
        return try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
    }

    private func jpeg(_ url: URL, shade: CGFloat = 0.5, width: Int = 64) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = CGContext(data: nil, width: width, height: 48, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: shade, green: 0.3, blue: 1 - shade, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: 48))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    /// Every file under a folder, with its bytes, so a test can say nothing in it changed.
    private func snapshot(_ folder: URL) -> [String: Data] {
        var out: [String: Data] = [:]
        for case let path as String in fm.enumerator(atPath: folder.path) ?? NSEnumerator() {
            let url = folder.appending(path: path)
            var isFolder: ObjCBool = false
            fm.fileExists(atPath: url.path, isDirectory: &isFolder)
            out[path] = isFolder.boolValue ? Data() : (try? Data(contentsOf: url)) ?? Data()
        }
        return out
    }

    private func picksJSON(_ shoot: Photoshoot) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: shoot.folder.appending(path: "picks.json"))) as? [String: Any])
    }

    // MARK: A. Missing picks only under their own filter

    func testMissingPicksShowOnlyUnderSelectedNotAll() {
        let folder = root.appending(path: "Work")
        let files = [folder.appending(path: "IMG_0001.JPG")]
        let picks: Set<String> = ["IMG_0001.JPG", "IMG_0009.JPG"]
        let flags: Set<String> = ["IMG_0008.JPG"]
        XCTAssertEqual(OriginalsFilter.missingShown(.all, files, in: folder, picks: picks, flags: flags), [])
        XCTAssertEqual(OriginalsFilter.missingShown(.picked, files, in: folder, picks: picks, flags: flags), ["IMG_0009.JPG"])
        XCTAssertEqual(OriginalsFilter.missingShown(.flagged, files, in: folder, picks: picks, flags: flags), ["IMG_0008.JPG"])
        XCTAssertEqual(OriginalsFilter.count(files, in: folder, picks: picks), "1 of 1 selected for editing · 1 missing",
                       "the count still says how many picks are missing")
    }

    // MARK: B. Finals, read from the photoshoot's own Finals folder

    func testFinalsListsImagesInFinalsAndOneLevelDown() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let folder = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        try jpeg(folder.appending(path: "Rooftops-01.jpg"))
        try jpeg(folder.appending(path: "2026-11-15/Rooftops-02.jpg"))
        try jpeg(folder.appending(path: "Deeper/Still/Rooftops-03.jpg"))
        let listing = PhotoshootSide.finals.listing(of: shoot.record)
        XCTAssertEqual(listing.files.map { Originals.key($0, in: folder) }, ["2026-11-15/Rooftops-02.jpg", "Rooftops-01.jpg"],
                       "image files in Finals and one level down; gallery.json and deeper folders are not listed")
        XCTAssertEqual(PhotoshootSide.originals.listing(of: shoot.record), Originals.list(shoot.record.photoDumpPath))
        XCTAssertEqual(PhotoshootSide.finals.stage, .finals)
        XCTAssertEqual(PhotoshootSide.originals.stage, .editing)
    }

    func testEmptyOrMissingFinalsIsOneNeutralSentence() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let empty = PhotoshootSide.finals.listing(of: shoot.record)
        guard case .empty = empty else { return XCTFail("\(empty)") }
        var gone = shoot.record
        gone.finalsPath = root.appending(path: "Not There/Finals").path
        var none = shoot.record
        none.finalsPath = ""
        let sentences = [empty, PhotoshootSide.finals.listing(of: gone), PhotoshootSide.finals.listing(of: none)]
            .compactMap { $0.message(for: .finals) }
        XCTAssertEqual(sentences.count, 3)
        for sentence in sentences {
            XCTAssertTrue(sentence.contains("Finals") || sentence.contains("finals"), sentence)
            for word in ["!", "error", "warning", "missing", "publish", "draft", "originals"] {
                XCTAssertFalse(sentence.localizedCaseInsensitiveContains(word), "\(sentence) says \(word)")
            }
        }
        XCTAssertEqual(empty.message(for: .finals), "No edits in \(PhotoshootPlan.shown(URL(fileURLWithPath: shoot.record.finalsPath))) yet.")
    }

    func testFinalsPreviewsAreCachedAndNeverTouchFinals() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let folder = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        try jpeg(folder.appending(path: "Rooftops-01.jpg"), width: 2400)
        try jpeg(folder.appending(path: "2026-11-15/Rooftops-02.jpg"), shade: 0.2)
        let before = snapshot(folder)
        let previews = PreviewCache.fillNow(.finals, shoot)
        XCTAssertEqual(Set(previews.keys), ["Rooftops-01.jpg", "2026-11-15/Rooftops-02.jpg"])
        for url in previews.values {
            XCTAssertTrue(url.path.hasPrefix(PreviewCache.folder(for: shoot).path + "/finals/"), "alpha 49: in the cache, \(url.path)")
            XCTAssertEqual(url.pathExtension, "webp")
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
            XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.webP.identifier)
        }
        let big = try XCTUnwrap(CGImageSourceCreateWithURL(try XCTUnwrap(previews["Rooftops-01.jpg"]) as CFURL, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(big, 0, nil) as? [CFString: Any])
        XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, Previews.pixelSize)
        XCTAssertEqual(snapshot(folder), before, "Finals is byte for byte the same and holds nothing new")

        let made = try XCTUnwrap(previews["Rooftops-01.jpg"])
        let stamp = try fm.attributesOfItem(atPath: made.path)[.modificationDate] as? Date
        XCTAssertEqual(PreviewCache.fillNow(.finals, shoot), previews, "made once, then read")
        XCTAssertEqual(try fm.attributesOfItem(atPath: made.path)[.modificationDate] as? Date, stamp)

        // A final exported again gets a preview of its own; the old one is left as a cache.
        try jpeg(folder.appending(path: "Rooftops-01.jpg"), shade: 0.9, width: 300)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: folder.appending(path: "Rooftops-01.jpg").path)
        let again = PreviewCache.fillNow(.finals, shoot)
        XCTAssertNotEqual(again["Rooftops-01.jpg"], made)
        XCTAssertTrue(fm.fileExists(atPath: made.path))
    }

    func testNoFinalsPreviewIsEverWrittenInsideFinals() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        // A hand-made record whose Finals is the photoshoot's own folder: alpha 49's previews go to the cache, so
        // nothing is written there at all.
        try jpeg(shoot.folder.appending(path: "Loose.jpg"))
        let before = snapshot(shoot.folder)
        var record = shoot.record
        record.finalsPath = shoot.folder.path
        let previews = PreviewCache.fillNow(.finals, Photoshoot(folder: shoot.folder, record: record))
        XCTAssertEqual(Array(previews.keys), ["Loose.jpg"])
        XCTAssertEqual(snapshot(shoot.folder), before)
    }

    // MARK: C. Stage-2 finals picks

    func testFinalsPicksLiveUnderStagesFinalsBesideEditing() async throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        // Alpha 35's shape, by hand, with a stage and a key this version does not know.
        let alpha35: [String: Any] = [
            "version": 1, "photoshoot": shoot.record.id, "kept": ["by": "hand"],
            "stages": ["editing": ["files": ["IMG_0142.CR3": ["selected": "2026-11-15T12:00:00Z"]], "folder": shoot.record.photoDumpPath,
                                   "label": "Selected for editing", "updated": "2026-11-15T12:00:00Z"],
                       "later": ["files": ["x": [:]]]],
        ]
        try JSONSerialization.data(withJSONObject: alpha35, options: [.sortedKeys]).write(to: shoot.folder.appending(path: "picks.json"))
        await library.reloadPicks(of: shoot)
        XCTAssertEqual(library.picks(.editing, of: shoot), ["IMG_0142.CR3"], "stage 1 reads with no migration")

        let record = try Data(contentsOf: shoot.folder.appending(path: "photoshoot.json"))
        let gallery = try Data(contentsOf: URL(fileURLWithPath: shoot.record.finalsPath).appending(path: Gallery.sidecarName))
        try await library.setPicked(["Rooftops-01.jpg"], true, stage: .finals, in: shoot, now: Date(timeIntervalSince1970: 1_800_000_000))

        let json = try picksJSON(shoot)
        let stages = try XCTUnwrap(json["stages"] as? [String: Any])
        let stage = try XCTUnwrap(stages["finals"] as? [String: Any])
        XCTAssertEqual(stage["label"] as? String, "Selected as final")
        XCTAssertEqual(stage["folder"] as? String, shoot.record.finalsPath, "finals picks name files in the Finals folder")
        XCTAssertEqual(((stage["files"] as? [String: Any])?["Rooftops-01.jpg"] as? [String: Any])?["selected"] as? String, "2027-01-15T08:00:00Z")
        XCTAssertEqual(NSDictionary(dictionary: try XCTUnwrap(stages["editing"] as? [String: Any])),
                       NSDictionary(dictionary: try XCTUnwrap(alpha35["stages"] as? [String: Any])["editing"] as! [String: Any]),
                       "stage 1 is left exactly as it was")
        XCTAssertNotNil(stages["later"])
        XCTAssertNotNil(json["kept"])
        XCTAssertEqual(library.picks(.finals, of: shoot), ["Rooftops-01.jpg"])
        XCTAssertEqual(library.picks(.editing, of: shoot), ["IMG_0142.CR3"])
        XCTAssertEqual(try Data(contentsOf: shoot.folder.appending(path: "photoshoot.json")), record)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: shoot.record.finalsPath).appending(path: Gallery.sidecarName)), gallery,
                       "gallery.json is not touched by a finals pick")

        try await library.setPicked(["Rooftops-01.jpg"], false, stage: .finals, in: shoot)
        XCTAssertEqual(library.picks(.finals, of: shoot), [])
        XCTAssertEqual(library.picks(.editing, of: shoot), ["IMG_0142.CR3"])
    }

    func testFinalsFilterCountAndWords() {
        let folder = root.appending(path: "Finals")
        let files = [folder.appending(path: "A.jpg"), folder.appending(path: "B.jpg")]
        XCTAssertEqual(OriginalsFilter.picked.label(flagged: 0, stage: .finals), "Final Selection", "DK3: the Edits side's tab")
        XCTAssertEqual(OriginalsFilter.picked.label(flagged: 0, stage: .editing), "Selected for editing")
        XCTAssertEqual(OriginalsFilter.picked.apply(files, in: folder, picks: ["B.jpg"]), [files[1]])
        XCTAssertEqual(OriginalsFilter.count(files, in: folder, picks: ["B.jpg", "Gone.jpg"], stage: .finals), "1 of 2 selected as final · 1 missing")
        for word in ["approve", "publish", "draft"] {
            XCTAssertFalse(PickStage.finals.label.localizedCaseInsensitiveContains(word))
        }
    }

    func testArtemisListsFinalsPicksReadOnly() async throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        try jpeg(URL(fileURLWithPath: shoot.record.finalsPath).appending(path: "Rooftops-01.jpg"))
        try jpeg(URL(fileURLWithPath: shoot.record.finalsPath).appending(path: "Rooftops-02.jpg"))
        try await library.setPicked(["Rooftops-02.jpg"], true, stage: .finals, in: shoot)
        let tools = ArtemisTools(library: library, navigator: Navigator(start: .home, scope: .persona("fx-studio")),
                                 switches: ArtemisSwitches(values: ArtemisSwitches.Values()))
        let registry = try tools.makeRegistry()
        // Alpha 65: list_finals_matching (alpha 61) finds finals by name, not picks; list_picks stays the one picks tool.
        XCTAssertFalse(registry.tools.keys.contains { $0.contains("pick") && $0 != "list_picks" }, "no new tool: list_picks takes the finals stage")
        guard case let .ok(listed) = try await XCTUnwrap(registry.tools["list_photoshoots"]).run([:]),
              let id = listed["photoshoots"]?.arrayValue?.first?["id"]?.stringValue,
              case let .ok(picks) = try await XCTUnwrap(registry.tools["list_picks"]).run(["photoshoot": .string(id), "stage": .string("finals")])
        else { return XCTFail() }
        XCTAssertEqual(picks["files"]?.arrayValue?.compactMap(\.stringValue), ["Rooftops-02.jpg"])
        XCTAssertEqual(picks["label"]?.stringValue, "Selected as final")
        XCTAssertEqual(picks["finals"], .number(2))
        XCTAssertNil(picks["originals"])
    }

    // MARK: D. New Photoshoot: location, exact paths, names

    func testPlanListsTheExactAbsolutePathsItWillCreate() throws {
        let library = library()
        let plan = PhotoshootPlan.make(name: "Anna & Tomás, 2026", kind: .client, persona: try persona(library), client: nil, places: library.places)
        XCTAssertNil(plan.problem)
        let shoot = finals.appending(path: "Fixture Studio/Anna & Tomás, 2026")
        // MCP slice 1 review: in the order Create makes them, the RAW Workbench folder first and photoshoot.json last.
        XCTAssertEqual(plan.creates.map(\.path), [// Alpha 52: no Catalogue here any more (alpha 51 made it); it is in the RAW Workbench.
                                                  dump.appending(path: "Anna & Tomás, 2026").path,
                                                  shoot.path, shoot.appending(path: "Finals").path,
                                                  // Alpha 62: and an empty Collages folder beside Finals.
                                                  shoot.appending(path: "Collages").path,
                                                  // The Videos folder pass: and an empty Videos folder beside Collages.
                                                  shoot.appending(path: "Videos").path,
                                                  shoot.appending(path: "photoshoot.json").path],
                       "the name is kept exactly as typed; no Originals or previews folder is made beside it")
        XCTAssertTrue(plan.creates.allSatisfy { $0.path.hasPrefix("/") && !$0.path.hasPrefix("~") })

        _ = try library.createPhotoshootWithGallery(plan)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: shoot.path)), ["photoshoot.json", "Finals", "Collages", "Videos"])
        for url in plan.creates { XCTAssertTrue(fm.fileExists(atPath: url.path), url.path) }
    }

    func testAnotherLocationHoldsThePhotoshootFolder() throws {
        let library = library()
        let elsewhere = root.appending(path: "Elsewhere")
        let plan = PhotoshootPlan.make(name: "Rooftops", kind: .portfolio, persona: try persona(library), client: nil, places: library.places,
                                       location: elsewhere)
        XCTAssertNil(plan.problem)
        XCTAssertEqual(plan.finals.folder?.path, elsewhere.appending(path: "Rooftops").path)
        XCTAssertEqual(plan.creates.dropFirst().first?.path, elsewhere.appending(path: "Rooftops").path, "next after the RAW Workbench folder")
        XCTAssertEqual(plan.photoDump.folder?.resolvingSymlinksInPath().path, dump.appending(path: "Rooftops").resolvingSymlinksInPath().path,
                       "the working copy stays in the persona's Photo Dump folder")
        let (record, _) = try library.createPhotoshootWithGallery(plan)
        XCTAssertEqual(record.finalsPath, elsewhere.appending(path: "Rooftops/Finals").path)
        XCTAssertTrue(fm.fileExists(atPath: elsewhere.appending(path: "Rooftops/photoshoot.json").path))
        XCTAssertFalse(fm.fileExists(atPath: finals.appending(path: "Fixture Studio/Rooftops").path))
        XCTAssertNotNil(library.photoshoots.first { $0.record.id == record.id }, "remembered like any photoshoot Create made")

        // With a client, another location still takes the photoshoot folder straight inside it.
        let client = Client(id: "fx-client", name: "Fixture Client", email: "", notes: "")
        let withClient = PhotoshootPlan.make(name: "Portraits", kind: .client, persona: try persona(library), client: client,
                                             places: library.places, location: elsewhere)
        XCTAssertEqual(withClient.finals.folder?.path, elsewhere.appending(path: "Portraits").path)
        XCTAssertNil(withClient.finals.clientFolderToMake)
    }

    func testCollidingOrUnfitNamesAreRefusedAndNothingIsMade() throws {
        let library = library()
        let elsewhere = root.appending(path: "Elsewhere")
        try fm.createDirectory(at: elsewhere.appending(path: "Taken"), withIntermediateDirectories: false)
        let before = snapshot(root)
        for typed in ["Taken", "Beach/Day 2", "Studio: Day 2", ".hidden", "   "] {
            let plan = PhotoshootPlan.make(name: typed, kind: .portfolio, persona: try persona(library), client: nil, places: library.places,
                                           location: elsewhere)
            let problem = try XCTUnwrap(plan.problem, typed)
            for word in ["!", "error", "invalid", "illegal"] { XCTAssertFalse(problem.localizedCaseInsensitiveContains(word), problem) }
            XCTAssertThrowsError(try library.createPhotoshootWithGallery(plan), typed)
        }
        XCTAssertEqual(PhotoshootPlan.make(name: "Beach/Day 2", kind: .portfolio, persona: try persona(library), client: nil,
                                           places: library.places).problem,
                       "A folder name can't hold / or :. Type the name without them.")
        XCTAssertEqual(snapshot(root).keys.filter { !$0.hasPrefix("Settings") }.sorted(), before.keys.filter { !$0.hasPrefix("Settings") }.sorted(),
                       "nothing was created")
    }

    func testDefaultLocationIsThePersonasFinalsFolderAsInAlpha32() throws {
        let library = library()
        let plan = PhotoshootPlan.make(name: "Rooftops", kind: .portfolio, persona: try persona(library), client: nil, places: library.places)
        XCTAssertEqual(plan.location?.resolvingSymlinksInPath().path, finals.appending(path: "Fixture Studio").resolvingSymlinksInPath().path)
        XCTAssertEqual(plan.finalsFolder.path, try XCTUnwrap(plan.location).appending(path: "Rooftops/Finals").path)
    }

    // MARK: Navigation

    /// 208-D3: the Originals | Edits switch is gone from the photoshoot's header; the stage timeline reaches both sides.
    func testThePhotoshootHasNoOriginalsEditsSwitchToWalk() {
        let names = NavigationMap.edges(from: .photoshoot).map { "\($0.input)" }
        XCTAssertFalse(names.contains("originalsSwitch") || names.contains("finalsSwitch"))
    }
}
