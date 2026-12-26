//
//  FeaturedSnapshotTests.swift
//  LightTableTests
//
//  FX1: an engine bump (ENG1) renamed every preview, so most Home cards went blank with the drive
//  plugged in. Previews from an earlier engine are shown until this engine's are made; a manifest row's preview is never
//  set back to nil; and each photoshoot's featured image and each gallery's cover is kept on this Mac (FeaturedSnapshot),
//  found offline, after the cache is gone and whatever the engine. Fake photoshoots in a folder of the test's own; nothing
//  is deleted (a drive or a cache "going away" is a move).
//

import ImageIO
import UniformTypeIdentifiers
import XCTest

@MainActor
final class FeaturedSnapshotTests: XCTestCase {
    private var root: URL!
    private var photography: URL!
    private var dump: URL!
    private var savedRoot: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableFX1-\(UUID().uuidString)", directoryHint: .isDirectory)
        photography = root.appending(path: "iCloud/Photography")
        dump = root.appending(path: "Photo Dump Folder")
        for folder in [photography.appending(path: "Fixture Studio"), photography.appending(path: "Clients"), dump.appending(path: "Clients")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        savedRoot = PreviewCache.root
        PreviewCache.root = root.appending(path: "Application Support/LightTable/Previews", directoryHint: .isDirectory)
        PreviewCache.forgetKeys()
    }

