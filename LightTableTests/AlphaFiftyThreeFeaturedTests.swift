//
//  AlphaFiftyThreeFeaturedTests.swift
//  LightTableTests
//
//  Alpha 53: a photoshoot's featured image is chosen as a gallery's cover is, from a picker on its Settings tab: every
//  image with a preview, finals first, then originals selected for editing, then the other originals, each drawn from
//  the preview cache, so it works with the originals' drive offline. Choosing writes `featured` in photoshoot.json
//  through JSONFile.write (no format change); Use the Default Featured Image removes it. Fake photoshoots in a folder of
//  the test's own; nothing is deleted (a drive "going away" is a move).
//

import ImageIO
import UniformTypeIdentifiers
import XCTest

@MainActor
final class AlphaFiftyThreeFeaturedTests: XCTestCase {
    private var root: URL!
    private var photography: URL!
    private var dump: URL!
    private var savedRoot: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha53Featured-\(UUID().uuidString)", directoryHint: .isDirectory)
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
        // Nothing is removed: the temporary folder is the test run's own.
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

    /// Three originals and two finals, with every preview made as the photoshoot's screen makes them.
    private func photoshoot(_ library: Library) async throws -> (Photoshoot, URL, [String: URL], [String: URL]) {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Rooftops", kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        let working = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        for i in 1...3 { try jpeg(working.appending(path: "2026-11-14/IMG_000\(i).JPG"), shade: CGFloat(i) / 4) }
        let finals = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        for (i, name) in ["Rooftops-01.jpg", "Rooftops-02.jpg"].enumerated() { try jpeg(finals.appending(path: name), shade: 0.1 + CGFloat(i) / 3) }
        return (shoot, working, try await fill(shoot, .originals), try await fill(shoot, .finals))
    }

    private func fill(_ shoot: Photoshoot, _ side: PhotoshootSide) async throws -> [String: URL] {
        let folder = URL(fileURLWithPath: side.stage.folder(of: shoot.record), isDirectory: true)
        let plan = PreviewCache.plan(side, files: side.listing(of: shoot.record).files, listed: folder, shoot: shoot)
        try PreviewManifest.record(side, plan.entries, shoot: shoot)
        let job = PreviewJob()
        job.start(plan.work, side: side, shoot: shoot, concurrency: 2)
        await job.finished()
        return plan.shown.merging(job.made) { a, _ in a }
    }

    private func record(_ shoot: Photoshoot) throws -> [String: Any] {
        try XCTUnwrap(JSONFile.read(shoot.folder.appending(path: PhotoshootRecord.fileName)))
    }

    func testTheChoicesAreFinalsThenPicksThenTheOtherOriginalsEachWithItsPreview() async throws {
        let library = library()
        let (shoot, _, originals, finals) = try await photoshoot(library)
        try await library.setPicked(["2026-11-14/IMG_0003.JPG"], true, stage: .editing, in: shoot)
        let options = FeaturedImage.options(of: shoot)
        XCTAssertEqual(options.map(\.choice), [.finals("Rooftops-01.jpg"), .finals("Rooftops-02.jpg"), .originals("2026-11-14/IMG_0003.JPG"),
                                               .originals("2026-11-14/IMG_0001.JPG"), .originals("2026-11-14/IMG_0002.JPG")])
        XCTAssertEqual(options.map(\.preview), [finals["Rooftops-01.jpg"], finals["Rooftops-02.jpg"], originals["2026-11-14/IMG_0003.JPG"],
                                                originals["2026-11-14/IMG_0001.JPG"], originals["2026-11-14/IMG_0002.JPG"]],
                       "each drawn from the preview cache, never the file itself")
        XCTAssertEqual(options.map(\.name), ["Rooftops-01.jpg", "Rooftops-02.jpg", "IMG_0003.JPG", "IMG_0001.JPG", "IMG_0002.JPG"])
        XCTAssertEqual(options.map(\.side), [.finals, .finals, .originals, .originals, .originals])
    }

