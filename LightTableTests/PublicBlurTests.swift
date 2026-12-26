//
//  PublicBlurTests.swift
//  LightTableTests
//
//  PUBLIC-BLUR: which photos Public mode blurs on screen. Any content flag (a name this
//  version does not know included) blurs, an unflagged photo stays clear, flags not read yet blur, and nothing blurs
//  while it is off; a file is found by its own path, a cache preview, a featured snapshot, a linked gallery folder or a
//  collage's recipe; a flag changed while it is on changes the answer without the folders being worked out again; the
//  switch is kept in preferences.json. Fake photoshoots in a temporary folder of the test's own; nothing is ever deleted
//  or moved to the Trash.
//

import AppKit
import XCTest

@MainActor
final class PublicBlurTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTablePublicBlur-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func library() -> Library {
        let settings = root.appending(path: "Settings")
        return Library(persist: false, showDemo: false, personas: PersonaRegistry(folder: settings, keys: KeyStore.memory().store),
                       places: StoragePlaces(folder: settings))
    }

    /// A photoshoot with an Originals and a Finals folder (`finals` names it, so "V2 Finals" has a V1 beside it), and
    /// picks.json holding these content flags (by side, by key).
    private func shoot(_ name: String, id: String? = nil, finals: String = "Finals", content: [String: [String: [String]]] = [:]) throws -> Photoshoot {
        let folder = root.appending(path: name, directoryHint: .isDirectory)
        let originals = folder.appending(path: "Originals", directoryHint: .isDirectory)
        let finalsFolder = folder.appending(path: finals, directoryHint: .isDirectory)
        for made in [folder, originals, finalsFolder] { try fm.createDirectory(at: made, withIntermediateDirectories: true) }
        let id = id ?? "shoot-\(name.lowercased())-\(UUID().uuidString.prefix(8))"
        let photos = content.mapValues { side in side.mapValues { ["content": $0] } }
        let picks: [String: Any] = ["version": 1, "photoshoot": id, "photos": photos]
        try JSONSerialization.data(withJSONObject: picks).write(to: folder.appending(path: PhotoshootPicks.fileName))
        return Photoshoot(folder: folder, record: PhotoshootRecord(json: ["id": id, "name": name, "photoDumpPath": originals.path,
                                                                         "finalsPath": finalsFolder.path]))
    }

    private func original(_ shoot: Photoshoot, _ key: String) -> URL { URL(fileURLWithPath: shoot.record.photoDumpPath).appending(path: key) }
    private func final(_ shoot: Photoshoot, _ key: String) -> URL { URL(fileURLWithPath: shoot.record.finalsPath).appending(path: key) }

    private func hides(_ library: Library, _ url: URL, _ shoots: [Photoshoot], galleries: [Gallery] = []) -> Bool {
        library.publicModeHides(url, shoots: [shoots], galleries: [galleries])
    }

    // MARK: Which flags blur

    func testOffNeverHides() {
        XCTAssertFalse(PublicMode.hides(flags: ["nudity"], flagsKnown: true, on: false))
        XCTAssertFalse(PublicMode.hides(flags: [String](), flagsKnown: false, on: false), "not known, but off")
        XCTAssertFalse(library().hidesInPublicMode(root.appending(path: "A.jpg"), on: false))
    }

    func testAnyFlagHidesWhileOn() {
        for flag in ContentFlag.allCases { XCTAssertTrue(PublicMode.hides(flags: [flag.rawValue], flagsKnown: true, on: true), flag.rawValue) }
        XCTAssertTrue(PublicMode.hides(flags: ["kink"], flagsKnown: true, on: true), "a flag this version does not know still counts")
        XCTAssertTrue(PublicMode.hides(flags: Set(["nudity", "explicit"]), flagsKnown: true, on: true))
    }

    func testUnflaggedStaysClearAndUnknownHides() {
        XCTAssertFalse(PublicMode.hides(flags: [String](), flagsKnown: true, on: true), "no unreviewed blur")
        XCTAssertTrue(PublicMode.hides(flags: [String](), flagsKnown: false, on: true), "picks not read yet: flags unknown")
    }

    func testBlurIsStrongAtEverySize() {
        XCTAssertEqual(PublicMode.blurRadius(for: CGSize(width: 40, height: 30)), 12, accuracy: 0.001)
        XCTAssertEqual(PublicMode.blurRadius(for: CGSize(width: 1200, height: 800)), 120, accuracy: 0.001)
    }

    // MARK: A photo's own file

    func testFlaggedOriginalAndFinalHideAndUnflaggedStayClear() async throws {
        let library = library()
        let shoot = try shoot("Harbour", content: ["originals": ["A.CR3": ["nudity"], "Day 2/C.CR3": ["kink"]], "finals": ["D.jpg": ["explicit"]]])
        try put(original(shoot, "B.CR3"), original(shoot, "D.CR3"), final(shoot, "B.jpg"), final(shoot, "D.jpg"))
        await library.reloadPicks(of: shoot)
        await library.readFinalsForPublicMode(of: shoot, on: true)

        XCTAssertTrue(hides(library, original(shoot, "A.CR3"), [shoot]))
        XCTAssertTrue(hides(library, original(shoot, "Day 2/C.CR3"), [shoot]), "in a subfolder, an unknown flag")
        XCTAssertFalse(hides(library, original(shoot, "B.CR3"), [shoot]))
        XCTAssertTrue(hides(library, final(shoot, "D.jpg"), [shoot]))
        XCTAssertTrue(hides(library, original(shoot, "D.CR3"), [shoot]), "the original a flagged final was made from")
        XCTAssertFalse(hides(library, final(shoot, "B.jpg"), [shoot]))
        XCTAssertFalse(hides(library, root.appending(path: "Elsewhere/A.CR3"), [shoot]), "a file in no photoshoot carries no flag")
    }

    func testV1FinalsAreLookedUpByTheirOwnKeys() async throws {
        let library = library()
        let shoot = try shoot("Ferry", finals: FinalsVersions.v2, content: ["finals": ["Old.jpg": ["nudity"]]])
        let v1 = try XCTUnwrap(FinalsVersions.v1Folder(finalsPath: shoot.record.finalsPath))
        try fm.createDirectory(at: v1, withIntermediateDirectories: true)
        await library.reloadPicks(of: shoot)

        XCTAssertTrue(hides(library, v1.appending(path: "Old.jpg"), [shoot]))
        XCTAssertFalse(hides(library, v1.appending(path: "Other.jpg"), [shoot]))
        XCTAssertTrue(hides(library, final(shoot, "Old.jpg"), [shoot]), "the same key in V2 is the same flag")
    }

    func testAFileElsewhereInAPhotoshootsFolderHides() async throws {
        let library = library()
        let shoot = try shoot("Quarry", finals: FinalsVersions.v2)
        let v1 = try XCTUnwrap(FinalsVersions.v1Folder(finalsPath: shoot.record.finalsPath))
        let web = shoot.folder.appending(path: "Web", directoryHint: .isDirectory)
        for made in [v1, web] { try fm.createDirectory(at: made, withIntermediateDirectories: true) }
        let gallery = Gallery(folder: web, scan: false)
        await library.reloadPicks(of: shoot)

        for path in ["Stock/A.png", "Stock/Set/A.png", "Prints/A.jpg", "A.jpg"] {
            XCTAssertTrue(hides(library, shoot.folder.appending(path: path), [shoot], galleries: [gallery]), "\(path): no flags are kept for it, unknown")
        }
        for clear in [original(shoot, "A.CR3"), original(shoot, "Stock/A.CR3"), final(shoot, "A.jpg"), final(shoot, "Stock/A.jpg"),
                      v1.appending(path: "A.jpg"), web.appending(path: "A.jpg")] {
            XCTAssertFalse(hides(library, clear, [shoot], galleries: [gallery]), "\(clear.path): its flags are known, and it has none")
        }
        XCTAssertFalse(hides(library, root.appending(path: "Quarry 2/Stock/A.png"), [shoot]), "in no photoshoot's folder")

        var example = try self.shoot("Examples")
        example.isDemo = true
        XCTAssertFalse(hides(library, example.folder.appending(path: "Another Gallery/A.jpg"), [example]), "an example's folder holds the other examples too")
    }

    func testPicksNotReadYetHide() throws {
        let library = library()
        let shoot = try shoot("Dune")
        XCTAssertFalse(library.picksReady(shoot))
        XCTAssertTrue(hides(library, original(shoot, "A.CR3"), [shoot]), "flags unknown while loading")
    }

    // MARK: Previews and featured snapshots kept apart from the photo

    func testAPreviewInTheCacheFollowsItsPhoto() async throws {
        let library = library()
        let shoot = try shoot("Pier", content: ["originals": ["A.CR3": ["sexual"]]])
        await library.reloadPicks(of: shoot)
        let side = PreviewCache.sideFolder(.originals, in: PreviewCache.folder(for: shoot))
        XCTAssertTrue(hides(library, side.appending(path: "A.CR3-0123456789ab.webp"), [shoot]))
        XCTAssertFalse(hides(library, side.appending(path: "B.CR3-0123456789ab.webp"), [shoot]))
    }

    func testPreviewsOfTwoPhotoshootsWithOneIdStayApart() async throws {
        let library = library()
        let id = "shoot-twin-\(UUID().uuidString.prefix(8))"
        let first = try shoot("Twin A", id: id)
        let second = try shoot("Twin B", id: id, content: ["originals": ["A.CR3": ["nudity"]]])
        // The first one's previews claim `<id>`, so the second's go under `<id>-<hash>`.
        let firstFolder = PreviewCache.folder(for: first)
        try fm.createDirectory(at: firstFolder, withIntermediateDirectories: true)
        try PreviewManifest.record(.originals, [:], shoot: first, force: true)
        PreviewCache.forgetKeys()
        let (firstKey, secondKey) = (PreviewCache.key(for: first), PreviewCache.key(for: second))
        XCTAssertEqual(firstKey, id)
        XCTAssertTrue(secondKey.hasPrefix(id + "-"), secondKey)
        await library.reloadPicks(of: first)
        await library.reloadPicks(of: second)

        let name = "A.CR3-0123456789ab.webp"
        XCTAssertFalse(hides(library, PreviewCache.sideFolder(.originals, in: PreviewCache.root.appending(path: firstKey)).appending(path: name), [first, second]),
                       "the unflagged photoshoot's preview is not taken for the other's")
        XCTAssertTrue(hides(library, PreviewCache.sideFolder(.originals, in: PreviewCache.root.appending(path: secondKey)).appending(path: name), [first, second]))
    }

    func testAFeaturedSnapshotFollowsItsPhoto() async throws {
        let library = library()
        let shoot = try shoot("Cliff", content: ["originals": ["Day 1/A.CR3": ["explicit"]]])
        try put(original(shoot, "Day 1/A.CR3"), original(shoot, "B.CR3"))
        await library.reloadPicks(of: shoot)
        await library.readFinalsForPublicMode(of: shoot, on: true)
        let snapshots = FeaturedSnapshot.folder(for: shoot.folder)
        XCTAssertTrue(hides(library, snapshots.appending(path: "A.CR3-0123456789ab.webp"), [shoot]), "kept under the file's name only")
        XCTAssertFalse(hides(library, snapshots.appending(path: "B.CR3-0123456789ab.webp"), [shoot]))

        // The RAW Workbench's drive away: B.CR3 is still known by originals.json, an original only if it is on record.
        let row = ["sha256": "b", "size": 1, "mtime": "2026-12-01T10:00:00Z", "ingested": "2026-12-01T10:00:00Z"] as [String: Any]
        try JSONSerialization.data(withJSONObject: ["version": 1, "photoshoot": shoot.record.id, "originals": ["B.CR3": row]])
            .write(to: shoot.folder.appending(path: OriginalsIndex.fileName))
        try fm.moveItem(atPath: shoot.record.photoDumpPath, toPath: root.appending(path: "Cliff Unplugged").path)
        await library.readFinalsForPublicMode(of: shoot, on: true)
        XCTAssertTrue(hides(library, snapshots.appending(path: "A.CR3-0123456789ab.webp"), [shoot]))
        XCTAssertFalse(hides(library, snapshots.appending(path: "B.CR3-0123456789ab.webp"), [shoot]))
        XCTAssertTrue(hides(library, snapshots.appending(path: "C.jpg-0123456789ab.webp"), [shoot]), "on no record: unknown")

        let galleryFolder = root.appending(path: "Cover Gallery", directoryHint: .isDirectory)
        try fm.createDirectory(at: galleryFolder, withIntermediateDirectories: true)
        let gallery = Gallery(folder: galleryFolder, scan: false)
        gallery.setContentFlag(.nudity, true, for: ["Set/IMG_1.jpg"])
        let covers = FeaturedSnapshot.folder(for: galleryFolder)
        XCTAssertTrue(hides(library, covers.appending(path: "IMG_1.jpg-0123456789ab.webp"), [], galleries: [gallery]))
        XCTAssertFalse(hides(library, covers.appending(path: "IMG_2.jpg-0123456789ab.webp"), [], galleries: [gallery]))
    }

    // MARK: Flags changed while on

    func testAFlagChangedWhileOnChangesTheAnswerWithoutWorkingTheFoldersOutAgain() async throws {
        let library = library()
        let shoot = try shoot("Quay")
        await library.reloadPicks(of: shoot)
        let url = original(shoot, "A.CR3")
        XCTAssertFalse(hides(library, url, [shoot]))
        let builds = library.publicIndex.builds

        try await library.mark(["A.CR3"], .content(.nudity, true), side: .originals, in: shoot).value
        XCTAssertTrue(hides(library, url, [shoot]))
        try await library.mark(["A.CR3"], .content(.nudity, false), side: .originals, in: shoot).value
        XCTAssertFalse(hides(library, url, [shoot]))
        try await library.mark(["A.CR3"], .rating(4), side: .originals, in: shoot, selectRated: false).value
        XCTAssertFalse(library.publicIndex.flags(shoot.id).content[.originals]?["A.CR3"] != nil, "stars are not flags")
        XCTAssertEqual(library.publicIndex.builds, builds, "a flag or a star never rebuilds the folders")

        let other = try self.shoot("Bay")
        _ = hides(library, url, [shoot, other])
        XCTAssertEqual(library.publicIndex.builds, builds + 1, "another photoshoot does")
    }

    // MARK: Galleries

    func testAGallerysOwnMarksHide() throws {
        let library = library()
        let folder = root.appending(path: "Gallery", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let gallery = Gallery(folder: folder, scan: false)
        gallery.setContentFlag(.sexual, true, for: ["Set/IMG_1.jpg"])

        XCTAssertTrue(hides(library, folder.appending(path: "Set/IMG_1.jpg"), [], galleries: [gallery]))
        XCTAssertFalse(hides(library, folder.appending(path: "Set/IMG_2.jpg"), [], galleries: [gallery]))
        XCTAssertTrue(library.hidesInPublicMode(Photo(url: folder.appending(path: "Set/IMG_1.jpg"), id: "Set/IMG_1.jpg"), in: gallery, on: true))
        gallery.setContentFlag(.sexual, false, for: ["Set/IMG_1.jpg"])
        XCTAssertFalse(hides(library, folder.appending(path: "Set/IMG_1.jpg"), [], galleries: [gallery]))
    }

    func testAGalleryThatIsAPhotoshootsFinalsTakesItsFlags() async throws {
        let library = library()
        let shoot = try shoot("Wedding", content: ["finals": ["Ceremony/A.jpg": ["nudity"]]])
        await library.reloadPicks(of: shoot)
        let finals = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        let ceremony = finals.appending(path: "Ceremony", directoryHint: .isDirectory)
        try fm.createDirectory(at: ceremony, withIntermediateDirectories: true)
        let gallery = Gallery(folder: ceremony, scan: false)
        let flagged = Photo(url: finals.appending(path: "Ceremony/A.jpg"), id: "A.jpg")
        let clear = Photo(url: finals.appending(path: "Ceremony/B.jpg"), id: "B.jpg")

        XCTAssertTrue(library.publicModeHides(flagged, in: gallery, shoots: [[shoot]], galleries: [[gallery]]), "by its path inside Finals")
        XCTAssertFalse(library.publicModeHides(clear, in: gallery, shoots: [[shoot]], galleries: [[gallery]]))
    }

    func testALinkedGalleryFolderIsTheSameGallery() throws {
        let library = library()
        let real = root.appending(path: "Real Gallery", directoryHint: .isDirectory)
        let link = root.appending(path: "Linked Gallery", directoryHint: .isDirectory)
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: real)
        let gallery = Gallery(folder: link, scan: false)
        gallery.setContentFlag(.explicit, true, for: ["IMG_1.jpg"])

        XCTAssertTrue(hides(library, real.appending(path: "IMG_1.jpg"), [], galleries: [gallery]), "the scan may give the real path")
        XCTAssertTrue(hides(library, link.appending(path: "IMG_1.jpg"), [], galleries: [gallery]))
        XCTAssertTrue(library.publicModeHides(Photo(url: real.appending(path: "IMG_1.jpg"), id: "IMG_1.jpg"), in: gallery, shoots: [], galleries: [[gallery]]))
        XCTAssertFalse(hides(library, real.appending(path: "IMG_2.jpg"), [], galleries: [gallery]))
    }

    // MARK: Finals by their originals (only the original is flagged)

    /// A.CR3 flagged, B.CR3 not; a final of each, one of A in a subfolder, and one with no original.
    private func throughOriginals(_ name: String, record: ((inout PhotoshootRecord) -> Void)? = nil) throws -> Photoshoot {
        var shoot = try shoot(name, content: ["originals": ["A.CR3": ["nudity"]]])
        record?(&shoot.record)
        try put(original(shoot, "A.CR3"), original(shoot, "B.CR3"),
                final(shoot, "A.jpg"), final(shoot, "B.jpg"), final(shoot, "Set/A.jpg"), final(shoot, "Sunset.jpg"))
        return shoot
    }

    func testAFinalFollowsItsOriginalByItsFileAndOnItsOwnScreen() async throws {
        let library = library()
        let shoot = try throughOriginals("Orchard")
        await library.reloadPicks(of: shoot)
        for key in ["A.jpg", "B.jpg", "Set/A.jpg", "Sunset.jpg"] {
            XCTAssertTrue(hides(library, final(shoot, key), [shoot]), "\(key): not matched yet, and an original is flagged")
        }
        await library.readFinalsForPublicMode(of: shoot, on: false)
        XCTAssertNil(library.publicIndex.flags(shoot.id).match, "nothing is read while Public mode is off")

        await library.readFinalsForPublicMode(of: shoot, on: true)
        for key in ["A.jpg", "Set/A.jpg"] {
            XCTAssertTrue(hides(library, final(shoot, key), [shoot]), key)
            XCTAssertTrue(library.hidesInPublicMode(key, .finals, of: shoot, on: true), key)
            XCTAssertFalse(library.hidesInPublicMode(key, .finals, of: shoot, on: false), key)
        }
        for key in ["B.jpg", "Sunset.jpg"] {
            XCTAssertFalse(hides(library, final(shoot, key), [shoot]), "\(key): its original is not flagged, or it has none")
            XCTAssertFalse(library.hidesInPublicMode(key, .finals, of: shoot, on: true), key)
        }
        let side = PreviewCache.sideFolder(.finals, in: PreviewCache.folder(for: shoot))
        XCTAssertTrue(hides(library, side.appending(path: "A.jpg-0123456789ab.webp"), [shoot]), "its preview in the cache")
        XCTAssertTrue(hides(library, side.appending(path: "Set/A.jpg-0123456789ab.webp"), [shoot]))
        XCTAssertFalse(hides(library, side.appending(path: "B.jpg-0123456789ab.webp"), [shoot]))
    }

    func testAnOriginalInsideAFinalsFolderThatIsThePhotoshootFolderIsNotAnUnmatchedFinal() async throws {
        let library = library()
        var shoot = try shoot("Forge", content: ["originals": ["Day 1/A.CR3": ["nudity"]]])
        shoot.record.finalsPath = shoot.folder.path
        try put(original(shoot, "Day 1/A.CR3"), original(shoot, "Day 1/B.CR3"), final(shoot, "Finals/A.jpg"), final(shoot, "Finals/B.jpg"))
        XCTAssertTrue(hides(library, original(shoot, "Day 1/B.CR3"), [shoot]), "picks not read")
        await library.reloadPicks(of: shoot)
        for matched in [false, true] {
            if matched { await library.readFinalsForPublicMode(of: shoot, on: true) }
            XCTAssertTrue(hides(library, original(shoot, "Day 1/A.CR3"), [shoot]))
            XCTAssertFalse(hides(library, original(shoot, "Day 1/B.CR3"), [shoot]), "an unflagged original")
            XCTAssertTrue(hides(library, final(shoot, "Finals/A.jpg"), [shoot]))
            XCTAssertEqual(hides(library, final(shoot, "Finals/B.jpg"), [shoot]), !matched, "a final there waits to be matched")
        }
    }

    func testFinalsStayClearUnreadWhileNoOriginalIsFlagged() async throws {
        let library = library()
        let shoot = try shoot("Meadow")
        await library.reloadPicks(of: shoot)
        await library.readFinalsForPublicMode(of: shoot, on: true)
        XCTAssertNil(library.publicIndex.flags(shoot.id).match, "nothing to look for")
        XCTAssertFalse(hides(library, final(shoot, "A.jpg"), [shoot]))
        XCTAssertFalse(library.hidesVideosInPublicMode(of: shoot, on: true))
    }

    func testAFeaturedFinalAndItsSnapshotFollowTheOriginal() async throws {
        let library = library()
        let shoot = try throughOriginals("Vineyard")
        await library.reloadPicks(of: shoot)
        let snapshots = FeaturedSnapshot.folder(for: shoot.folder)
        XCTAssertTrue(hides(library, snapshots.appending(path: "B.jpg-0123456789ab.webp"), [shoot]), "not matched yet")
        await library.readFinalsForPublicMode(of: shoot, on: true)
        XCTAssertTrue(hides(library, snapshots.appending(path: "A.jpg-0123456789ab.webp"), [shoot]))
        XCTAssertFalse(hides(library, snapshots.appending(path: "B.jpg-0123456789ab.webp"), [shoot]))
        XCTAssertTrue(hides(library, snapshots.appending(path: "New.jpg-0123456789ab.webp"), [shoot]), "none of its files as last read")

        let chosen = try throughOriginals("Vineyard 2") { $0.featured = "Finals/A.jpg" }
        await library.reloadPicks(of: chosen)
        await library.readFinalsForPublicMode(of: chosen, on: true)
        XCTAssertTrue(hides(library, FeaturedSnapshot.folder(for: chosen.folder).appending(path: "B.jpg-0123456789ab.webp"), [chosen]), "the chosen one is flagged")
    }

    func testAGalleryOfFinalsAndItsCoverFollowTheOriginals() async throws {
        let library = library()
        let shoot = try throughOriginals("Chapel")
        let folder = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        let gallery = Gallery(folder: folder, scan: false)
        func photo(_ name: String) -> Bool {
            library.publicModeHides(Photo(url: folder.appending(path: name), id: name), in: gallery, shoots: [[shoot]], galleries: [[gallery]])
        }
        func cover(_ name: String) -> Bool {
            hides(library, FeaturedSnapshot.folder(for: folder).appending(path: name + "-0123456789ab.webp"), [shoot], galleries: [gallery])
        }
        await library.reloadPicks(of: shoot)
        XCTAssertTrue(photo("B.jpg") && cover("B.jpg"), "not matched yet")
        await library.readFinalsForPublicMode(of: shoot, on: true)
        XCTAssertTrue(photo("A.jpg"))
        XCTAssertFalse(photo("B.jpg"))
        XCTAssertFalse(photo("Sunset.jpg"))
        XCTAssertTrue(cover("A.jpg"))
        XCTAssertFalse(cover("B.jpg"))
    }

    func testCollagesAndVideosFollowTheFinalsOriginals() async throws {
        let library = library()
        let shoot = try throughOriginals("Atelier")
        let id = shoot.record.id, collage = Collages.folder(in: shoot.folder).appending(path: "C.jpg")
        func made(of name: String) -> Bool {
            library.publicModeHidesCollage(collage, sources: [CollageSource(photoshoot: id, final: name)], shoots: [[shoot]], galleries: [])
        }
        await library.reloadPicks(of: shoot)
        XCTAssertTrue(made(of: "B.jpg"), "not matched yet")
        await library.readFinalsForPublicMode(of: shoot, on: true)
        XCTAssertTrue(made(of: "A.jpg"))
        XCTAssertFalse(made(of: "B.jpg"))
        XCTAssertTrue(library.publicModeHidesCollage(collage, sources: nil, shoots: [[shoot]], galleries: []), "no recipe: any of its finals")
        XCTAssertTrue(library.hidesVideosInPublicMode(of: shoot, on: true))
    }

    func testAFlagOnTheOriginalRedrawsItsFinals() async throws {
        let library = library()
        let shoot = try throughOriginals("Lagoon")
        await library.reloadPicks(of: shoot)
        await library.readFinalsForPublicMode(of: shoot, on: true)
        XCTAssertFalse(hides(library, final(shoot, "B.jpg"), [shoot]))

        var told = false
        withObservationTracking({ _ = hides(library, final(shoot, "B.jpg"), [shoot]) }, onChange: { told = true })
        try await library.mark(["B.CR3"], .content(.nudity, true), side: .originals, in: shoot).value
        XCTAssertTrue(told)
        XCTAssertTrue(hides(library, final(shoot, "B.jpg"), [shoot]))
        told = false
        withObservationTracking({ _ = hides(library, final(shoot, "B.jpg"), [shoot]) }, onChange: { told = true })
        try await library.mark(["B.CR3"], .content(.nudity, false), side: .originals, in: shoot).value
        XCTAssertTrue(told)
        XCTAssertFalse(hides(library, final(shoot, "B.jpg"), [shoot]))
    }

    func testAFinalMetBeforeItIsMatchedIsAskedAboutOnce() async throws {
        let library = library()
        let shoot = try throughOriginals("Harvest")
        await library.reloadPicks(of: shoot)
        await library.readFinalsForPublicMode(of: shoot, on: true)
        try put(original(shoot, "C.CR3"), final(shoot, "C.jpg"))
        XCTAssertTrue(hides(library, final(shoot, "C.jpg"), [shoot]), "exported since")
        XCTAssertTrue(library.publicIndex.finalsAsked.isEmpty, "Public mode off: nothing is asked")

        library.publicIndex.readsWhenAsked = { true }
        XCTAssertTrue(hides(library, final(shoot, "C.jpg"), [shoot]))
        XCTAssertTrue(hides(library, final(shoot, "Gone.jpg"), [shoot]))
        let end = Date.now.addingTimeInterval(10)
        while hides(library, final(shoot, "C.jpg"), [shoot]), Date.now < end { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(hides(library, final(shoot, "C.jpg"), [shoot]), "matched, and its original is not flagged")
        while library.publicIndex.finalsReads[shoot.id] != nil, Date.now < end { try await Task.sleep(for: .milliseconds(20)) }
        // Drawn again and again, it is not looked for again: nothing starts, though a started read would be seen here.
        for _ in 0..<20 {
            XCTAssertTrue(hides(library, final(shoot, "Gone.jpg"), [shoot]), "still not one of its finals")
            await Task.yield()
            XCTAssertNil(library.publicIndex.finalsReads[shoot.id])
        }
        XCTAssertTrue(hides(library, final(shoot, "Another.jpg"), [shoot]))
        var started = false
        for _ in 0..<20 where !started { await Task.yield(); started = library.publicIndex.finalsReads[shoot.id] != nil }
        XCTAssertTrue(started, "one not met before is")
        await library.publicIndex.finalsReads[shoot.id]?.value
    }

    func testWithNoOriginalsToBeSeenAnUnmatchedFinalStaysHidden() async throws {
        let library = library()
        let shoot = try throughOriginals("Island") { $0.photoDumpPath = $0.photoDumpPath + " Away" }
        let away = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        try fm.moveItem(at: away, to: root.appending(path: "Unplugged"))
        await library.reloadPicks(of: shoot)
        await library.readFinalsForPublicMode(of: shoot, on: true)
        XCTAssertNotNil(library.publicIndex.flags(shoot.id).match)
        XCTAssertTrue(hides(library, final(shoot, "A.jpg"), [shoot]), "its original can't be looked for now")
        XCTAssertTrue(library.hidesVideosInPublicMode(of: shoot, on: true))
        let collage = Collages.folder(in: shoot.folder).appending(path: "C.jpg")
        XCTAssertTrue(library.publicModeHidesCollage(collage, sources: nil, shoots: [[shoot]], galleries: []))
        XCTAssertTrue(library.publicModeHidesCollage(collage, sources: [CollageSource(photoshoot: shoot.record.id, final: "A.jpg")], shoots: [[shoot]], galleries: []))

        let finals = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        // One in its Finals, and one the photoshoot names that is not found inside them.
        let beside = shoot.folder.appending(path: "Web", directoryHint: .isDirectory)
        try fm.createDirectory(at: beside, withIntermediateDirectories: true)
        var named = shoot
        named.record.galleries = [.init(folder: "Web", sidecar: "Web/" + Gallery.sidecarName)]
        for folder in [finals, beside] {
            let gallery = Gallery(folder: folder, scan: false)
            XCTAssertTrue(library.publicModeHides(Photo(url: folder.appending(path: "A.jpg"), id: "A.jpg"), in: gallery, shoots: [[named]], galleries: [[gallery]]), folder.lastPathComponent)
            XCTAssertTrue(hides(library, FeaturedSnapshot.folder(for: folder).appending(path: "A.jpg-0123456789ab.webp"), [named], galleries: [gallery]), folder.lastPathComponent)
        }
    }

    func testAFinalWhoseOriginalCantBeToldStaysHidden() async throws {
        // Two originals have its name.
        let library = library()
        let twice = try shoot("Twice", content: ["originals": ["Day 1/A.CR3": ["nudity"]]])
        try put(original(twice, "Day 1/A.CR3"), original(twice, "Day 2/A.CR3"), final(twice, "A.jpg"), final(twice, "Sunset.jpg"))
        await library.reloadPicks(of: twice)
        await library.readFinalsForPublicMode(of: twice, on: true)
        XCTAssertTrue(hides(library, final(twice, "A.jpg"), [twice]), "either may be its original")
        XCTAssertTrue(library.hidesVideosInPublicMode(of: twice, on: true))
        XCTAssertFalse(hides(library, final(twice, "Sunset.jpg"), [twice]), "no original has its name, and the flagged one is there")
        XCTAssertTrue(hides(library, FeaturedSnapshot.folder(for: twice.folder).appending(path: "A.jpg-0123456789ab.webp"), [twice]))

        // The flagged original is gone, or further down in Rejected than is listed.
        for (name, place) in [("Gone", nil), ("Rejected Day", "Rejected/Day 1/A.CR3")] {
            let shoot = try shoot(name, content: ["originals": ["Day 1/A.CR3": ["nudity"]]])
            try put(original(shoot, "B.CR3"), final(shoot, "A.jpg"), final(shoot, "B.jpg"))
            if let place { try put(original(shoot, place)) }
            await library.reloadPicks(of: shoot)
            await library.readFinalsForPublicMode(of: shoot, on: true)
            XCTAssertTrue(hides(library, final(shoot, "A.jpg"), [shoot]), name)
            XCTAssertFalse(hides(library, final(shoot, "B.jpg"), [shoot]), "\(name): matched to an unflagged original")
        }

        // finals.json is still downloading.
        let waiting = try throughOriginals("Waiting")
        let record = FinalsRecord.url(in: waiting.folder, finals: URL(fileURLWithPath: waiting.record.finalsPath, isDirectory: true))
        JSONFile.datalessProbe.pretend([record])
        await library.reloadPicks(of: waiting)
        await library.readFinalsForPublicMode(of: waiting, on: true)
        XCTAssertTrue(hides(library, final(waiting, "Sunset.jpg"), [waiting]), "its record may name an original")
        JSONFile.datalessProbe.download(record)
        await library.readFinalsForPublicMode(of: waiting, on: true)
        XCTAssertFalse(hides(library, final(waiting, "Sunset.jpg"), [waiting]))
    }

    // MARK: Originals by their finals (only a final is flagged)

    func testAnOriginalFollowsItsFlaggedFinalButTheOtherFinalsDoNot() async throws {
        let library = library()
        let shoot = try shoot("Delta", content: ["finals": ["A.jpg": ["nudity"]]])
        try put(original(shoot, "A.CR3"), original(shoot, "B.CR3"), final(shoot, "A.jpg"), final(shoot, "A-crop.jpg"), final(shoot, "B.jpg"))
        try library.temporaryWorkingFolders.set(shoot, folder: root.appending(path: "Temporary"))
        let side = PreviewCache.sideFolder(.originals, in: PreviewCache.folder(for: shoot))
        let routes: [(String, (String) -> URL)] = [
            ("file", { self.original(shoot, $0) }), ("preview", { side.appending(path: $0 + "-0123456789ab.webp") }),
            ("featured", { FeaturedSnapshot.folder(for: shoot.folder).appending(path: $0 + "-0123456789ab.webp") }),
            ("temporary copy", { self.root.appending(path: "Temporary/Delta/Originals/" + $0) }),
        ]
        await library.reloadPicks(of: shoot)
        for (route, url) in routes { XCTAssertTrue(hides(library, url("B.CR3"), [shoot]), "\(route): not matched yet") }
        XCTAssertTrue(library.hidesInPublicMode("B.CR3", .originals, of: shoot, on: true), "not matched yet")
        XCTAssertFalse(hides(library, final(shoot, "B.jpg"), [shoot]), "no original is flagged, so no final waits")
        await library.readFinalsForPublicMode(of: shoot, on: true)
        await library.readHistoricalForPublicMode(of: shoot, on: true)
        for (route, url) in routes {
            XCTAssertTrue(hides(library, url("A.CR3"), [shoot]), route)
            XCTAssertFalse(hides(library, url("B.CR3"), [shoot]), route)
        }
        XCTAssertTrue(library.hidesInPublicMode("A.CR3", .originals, of: shoot, on: true))
        XCTAssertFalse(library.hidesInPublicMode("B.CR3", .originals, of: shoot, on: true))
        XCTAssertTrue(hides(library, final(shoot, "A.jpg"), [shoot]))
        XCTAssertFalse(hides(library, final(shoot, "A-crop.jpg"), [shoot]), "another final of the same original has its own say")
        XCTAssertNil(library.publicIndex.flags(shoot.id).content[.originals], "nothing is marked on the original")

        var told = false
        withObservationTracking({ _ = hides(library, original(shoot, "B.CR3"), [shoot]) }, onChange: { told = true })
        try await library.mark(["B.jpg"], .content(.nudity, true), side: .finals, in: shoot).value
        XCTAssertTrue(told)
        XCTAssertTrue(hides(library, original(shoot, "B.CR3"), [shoot]))
        try await library.mark(["B.jpg"], .content(.nudity, false), side: .finals, in: shoot).value
        XCTAssertFalse(hides(library, original(shoot, "B.CR3"), [shoot]))
    }

    func testAFlaggedHistoricalEditAndAnUntoldFinalReachTheirOriginals() async throws {
        let library = library()
        let shoot = try shoot("Estuary", content: ["finals": ["Old.jpg": ["nudity"], "C.jpg": ["sexual"], "Old A.jpg": ["nudity"]]])
        try put(original(shoot, "A.CR3"), original(shoot, "B.CR3"), original(shoot, "Day 1/C.CR3"), original(shoot, "Day 2/C.CR3"),
                final(shoot, "C.jpg"), historical(shoot, "Old A.jpg"), historical(shoot, "A.jpg"))
        await library.reloadPicks(of: shoot)
        await library.readFinalsForPublicMode(of: shoot, on: true)
        XCTAssertTrue(hides(library, original(shoot, "A.CR3"), [shoot]), "its flagged final was moved to Historical Edits")
        XCTAssertFalse(hides(library, historical(shoot, "A.jpg"), [shoot]), "the other final there has its own say")
        XCTAssertTrue(hides(library, original(shoot, "Day 1/C.CR3"), [shoot]), "either may be the flagged final's")
        XCTAssertTrue(hides(library, original(shoot, "Day 2/C.CR3"), [shoot]))
        XCTAssertFalse(hides(library, original(shoot, "B.CR3"), [shoot]))
    }

    func testAFlaggedFinalMovedToHistoricalEditsAndBackKeepsItsOriginalHidden() async throws {
        let library = library()
        let shoot = try shoot("Mooring", content: ["finals": ["A.jpg": ["nudity"]]])
        let finals = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        try put(original(shoot, "A.CR3"), original(shoot, "B.CR3"), final(shoot, "A.jpg"), final(shoot, "B.jpg"))
        await library.reloadPicks(of: shoot)
        await library.readFinalsForPublicMode(of: shoot, on: true)
        await library.readHistoricalForPublicMode(of: shoot, on: true)
        XCTAssertTrue(hides(library, original(shoot, "A.CR3"), [shoot]))

        // What the photoshoot's screen does after a move: only the finals are asked for again.
        func rereadStaysHidden(_ moved: String) async {
            XCTAssertTrue(hides(library, original(shoot, "A.CR3"), [shoot]), "\(moved), not read again yet")
            var done = false
            let read = Task { await library.readFinalsForPublicMode(of: shoot, on: true); done = true }
            while !done {
                XCTAssertTrue(hides(library, original(shoot, "A.CR3"), [shoot]), "\(moved), while it is read")
                await Task.yield()
            }
            await read.value
            XCTAssertTrue(hides(library, original(shoot, "A.CR3"), [shoot]), moved)
            XCTAssertFalse(hides(library, original(shoot, "B.CR3"), [shoot]), "\(moved): not the other one")
        }
        try HistoricalEdits.retire([final(shoot, "A.jpg")], finalsFolder: finals, shootFolder: shoot.folder)
        await rereadStaysHidden("moved to Historical Edits")
        try HistoricalEdits.restore([historical(shoot, "A.jpg")], finalsFolder: finals, shootFolder: shoot.folder)
        await rereadStaysHidden("moved back")
    }

    func testAnOlderReadOfHistoricalEditsNeverLandsOverANewerOne() {
        let box = PublicModeFlags()
        box.content = [.finals: ["A.jpg": ["nudity"]]]
        let (older, newer) = (box.beginHistorical(), box.beginHistorical())
        box.land(historical: ["A.jpg": "A.CR3"], read: newer, matched: .init())
        XCTAssertTrue(box.flagged("A.CR3", .originals))
        box.land(historical: [:], read: older)
        XCTAssertTrue(box.flagged("A.CR3", .originals), "begun before the move, ended after")
        box.land(historical: [:], read: box.beginHistorical())
        XCTAssertFalse(box.flagged("A.CR3", .originals), "a newer one does")
    }

    func testOriginalsStayHiddenWhileAFlaggedFinalsOriginalCantBeLookedFor() async throws {
        let library = library()
        func read(_ shoot: Photoshoot) async {
            await library.reloadPicks(of: shoot)
            await library.readFinalsForPublicMode(of: shoot, on: true)
            await library.readHistoricalForPublicMode(of: shoot, on: true)
        }
        func made(_ name: String) throws -> Photoshoot {
            let shoot = try shoot(name, content: ["finals": ["A.jpg": ["nudity"], "Deleted.jpg": ["nudity"]]])
            try put(original(shoot, "A.CR3"), original(shoot, "B.CR3"), final(shoot, "A.jpg"))
            return shoot
        }
        // Their previews are still shown from the cache.
        func preview(_ shoot: Photoshoot) -> URL {
            PreviewCache.sideFolder(.originals, in: PreviewCache.folder(for: shoot)).appending(path: "B.CR3-0123456789ab.webp")
        }
        let there = try made("There")
        await read(there)
        XCTAssertFalse(hides(library, preview(there), [there]), "a mark whose final is gone hides nothing")

        let noOriginals = try made("No Originals")
        try fm.moveItem(atPath: noOriginals.record.photoDumpPath, toPath: root.appending(path: "Unplugged Originals").path)
        await read(noOriginals)
        XCTAssertTrue(hides(library, preview(noOriginals), [noOriginals]), "the Workbench is away")

        let noFinals = try made("No Finals")
        try fm.moveItem(atPath: noFinals.record.finalsPath, toPath: root.appending(path: "Unplugged Finals").path)
        await read(noFinals)
        XCTAssertTrue(hides(library, preview(noFinals), [noFinals]), "the Finals folder is away")
    }

    func testQuickRawFollowsAFlaggedFinal() async throws {
        let (library, shoot, raws) = try await listed("A.CR2", "B.CR2")
        let ui = UISettings(store: PreferencesStore(folder: root.appending(path: "Settings/UI")))
        ui.publicMode = true
        let hidden = QuickRaw.publicHidden(in: library, ui: ui)
        func key(_ name: String) throws -> String { Originals.key(try XCTUnwrap(raws[name]), in: QuickRawQueue.root) }
        try put(final(shoot, "B.jpg"))
        await library.loadPicksForPublicMode(on: true)
        XCTAssertFalse(hidden(try key("B.CR2")))
        try await library.mark(["B.jpg"], .content(.nudity, true), side: .finals, in: shoot).value
        XCTAssertTrue(hidden(try key("B.CR2")))
    }

    // MARK: A picture held while the photo changes

    func testAPictureIsBlurredByThePhotoItIsOf() async throws {
        let library = library()
        XCTAssertTrue(library.hidesPicture(of: root, on: root, hidden: true, on: true))
        XCTAssertFalse(library.hidesPicture(of: root, on: root, hidden: false, on: true))
        let (listed, _, raws) = try await listed("A.CR2", "B.CR2")
        await listed.loadPicksForPublicMode(on: true)
        let flagged = try XCTUnwrap(raws["A.CR2"]), clear = try XCTUnwrap(raws["B.CR2"])
        XCTAssertTrue(listed.hidesPicture(of: flagged, on: clear, hidden: false, on: true), "the flagged one is still drawn")
        XCTAssertFalse(listed.hidesPicture(of: clear, on: clear, hidden: false, on: true))
        XCTAssertFalse(listed.hidesPicture(of: clear, on: root, hidden: false, on: true), "stepping between clear photos never blurs")
        XCTAssertFalse(listed.hidesPicture(of: flagged, on: clear, hidden: false, on: false), "Public mode off")
    }

    func testAPictureThatLandsLateOrFailsNeverStaysUnderAnotherPhoto() {
        let (a, b) = (root.appending(path: "A.jpg"), root.appending(path: "B.jpg")), (first, second) = (NSImage(), NSImage())
        let held = FilePicture(file: a, image: first)
        XCTAssertNil(FilePicture?.some(held).image(of: b), "A's picture is not B's")
        XCTAssertTrue(FilePicture?.some(held).image(of: a) === first)
        let onB = FilePicture(file: b, image: second)
        XCTAssertEqual(FilePicture.landed(first, for: a, over: onB, cancelled: true)?.file, b, "A's decode ends after stepping to B")
        XCTAssertNil(FilePicture.landed(nil, for: b, over: held, cancelled: false), "B's failed: A's goes")
        XCTAssertTrue(FilePicture.landed(nil, for: a, over: held, cancelled: false)?.image === first, "its own last good one stays")
        XCTAssertEqual(FilePicture.landed(second, for: b, over: held, cancelled: false)?.file, b)
    }

    /// The views that hold one, read from their source.
    func testTheViewsThatHoldAPictureAsk() throws {
        let views = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "LightTable/Views")
        func source(_ name: String) throws -> String { try String(contentsOf: views.appending(path: name), encoding: .utf8) }
        let full = try source("PhotoOnlyView.swift")
        XCTAssertTrue(full.contains("library?.hidesPicture(of: drawnFile, on: file, hidden: hidden)") && full.contains(".publicBlur(hidden: blurred)"))
        XCTAssertFalse(full.contains("publicBlur(hidden: hidden)"))
        XCTAssertTrue(try source("Loupe.swift").contains("if let image = picture.image(of: url) ?? cached"))
        XCTAssertTrue(try source("Theme.swift").contains("library?.hidesPicture(of: shown ?? url, on: url, hidden: hides)"))
    }

    /// The view is not in the test target: that it asks the shared look-up, and has the finals matched again, is read
    /// from its source.
    func testThePhotoshootScreenAndTheRefreshAsk() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "LightTable")
        let screen = try String(contentsOf: app.appending(path: "Views/PhotoshootView.swift"), encoding: .utf8)
        XCTAssertTrue(screen.contains("|| library.hidesInPublicMode(key, side, of: shoot, on: true)"))
        XCTAssertTrue(screen.contains("if ui.publicMode { Task { await library.readFinalsForPublicMode(of: shoot) } }"))
        let library = try String(contentsOf: app.appending(path: "Model/Library.swift"), encoding: .utf8)
        XCTAssertTrue(library.contains("await readFinalsForPublicMode()"), "when the app comes to the front")
    }

    // MARK: A temporary copy, while the Workbench is away

    func testATemporaryCopysOriginalsAreThePhotoshoots() async throws {
        let library = library()
        let shoot = try shoot("Summit", content: ["originals": ["Day 1/A.CR3": ["nudity"]]])
        await library.reloadPicks(of: shoot)
        let chosen = root.appending(path: "Temporary", directoryHint: .isDirectory), copy = chosen.appending(path: "Summit")
        XCTAssertFalse(hides(library, copy.appending(path: "Originals/Day 1/A.CR3"), [shoot]), "not chosen yet: no photoshoot's")
        try library.temporaryWorkingFolders.set(shoot, folder: chosen)
        XCTAssertTrue(hides(library, copy.appending(path: "Originals/Day 1/A.CR3"), [shoot]))
        XCTAssertFalse(hides(library, copy.appending(path: "Originals/Day 1/B.CR3"), [shoot]))
        XCTAssertTrue(hides(library, copy.appending(path: "Other/B.CR3"), [shoot]), "elsewhere in the copy: unknown")
        XCTAssertFalse(hides(library, chosen.appending(path: "Else/B.CR3"), [shoot]), "beside the copy: no photoshoot's")
    }

    // MARK: Historical Edits

    private func put(_ urls: URL...) throws {
        for url in urls {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(url.lastPathComponent.utf8).write(to: url)
        }
    }

    private func historical(_ shoot: Photoshoot, _ key: String) -> URL { HistoricalEdits.folder(in: shoot.folder).appending(path: key) }

    func testAHistoricalEditFlaggedInFinalsHides() async throws {
        let library = library()
        let shoot = try shoot("Attic", content: ["finals": ["Set/A.jpg": ["nudity"]]])
        try put(original(shoot, "A.CR3"), historical(shoot, "Set/A.jpg"))
        await library.reloadPicks(of: shoot)
        await library.readHistoricalForPublicMode(of: shoot, on: true)
        XCTAssertEqual(library.publicIndex.flags(shoot.id).historical["Set/A.jpg"], "A.CR3", "its original is found, and not flagged")
        XCTAssertTrue(hides(library, historical(shoot, "Set/A.jpg"), [shoot]), "its own mark, by the path it had in Finals")
    }

    func testAHistoricalEditFollowsItsOriginal() async throws {
        let library = library()
        let shoot = try shoot("Cellar", content: ["originals": ["Day 1/A.CR3": ["explicit"], "R.CR3": ["nudity"]]])
        try put(original(shoot, "Day 1/A.CR3"), original(shoot, "B.CR3"), original(shoot, "Rejected/R.CR3"),
                historical(shoot, "A.jpg"), historical(shoot, "B.jpg"), historical(shoot, "R.jpg"))
        await library.reloadPicks(of: shoot)
        XCTAssertTrue(hides(library, historical(shoot, "B.jpg"), [shoot]), "originals not looked for yet: unknown")
        await library.readHistoricalForPublicMode(of: shoot, on: false)
        XCTAssertTrue(library.publicIndex.flags(shoot.id).historical.isEmpty, "nothing is read while Public mode is off")

        await library.readHistoricalForPublicMode(of: shoot, on: true)
        XCTAssertTrue(hides(library, historical(shoot, "A.jpg"), [shoot]), "its original is flagged")
        XCTAssertFalse(hides(library, historical(shoot, "B.jpg"), [shoot]), "its original is found and not flagged")
        XCTAssertTrue(hides(library, historical(shoot, "R.jpg"), [shoot]), "a Rejected original keeps its name in picks.json")
        XCTAssertTrue(hides(library, original(shoot, "Rejected/R.CR3"), [shoot]))
    }

    func testAHistoricalEditWithNoOriginalFoundHides() async throws {
        let library = library()
        let shoot = try shoot("Loft")
        try put(original(shoot, "A.CR3"), historical(shoot, "Sunset.jpg"))
        await library.reloadPicks(of: shoot)
        await library.readHistoricalForPublicMode(of: shoot, on: true)
        XCTAssertTrue(library.publicIndex.flags(shoot.id).historical.keys.contains("Sunset.jpg"), "looked for")
        XCTAssertTrue(hides(library, historical(shoot, "Sunset.jpg"), [shoot]), "no mark of its own and no original: unknown")
    }

    func testAHistoricalEditHidesUntilPicksAreRead() async throws {
        let library = library()
        let shoot = try shoot("Barn")
        try put(original(shoot, "A.CR3"), historical(shoot, "A.jpg"))
        await library.readHistoricalForPublicMode(of: shoot, on: true)
        XCTAssertTrue(hides(library, historical(shoot, "A.jpg"), [shoot]), "picks not read")
        await library.reloadPicks(of: shoot)
        XCTAssertFalse(hides(library, historical(shoot, "A.jpg"), [shoot]))
    }

    func testHistoricalEditsInsideAFinalsFolderThatIsThePhotoshootFolder() async throws {
        let library = library()
        var shoot = try shoot("Mill", content: ["originals": ["A.CR3": ["nudity"]], "finals": ["Finals/C.jpg": ["sexual"]]])
        shoot.record.finalsPath = shoot.folder.path
        try put(original(shoot, "A.CR3"), original(shoot, "B.CR3"), original(shoot, "C.CR3"),
                historical(shoot, "A.jpg"), historical(shoot, "B.jpg"), historical(shoot, "Finals/C.jpg"))
        await library.reloadPicks(of: shoot)
        XCTAssertTrue(hides(library, historical(shoot, "B.jpg"), [shoot]), "not taken for an unflagged final")
        await library.readHistoricalForPublicMode(of: shoot, on: true)
        XCTAssertTrue(hides(library, historical(shoot, "A.jpg"), [shoot]))
        XCTAssertFalse(hides(library, historical(shoot, "B.jpg"), [shoot]))
        XCTAssertTrue(hides(library, historical(shoot, "Finals/C.jpg"), [shoot]))
        XCTAssertTrue(hides(library, final(shoot, "Finals/C.jpg"), [shoot]), "a current final there is still a final")
    }

    // MARK: The library's own photoshoots: a search hit, a Historical Edits tile, Quick RAW

    /// A library whose own list holds a photoshoot of these RAWs, with A.CR2 flagged in its picks.json, not read yet.
    private func listed(_ names: String...) async throws -> (library: Library, shoot: Photoshoot, raws: [String: URL]) {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry"), keys: KeyStore.memory().store)
        for folder in ["Photography", "Bench"] { try fm.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true) }
        var persona = registry.add(name: "Example", id: "example")
        persona.finalsFolder = FolderRef(root.appending(path: "Photography"))
        persona.photoDumpFolder = FolderRef(root.appending(path: "Bench"))
        registry.update(persona)
        let library = Library(persist: false, showDemo: false, personas: registry, places: StoragePlaces(folder: root.appending(path: "Settings")))
        library.artemisWorkbenchPlace = { _ in nil }
        let loose = names.map { root.appending(path: "Loose/" + $0) }
        for url in loose { try put(url) }
        let (shoot, _) = try await OpenInRandoms.copy(loose, into: library)
        await library.ingestJob(for: shoot)?.finished()
        let workbench = try XCTUnwrap(library.originalsFolder(of: shoot))
        let raws = Dictionary(Originals.list(workbench.path).files.map { ($0.lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })
        let flagged = Originals.key(try XCTUnwrap(raws["A.CR2"]), in: workbench)
        let picks: [String: Any] = ["version": 1, "photoshoot": shoot.record.id, "photos": ["originals": [flagged: ["content": ["nudity"]]]]]
        try JSONSerialization.data(withJSONObject: picks).write(to: shoot.folder.appending(path: PhotoshootPicks.fileName))
        return (library, try XCTUnwrap(library.photoshoots.first { $0.id == shoot.id }), raws)
    }

    func testAHistoricalSearchHitAndATileMovedThereLaterAreLookedFor() async throws {
        let (library, shoot, _) = try await listed("A.CR2", "B.CR2")
        try put(historical(shoot, "A.jpg"), historical(shoot, "B.jpg"))
        await library.loadPicksForPublicMode(on: true)
        XCTAssertTrue(library.hidesInPublicMode(historical(shoot, "A.jpg"), on: true))
        XCTAssertFalse(library.hidesInPublicMode(historical(shoot, "B.jpg"), on: true), "a search hit clears without its photoshoot opened")

        let later = historical(shoot, "Set/B.jpg")
        try put(later)
        XCTAssertTrue(library.hidesInPublicMode(later, on: true), "moved there since: not looked for yet")
        await library.readHistoricalForPublicMode(holding: later, on: true)
        XCTAssertFalse(library.hidesInPublicMode(later, on: true), "its tile asked")
    }

    func testQuickRawFollowsThePhotosFlagsLiveInAWindowAlreadyOpen() async throws {
        let (library, shoot, raws) = try await listed("A.CR2", "B.CR2")
        let ui = UISettings(store: PreferencesStore(folder: root.appending(path: "Settings/UI")))
        // Made once, before the switch, as an open window's loupe holds it.
        let hidden = QuickRaw.publicHidden(in: library, ui: ui)
        func key(_ url: URL) -> String { Originals.key(url, in: QuickRawQueue.root) }
        let flagged = key(try XCTUnwrap(raws["A.CR2"])), clear = key(try XCTUnwrap(raws["B.CR2"])), loose = key(root.appending(path: "Loose/A.CR2"))
        XCTAssertFalse(library.picksReady(shoot))
        XCTAssertFalse(hidden(flagged) || hidden(clear) || hidden(loose), "Public mode off")

        var told = false
        withObservationTracking({ _ = hidden(flagged) }, onChange: { told = true })
        ui.publicMode = true
        XCTAssertTrue(told, "turning it on redraws the open window")
        XCTAssertTrue(hidden(flagged))
        XCTAssertTrue(hidden(clear), "picks not read yet: unknown")
        XCTAssertFalse(hidden(loose), "a file in no photoshoot has no flags")

        told = false
        withObservationTracking({ _ = hidden(clear) }, onChange: { told = true })
        await library.loadPicksForPublicMode(on: true)
        XCTAssertTrue(told, "the picks read redraw it again")
        XCTAssertTrue(hidden(flagged))
        XCTAssertFalse(hidden(clear))
        XCTAssertFalse(hidden(loose))
        ui.publicMode = false
        XCTAssertFalse(hidden(flagged))
    }

    /// The two views are not in the test target: that they ask is read from their source.
    func testTheHistoricalTileAndQuickRawAsk() throws {
        let views = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "LightTable/Views")
        let tile = try String(contentsOf: views.appending(path: "HistoricalTile.swift"), encoding: .utf8)
        XCTAssertTrue(tile.contains(".publicBlur(hidden: library?.hidesInPublicMode(item.url) ?? false)"))
        XCTAssertTrue(tile.contains("library?.readHistoricalForPublicMode(holding: item.url)"))
        let quick = try String(contentsOf: views.appending(path: "QuickRawView.swift"), encoding: .utf8)
        XCTAssertTrue(quick.contains("publicHidden: QuickRaw.publicHidden(in: library)"))
        XCTAssertTrue(quick.contains("await library.loadPicksForPublicMode()"), "with the main window closed too")
    }

    // MARK: Collages

    func testACollageFollowsItsFinalsElseItsPhotoshoot() async throws {
        let library = library()
        let shoot = try shoot("Studio", content: ["finals": ["A.jpg": ["nudity"]]])
        let collages = Collages.folder(in: shoot.folder)
        try fm.createDirectory(at: collages, withIntermediateDirectories: true)
        let collage = collages.appending(path: "Collage 2026-12-14 1200.jpg")
        let id = shoot.record.id
        let recipe: [String: Any] = ["version": 1, "sources": [["photoshoot": id, "final": "A.jpg"], NSNull()]]
        try JSONSerialization.data(withJSONObject: recipe).write(to: collages.appending(path: "Collage 2026-12-14 1200" + CollageFiles.recipeSuffix))
        func hides(_ sources: [CollageSource]?, _ shoots: [Photoshoot]) -> Bool {
            library.publicModeHidesCollage(collage, sources: sources, shoots: [shoots], galleries: [])
        }

        XCTAssertTrue(hides(nil, [shoot]), "picks not read: unknown")
        await library.reloadPicks(of: shoot)
        XCTAssertEqual(PublicMode.collageSources(of: collage), [CollageSource(photoshoot: id, final: "A.jpg")])
        XCTAssertTrue(hides([CollageSource(photoshoot: id, final: "A.jpg")], [shoot]))
        XCTAssertFalse(hides([CollageSource(photoshoot: id, final: "B.jpg")], [shoot]), "its own finals are clear")
        XCTAssertTrue(hides(nil, [shoot]), "no recipe: any flagged final of its photoshoot")
        XCTAssertTrue(hides([CollageSource(photoshoot: "gone", final: "B.jpg")], [shoot]), "a photoshoot not listed: the same fallback")

        let plain = try self.shoot("Plain")
        await library.reloadPicks(of: plain)
        let plainCollage = Collages.folder(in: plain.folder).appending(path: "C.jpg")
        XCTAssertFalse(library.publicModeHidesCollage(plainCollage, sources: nil, shoots: [[plain]], galleries: []), "nothing flagged there")
        XCTAssertTrue(library.hidesCollageSourcesInPublicMode([CollageSource(photoshoot: "gone", final: "A.jpg")], on: true),
                      "a collage being made from a photoshoot not listed")
    }

    // MARK: Finished videos

    func testAVideosPosterIsBlurredWhileAnyFinalOfItsPhotoshootIsFlaggedOrNotKnown() async throws {
        let library = library()
        let flagged = try shoot("Reel", content: ["finals": ["A.jpg": ["nudity"]]]), clear = try shoot("Clear", content: ["originals": ["A.CR3": ["nudity"]]])
        try put(original(clear, "A.CR3"), original(clear, "B.CR3"), final(clear, "B.jpg"), final(clear, "Sunset.jpg"))
        XCTAssertTrue(library.hidesVideosInPublicMode(of: clear, on: true), "picks not read: unknown")
        XCTAssertFalse(library.hidesVideosInPublicMode(of: flagged, on: false), "Public mode off")
        await library.reloadPicks(of: flagged)
        await library.reloadPicks(of: clear)
        XCTAssertTrue(library.hidesVideosInPublicMode(of: flagged, on: true))
        XCTAssertTrue(library.hidesVideosInPublicMode(of: clear, on: true), "an original is flagged and the finals are not matched yet")
        await library.readFinalsForPublicMode(of: clear, on: true)
        XCTAssertFalse(library.hidesVideosInPublicMode(of: clear, on: true), "no final is made from the flagged original")
    }

    // MARK: Kept in preferences.json

    func testTheSwitchIsKeptAcrossLaunches() throws {
        let folder = fm.testTemporaryDirectory.appending(path: "LightTablePublicBlur/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let ui = UISettings(store: PreferencesStore(folder: folder))
        XCTAssertFalse(ui.publicMode, "off on first run")
        ui.publicMode = true
        XCTAssertTrue(UISettings(store: PreferencesStore(folder: folder)).publicMode)
        let json = try XCTUnwrap(JSONFile.read(folder.appending(path: PreferencesStore.fileName)))
        XCTAssertEqual((json["ui"] as? [String: Any])?[PublicMode.preferencesKey] as? Bool, true)
        XCTAssertEqual(UISettings.kinds[PublicMode.preferencesKey].map { "\($0)" }, "bool")
        ui.publicMode = false
        XCTAssertFalse(UISettings(store: PreferencesStore(folder: folder)).publicMode)
    }
}