    override func tearDown() {
        PreviewCache.root = savedRoot
        PreviewCache.forgetKeys()
    }

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(photography.appending(path: "Fixture Studio"))
        p.photoDumpFolder = FolderRef(dump)
        registry.update(p)
        let places = StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)"))
        places.finalsClientsFolder = FolderRef(photography.appending(path: "Clients"))
        places.photoDumpClientsFolder = FolderRef(dump.appending(path: "Clients"))
        return Library(persist: false, showDemo: false, personas: registry, places: places)
    }

    private func jpeg(_ url: URL, shade: CGFloat) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: shade, green: 0.3, blue: 1 - shade, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    /// Two originals and two finals, no previews made yet.
    private func photoshoot(_ library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Rooftops", kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        let working = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        for i in 1...2 { try jpeg(working.appending(path: "2026-11-14/IMG_000\(i).JPG"), shade: CGFloat(i) / 4) }
        let finals = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        for (i, name) in ["Rooftops-01.jpg", "Rooftops-02.jpg"].enumerated() { try jpeg(finals.appending(path: name), shade: 0.1 + CGFloat(i) / 3) }
        return shoot
    }

    private func finalsFolder(_ shoot: Photoshoot) -> URL { URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true) }

    private func plan(_ shoot: Photoshoot, _ side: PhotoshootSide) -> PreviewPlan {
        let folder = URL(fileURLWithPath: side.stage.folder(of: shoot.record), isDirectory: true)
        return PreviewCache.plan(side, files: side.listing(of: shoot.record).files, listed: folder, shoot: shoot)
    }

    private func fill(_ shoot: Photoshoot, _ side: PhotoshootSide) async throws -> [String: URL] {
        let plan = plan(shoot, side)
        try PreviewManifest.record(side, plan.entries, shoot: shoot)
        let job = PreviewJob()
        job.start(plan.work, side: side, shoot: shoot, concurrency: 2)
        await job.finished()
        return plan.shown.merging(job.made) { _, made in made }
    }

    /// P0-FIX: the grid's previews are ImageIO decodes, the same under any engine, so ones named under an earlier engine
    /// (FX1's, ENG1 to BASE1) are shown and never made again: an engine bump no longer remakes a photoshoot's previews.
    func testPreviewsNamedUnderAnEarlierEngineAreKeptAndNotMadeAgain() async throws {
        let library = library()
        let shoot = try photoshoot(library)
        let made = try await fill(shoot, .finals)
        let key = "Rooftops-01.jpg"
        let source = finalsFolder(shoot).appending(path: key)
        let current = try XCTUnwrap(made[key])
        XCTAssertTrue(current.lastPathComponent.contains(try XCTUnwrap(PreviewCache.digest(.finals, of: source))))

        // The previews as an earlier engine named them: what ENG1 to GAM1 left on the user's Mac.
        let older = try XCTUnwrap(PreviewCache.olderDigests(.finals, of: source).first)
        XCTAssertEqual(older, PreviewKey.digest(original: try XCTUnwrap(Cleanup.stamp(source)), sidecar: nil,
                                                engine: try XCTUnwrap(PreviewKey.plainDecodeOlderEngines.first)))
        var renamed: [String: URL] = [:]
        for (k, url) in made {
            let file = finalsFolder(shoot).appending(path: k)
            let old = url.deletingLastPathComponent().appending(path: PreviewCache.name(k, digest: try XCTUnwrap(PreviewCache.olderDigests(.finals, of: file).first)))
            try fm.moveItem(at: url, to: old)
            renamed[k] = old
        }
        try PreviewManifest.record(.finals, made.mapValues { .init(size: 0, mtime: 0, preview: $0.lastPathComponent) }, shoot: shoot, force: true)

        XCTAssertEqual(FeaturedImage.preview(of: shoot), renamed[key], "the card shows it, never blank")
        let again = plan(shoot, .finals)
        XCTAssertEqual(again.shown[key], renamed[key])
        XCTAssertEqual(again.entries[key]?.preview, renamed[key]?.lastPathComponent, "and the manifest keeps listing it")
        XCTAssertTrue(again.work.isEmpty, "nothing is made again")
    }

    func testAManifestRowWithAPreviewIsNeverSetBackToNil() throws {
        let library = library()
        let shoot = try photoshoot(library)
        let dir = PreviewCache.folder(for: shoot)
        try PreviewManifest.record(.finals, ["a.jpg": .init(size: 1, mtime: 2, preview: "a.jpg-1.webp"), "b.jpg": .init(size: 1, mtime: 2, preview: nil)],
                                   shoot: shoot)
        try PreviewManifest.record(.finals, ["a.jpg": .init(size: 3, mtime: 4, preview: nil), "b.jpg": .init(size: 1, mtime: 2, preview: nil)],
                                   shoot: shoot)
        var read = PreviewManifest.read(in: dir).finals
        XCTAssertEqual(read["a.jpg"], .init(size: 3, mtime: 4, preview: "a.jpg-1.webp"), "the preview kept, the stamp updated")
        XCTAssertEqual(read["b.jpg"]?.preview, nil)
        try PreviewManifest.record(.finals, ["a.jpg": .init(size: 3, mtime: 4, preview: "a.jpg-2.webp")], shoot: shoot)
        read = PreviewManifest.read(in: dir).finals
        XCTAssertEqual(read["a.jpg"]?.preview, "a.jpg-2.webp", "replaced only by a new preview")
        XCTAssertNil(read["b.jpg"], "a file gone from the folder still leaves it")
    }

    func testThePhotoshootsFeaturedImageIsKeptOnThisMacAndShownWithoutTheCacheOrTheDrive() async throws {
        let library = library()
        let shoot = try photoshoot(library)
        let made = try await fill(shoot, .finals)
        _ = try await fill(shoot, .originals)
        XCTAssertNil(library.setFeatured(.finals("Rooftops-02.jpg"), of: shoot))
        let chosen = try XCTUnwrap(library.photoshoot(shoot.id))
        let preview = try XCTUnwrap(made["Rooftops-02.jpg"])
        XCTAssertEqual(FeaturedImage.card(of: chosen), preview)
        let pinned = try XCTUnwrap(FeaturedSnapshot.pinned(for: chosen.folder))
        XCTAssertTrue(pinned.path.hasPrefix(FeaturedSnapshot.root.path + "/"))
        XCTAssertFalse(pinned.path.hasPrefix(PreviewCache.root.path + "/"), "outside the preview cache, so Clear previews leaves it")
        XCTAssertEqual(try Data(contentsOf: pinned), try Data(contentsOf: preview))

        // The cache gone and both drives unplugged: the card still has its image.
        try fm.moveItem(at: PreviewCache.root, to: root.appending(path: "Previews moved away"))
        try fm.moveItem(at: URL(fileURLWithPath: chosen.record.photoDumpPath), to: root.appending(path: "Unplugged originals"))
        try fm.moveItem(at: finalsFolder(chosen), to: root.appending(path: "Unplugged finals"))
        XCTAssertNil(FeaturedImage.preview(of: chosen))
        XCTAssertEqual(FeaturedImage.card(of: chosen), pinned)

        // A new choice is a new version, and only it is kept.
        try fm.moveItem(at: root.appending(path: "Unplugged finals"), to: finalsFolder(chosen))
        try fm.moveItem(at: root.appending(path: "Previews moved away"), to: PreviewCache.root)
        XCTAssertNil(library.setFeatured(.finals("Rooftops-01.jpg"), of: chosen))
        let rechosen = try XCTUnwrap(library.photoshoot(shoot.id))
        XCTAssertEqual(FeaturedImage.card(of: rechosen), made["Rooftops-01.jpg"])
        let versions = try fm.contentsOfDirectory(atPath: FeaturedSnapshot.folder(for: rechosen.folder).path).filter { !$0.hasPrefix(".") }
        XCTAssertEqual(versions, [try XCTUnwrap(made["Rooftops-01.jpg"]).lastPathComponent])
    }

    func testAFeaturedImageWithNoPreviewGetsOneMadeWhileItsDriveIsOnline() throws {
        let library = library()
        let shoot = try photoshoot(library)
        XCTAssertNil(FeaturedImage.card(of: shoot), "nothing made yet")
        XCTAssertTrue(FeaturedImage.makeMissing(of: shoot))
        let card = try XCTUnwrap(FeaturedImage.card(of: shoot))
        XCTAssertTrue(card.path.hasPrefix(PreviewCache.folder(for: shoot).path + "/"), "made into the preview cache")
        XCTAssertTrue(card.lastPathComponent.hasPrefix("Rooftops-01.jpg-"), "the default: the first final")
        XCTAssertNotNil(FeaturedSnapshot.pinned(for: shoot.folder))
        XCTAssertFalse(FeaturedImage.makeMissing(of: shoot), "nothing more to make")

        try fm.moveItem(at: finalsFolder(shoot), to: root.appending(path: "Unplugged finals"))
        try fm.moveItem(at: URL(fileURLWithPath: shoot.record.photoDumpPath), to: root.appending(path: "Unplugged originals"))
        XCTAssertFalse(FeaturedImage.makeMissing(of: shoot), "never while the drive is offline")
    }

    func testAGallerysCoverIsKeptOnThisMacAndShownWhileItsFolderIsAway() throws {
        let gallery = photography.appending(path: "Fixture Studio/Harbour")
        let cover = gallery.appending(path: "Harbour-01.jpg")
        try jpeg(cover, shade: 0.4)
        XCTAssertNil(FeaturedSnapshot.pinned(for: gallery))
        XCTAssertEqual(FeaturedSnapshot.cover(cover, of: gallery), cover, "the cover itself while it can be read")
        let pinned = try XCTUnwrap(FeaturedSnapshot.pinned(for: gallery))
        XCTAssertEqual(pinned.pathExtension, "webp")
        XCTAssertNotNil(CGImageSourceCreateWithURL(pinned as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })

        try fm.moveItem(at: gallery, to: root.appending(path: "Unplugged gallery"))
        XCTAssertEqual(FeaturedSnapshot.cover(cover, of: gallery), pinned, "the snapshot while the folder is away")
        XCTAssertEqual(FeaturedSnapshot.cover(nil, of: gallery), pinned, "and when the gallery lists no photos")

        try fm.moveItem(at: root.appending(path: "Unplugged gallery"), to: gallery)
        let other = gallery.appending(path: "Harbour-02.jpg")
        try jpeg(other, shade: 0.8)
        XCTAssertEqual(FeaturedSnapshot.cover(other, of: gallery), other)
        let versions = try fm.contentsOfDirectory(atPath: FeaturedSnapshot.folder(for: gallery).path).filter { !$0.hasPrefix(".") }
        XCTAssertEqual(versions.count, 1, "one version kept")
        XCTAssertTrue(versions[0].hasPrefix("Harbour-02.jpg-"))
    }
}