    func testChoosingWritesFeaturedThroughTheSafeWriteAndTheDefaultRemovesIt() async throws {
        let library = library()
        let (shoot, _, originals, _) = try await photoshoot(library)
        let before = try record(shoot)
        XCTAssertNil(library.setFeatured(.originals("2026-11-14/IMG_0002.JPG"), of: shoot))
        let after = try record(shoot)
        XCTAssertEqual(after["featured"] as? String, "Originals/2026-11-14/IMG_0002.JPG", "the key alpha 48 already writes")
        XCTAssertEqual(NSDictionary(dictionary: after.filter { $0.key != "featured" }), NSDictionary(dictionary: before), "every other key kept")
        let shootNow = try XCTUnwrap(library.photoshoot(shoot.id))
        XCTAssertEqual(FeaturedImage.preview(of: shootNow), originals["2026-11-14/IMG_0002.JPG"], "the card shows it")
        XCTAssertEqual(FeaturedImage.options(of: shootNow).first(where: \.isCurrent)?.choice, .originals("2026-11-14/IMG_0002.JPG"),
                       "the picker marks the current choice")

        XCTAssertNil(library.setFeatured(nil, of: shootNow))
        XCTAssertNil(try record(shoot)["featured"], "Use the Default Featured Image removes the key")
        XCTAssertEqual(FeaturedImage.options(of: try XCTUnwrap(library.photoshoot(shoot.id))).first(where: \.isCurrent)?.choice,
                       .finals("Rooftops-01.jpg"), "with none chosen, the default (the first final) is the current one")

        // A photoshoot.json from a newer LightTable is never rewritten: the same notice as before, the file as it was.
        let url = shoot.folder.appending(path: PhotoshootRecord.fileName)
        var newer = try record(shoot)
        newer["version"] = PhotoshootRecord.currentVersion + 1
        try JSONSerialization.data(withJSONObject: newer).write(to: url)
        let bytes = try Data(contentsOf: url)
        XCTAssertEqual(library.setFeatured(.finals("Rooftops-02.jpg"), of: shootNow),
                       "The featured image couldn't be recorded: photoshoot.json was written by a newer LightTable, so it was left as it is")
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testTheChoicesAndTheChoiceWorkWithTheOriginalsOffline() async throws {
        let library = library()
        let (shoot, working, originals, _) = try await photoshoot(library)
        try fm.moveItem(at: working, to: dump.appending(path: "Unplugged"))
        guard case .unreachable = Originals.list(shoot.record.photoDumpPath) else { return XCTFail("the originals should be offline") }
        let offline = FeaturedImage.options(of: shoot).filter { $0.side == .originals }
        XCTAssertEqual(offline.map(\.choice), [.originals("2026-11-14/IMG_0001.JPG"), .originals("2026-11-14/IMG_0002.JPG"),
                                               .originals("2026-11-14/IMG_0003.JPG")], "listed from the cache's manifest")
        XCTAssertEqual(offline.map(\.preview), [originals["2026-11-14/IMG_0001.JPG"], originals["2026-11-14/IMG_0002.JPG"],
                                                originals["2026-11-14/IMG_0003.JPG"]])
        XCTAssertNil(library.setFeatured(.originals("2026-11-14/IMG_0003.JPG"), of: shoot))
        XCTAssertEqual(FeaturedImage.preview(of: try XCTUnwrap(library.photoshoot(shoot.id))), originals["2026-11-14/IMG_0003.JPG"],
                       "chosen offline, shown from the cache")
    }

    func testTheWordsAreThePhotoshootsOwn() {
        XCTAssertEqual(PhotoshootWords.chooseFeatured, "Choose Featured Image\u{2026}")
        XCTAssertEqual(PhotoshootWords.defaultFeatured, "Use the Default Featured Image")
        XCTAssertTrue(PhotoshootSettingsContent.actions.contains(PhotoshootWords.chooseFeatured))
    }
}
