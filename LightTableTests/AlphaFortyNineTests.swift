//
//  AlphaFortyNineTests.swift
//  LightTableTests
//
//  Alpha 49: the local preview cache. Previews live in LightTable's own cache on this Mac,
//  never in a photoshoot's (iCloud) folder; old previews/ folders are only ever copied from; Batch Delete never trashes
//  a preview under Photography; the grid and Home cards work from the cache while the originals' drive is offline.
//  Every photoshoot, card, cache and file is a fake one in a temporary folder. The one real file used, when present, is
//  the approved CR2 copy at ~/LightTable-samples/lt-raw-sample (read only, never committed).
//

import ImageIO
import UniformTypeIdentifiers
import XCTest

@MainActor
final class AlphaFortyNineTests: XCTestCase {
    private var root: URL!
    private var photography: URL!
    private var dump: URL!
    private var cache: URL!
    private var trashFolder: URL!
    private var savedRoot: URL!
    private var savedDownloaded: ((URL) -> Bool)!
    private let fm = FileManager.default
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha49-\(UUID().uuidString)", directoryHint: .isDirectory)
        photography = root.appending(path: "iCloud/Photography")
        dump = root.appending(path: "Photo Dump Folder")
        cache = root.appending(path: "Application Support/LightTable/Previews")
        trashFolder = root.appending(path: "Test Trash")
        for folder in [photography.appending(path: "Fixture Studio"), photography.appending(path: "Clients"), dump.appending(path: "Clients"), trashFolder!] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        savedRoot = PreviewCache.root
        savedDownloaded = PreviewCache.isDownloaded
        PreviewCache.root = cache
        PreviewCache.forgetKeys()
    }

    override func tearDownWithError() throws {
        PreviewCache.root = savedRoot
        PreviewCache.isDownloaded = savedDownloaded
        PreviewCache.forgetKeys()
        guard let root else { return }
        if let walk = fm.enumerator(atPath: root.path) {
            for case let path as String in walk { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appending(path: path).path) }
        }
        // The unique folder is removed with the run root at bundle end.
    }

    // MARK: Fixtures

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

    private func jpeg(_ url: URL, taken: String = "2026:11:14 10:00:00", shade: CGFloat = 0.5, width: Int = 64, height: Int = 48,
                      thumbnail: Bool = false) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: shade, green: 0.3, blue: 1 - shade, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        var options: [CFString: Any] = [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: taken]]
        if thumbnail { options[kCGImageDestinationEmbedThumbnail] = true }
        CGImageDestinationAddImage(destination, context.makeImage()!, options as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    /// A photoshoot made by New Photoshoot, its folder under the fake Photography and its working copy under the fake
    /// Photo Dump, with `count` originals put in by hand (no originals.json, as a registered existing folder has).
    private func photoshoot(_ library: Library, name: String = "Rooftops", count: Int = 3) throws -> (Photoshoot, URL) {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: name, kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        let working = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        for i in 1...max(count, 1) where count > 0 {
            try jpeg(working.appending(path: "2026-11-14/IMG_000\(i).JPG"), shade: CGFloat(i) / 4)
        }
        return (shoot, working)
    }

    private func listed(_ shoot: Photoshoot, _ side: PhotoshootSide = .originals) -> (files: [URL], folder: URL) {
        let folder = URL(fileURLWithPath: side.stage.folder(of: shoot.record), isDirectory: true)
        return (side.listing(of: shoot.record).files, folder)
    }

    /// Plans the side's previews, records the manifest and runs every piece of work, as the photoshoot's screen does.
    @discardableResult
    private func fill(_ shoot: Photoshoot, _ side: PhotoshootSide = .originals) async throws -> [String: URL] {
        let (files, folder) = listed(shoot, side)
        let plan = PreviewCache.plan(side, files: files, listed: folder, shoot: shoot)
        try PreviewManifest.record(side, plan.entries, shoot: shoot)
        let job = PreviewJob()
        job.start(plan.work, side: side, shoot: shoot, concurrency: 2)
        await job.finished()
        return plan.shown.merging(job.made) { a, _ in a }
    }

    /// Every file under `folder` with its bytes and modification date.
    private func snapshot(_ folder: URL) throws -> [String: String] {
        var out: [String: String] = [:]
        guard let walk = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey]) else { return out }
        for case let url as URL in walk where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            let date = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.timeIntervalSince1970 ?? 0
            out[Ingest.relative(url, in: folder)] = "\(try Data(contentsOf: url).hashValue) \(date)"
        }
        return out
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

    private func source(_ path: String) throws -> String { try String(contentsOf: repo.appending(path: path), encoding: .utf8) }

    // MARK: 1, 2: where the cache is and how it is named

    func testPreviewsGoToTheCacheByTheRecordsIdNeverIntoThePhotoshootsFolder() async throws {
        let (shoot, working) = try photoshoot(library())
        let shown = try await fill(shoot)
        XCTAssertEqual(shown.count, 3)
        let dir = cache.appending(path: shoot.record.id, directoryHint: .isDirectory)
        XCTAssertEqual(PreviewCache.folder(for: shoot).standardizedFileURL, dir.standardizedFileURL)
        let original = working.appending(path: "2026-11-14/IMG_0001.JPG")
        // Alpha 70: new previews are named by PreviewKey.
        let digest = try XCTUnwrap(PreviewCache.digest(.originals, of: original))
        XCTAssertEqual(digest.count, 12)
        XCTAssertEqual(shown["2026-11-14/IMG_0001.JPG"]?.standardizedFileURL,
                       dir.appending(path: "originals/2026-11-14/IMG_0001.JPG-\(digest).webp").standardizedFileURL)
        XCTAssertFalse(fm.fileExists(atPath: shoot.folder.appending(path: Previews.folderName).path), "no previews/ in the photoshoot's folder")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(shown["2026-11-14/IMG_0001.JPG"]! as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.webP.identifier)
    }

    func testAHandWrittenRecordWithNoIdIsKeyedByItsFolderPath() throws {
        let folder = photography.appending(path: "Hand Made")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var record = PhotoshootRecord(json: ["name": "Hand Made", "photoDumpPath": dump.path])
        record.id = ""
        let key = PreviewCache.key(for: Photoshoot(folder: folder, record: record))
        XCTAssertTrue(key.hasPrefix("path-"), key)
        XCTAssertEqual(key, PreviewCache.key(for: Photoshoot(folder: URL(fileURLWithPath: folder.path + "/"), record: record)), "by the standardized path")
        XCTAssertNotEqual(key, PreviewCache.key(for: Photoshoot(folder: photography.appending(path: "Other"), record: record)))
    }

    func testTwoPhotoshootsWithTheSameIdDoNotShareACache() async throws {
        let library = library()
        let (first, _) = try photoshoot(library, name: "First")
        try await fill(first)
        // A copy of the first's folder (same id) pointing at another working copy.
        let copyFolder = photography.appending(path: "Fixture Studio/First copy")
        try fm.createDirectory(at: copyFolder, withIntermediateDirectories: true)
        var record = first.record
        record.photoDumpPath = dump.appending(path: "Elsewhere").path
        try jpeg(dump.appending(path: "Elsewhere/2026-11-14/IMG_0001.JPG"), shade: 0.9)
        let second = Photoshoot(folder: copyFolder, record: record)
        let key = PreviewCache.key(for: second)
        XCTAssertNotEqual(key, PreviewCache.key(for: first))
        XCTAssertTrue(key.hasPrefix(first.record.id + "-"), key)
        XCTAssertEqual(key.count, first.record.id.count + 9, "the id, a dash and 8 hex")
        let shown = try await fill(second)
        XCTAssertTrue(shown.values.allSatisfy { $0.path.contains("/\(key)/") })
        XCTAssertEqual(PreviewCache.key(for: first), first.record.id, "the first keeps its own")
    }

    func testRenamingOrMovingThePhotoshootKeepsItsCache() async throws {
        let (shoot, _) = try photoshoot(library())
        let before = try await fill(shoot)
        XCTAssertEqual(before.count, 3)
        let moved = photography.appending(path: "Fixture Studio/Renamed")
        try fm.moveItem(at: shoot.folder, to: moved)
        let again = Photoshoot(folder: moved, record: shoot.record)
        let (files, folder) = listed(again)
        let plan = PreviewCache.plan(.originals, files: files, listed: folder, shoot: again)
        XCTAssertEqual(plan.work, [], "nothing to make again")
        XCTAssertEqual(plan.shown, before)
    }

    // MARK: 3: the manifest and offline

    func testTheGridListsFromTheManifestWhileTheOriginalsAreOffline() async throws {
        let (shoot, working) = try photoshoot(library())
        let made = try await fill(shoot)
        let manifest = PreviewManifest.read(in: PreviewCache.folder(for: shoot))
        XCTAssertEqual(manifest.photoDumpPath, shoot.record.photoDumpPath)
        XCTAssertEqual(Set(manifest.files(.originals).keys), Set(made.keys))
        XCTAssertTrue(manifest.files(.originals).values.allSatisfy { $0.preview != nil })
        // The drive goes away.
        try fm.moveItem(at: working, to: dump.appending(path: "Unplugged"))
        guard case .unreachable = Originals.list(shoot.record.photoDumpPath) else { return XCTFail("the folder should be unreachable") }
        let offline = PreviewCache.offline(.originals, shoot: shoot)
        XCTAssertEqual(offline.files.map { Originals.key($0, in: working) }, ["2026-11-14/IMG_0001.JPG", "2026-11-14/IMG_0002.JPG", "2026-11-14/IMG_0003.JPG"])
        XCTAssertEqual(offline.previews, made)
        XCTAssertEqual(PreviewCache.offlineNote, "The drive with the originals is offline, preview only")
    }

    func testTheFeaturedImageComesFromTheCacheOnlineAndOffline() async throws {
        let (shoot, working) = try photoshoot(library())
        XCTAssertNil(FeaturedImage.preview(of: shoot), "no preview yet: the placeholder, never the original")
        let made = try await fill(shoot)
        XCTAssertNotNil(made["2026-11-14/IMG_0001.JPG"])
        XCTAssertEqual(FeaturedImage.preview(of: shoot), made["2026-11-14/IMG_0001.JPG"])
        try fm.moveItem(at: working, to: dump.appending(path: "Unplugged"))
        XCTAssertEqual(FeaturedImage.preview(of: shoot), made["2026-11-14/IMG_0001.JPG"], "offline, from the manifest")
    }

    func testAChangedOriginalGetsANewPreviewAndTheOldOneStays() async throws {
        let (shoot, working) = try photoshoot(library())
        let first = try await fill(shoot)
        let original = working.appending(path: "2026-11-14/IMG_0002.JPG")
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: original.path)
        let second = try await fill(shoot)
        let old = try XCTUnwrap(first["2026-11-14/IMG_0002.JPG"]), new = try XCTUnwrap(second["2026-11-14/IMG_0002.JPG"])
        XCTAssertNotEqual(old, new)
        XCTAssertTrue(fm.fileExists(atPath: old.path), "never deleted by itself")
        XCTAssertTrue(fm.fileExists(atPath: new.path))
        XCTAssertEqual(second["2026-11-14/IMG_0001.JPG"], first["2026-11-14/IMG_0001.JPG"], "the others unchanged")
    }

    // MARK: Seeding from the old previews/ folders

    func testSeedingCopiesOldPreviewsByteForByteAndLeavesThemUntouched() async throws {
        let library = library()
        let (shoot, working) = try photoshoot(library, count: 0)
        let card = root.appending(path: "Fake Card/DCIM/100TEST")
        try jpeg(card.appending(path: "IMG_0001.JPG"))
        try jpeg(card.appending(path: "IMG_0002.JPG"), shade: 0.9)
        XCTAssertEqual(Ingest.run(Ingest.candidates(in: card), from: card, into: shoot).copied.count, 2)
        // Old previews as an earlier LightTable left them, one WebP and one JPEG, with made-up bytes to prove a copy.
        let index = OriginalsIndex.read(in: shoot.folder)
        let one = try XCTUnwrap(index["2026-11-14/IMG_0001.JPG"]), two = try XCTUnwrap(index["2026-11-14/IMG_0002.JPG"])
        let oldWebP = Previews.file(for: one, in: shoot.folder)
        let oldJPEG = Previews.file(for: two, in: shoot.folder).deletingPathExtension().appendingPathExtension("jpg")
        try fm.createDirectory(at: oldWebP.deletingLastPathComponent(), withIntermediateDirectories: true)
        let webpBytes = Data("old webp preview".utf8), jpegBytes = Data("old jpeg preview".utf8)
        try webpBytes.write(to: oldWebP)
        try jpegBytes.write(to: oldJPEG)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: oldWebP.path)
        let before = try snapshot(shoot.folder.appending(path: Previews.folderName))
        // Ingest made new previews in the cache already; take them away so the seed is what fills it.
        try? fm.removeItem(at: cache)
        PreviewCache.forgetKeys()

        let shown = try await fill(shoot)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(shown["2026-11-14/IMG_0001.JPG"])), webpBytes)
        XCTAssertEqual(shown["2026-11-14/IMG_0001.JPG"]?.pathExtension, "webp")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(shown["2026-11-14/IMG_0002.JPG"])), jpegBytes)
        XCTAssertEqual(shown["2026-11-14/IMG_0002.JPG"]?.pathExtension, "jpg", "an old JPEG stays a JPEG")
        XCTAssertEqual(try snapshot(shoot.folder.appending(path: Previews.folderName)), before, "the old files: same bytes, same dates")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: working.appending(path: "2026-11-14").path).sorted(), ["IMG_0001.JPG", "IMG_0002.JPG"])
    }

    func testAnOldPreviewICloudHasNotDownloadedIsMadeAgainNotCopied() async throws {
        let (shoot, _) = try photoshoot(library(), count: 0)
        let card = root.appending(path: "Fake Card/DCIM/100TEST")
        try jpeg(card.appending(path: "IMG_0001.JPG"))
        _ = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot)
        let entry = try XCTUnwrap(OriginalsIndex.read(in: shoot.folder)["2026-11-14/IMG_0001.JPG"])
        let old = Previews.file(for: entry, in: shoot.folder)
        try fm.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("a placeholder iCloud has not downloaded".utf8).write(to: old)
        try? fm.removeItem(at: cache)
        PreviewCache.forgetKeys()
        var asked: [URL] = []
        // Only the old preview is a placeholder; the original itself is downloaded.
        let previews = shoot.folder.appending(path: Previews.folderName).path
        PreviewCache.isDownloaded = { url in
            guard url.path.hasPrefix(previews) else { return true }
            asked.append(url)
            return false
        }
        let shown = try await fill(shoot)
        let made = try XCTUnwrap(shown["2026-11-14/IMG_0001.JPG"])
        XCTAssertFalse(asked.isEmpty, "the old preview was looked at")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(made as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.webP.identifier, "made from the original")
    }

    // MARK: 6: the job

    func testTheJobMakesVisibleTilesFirstThenPathOrderAndStops() async throws {
        let (shoot, _) = try photoshoot(library(), count: 6)
        let (files, folder) = listed(shoot)
        let plan = PreviewCache.plan(.originals, files: files, listed: folder, shoot: shoot)
        XCTAssertEqual(plan.work.count, 6)
        let job = PreviewJob()
        job.visible = ["2026-11-14/IMG_0005.JPG"]
        var order: [String] = []
        job.observer = { order.append($0) }
        job.start(plan.work, side: .originals, shoot: shoot, concurrency: 1)
        XCTAssertEqual(job.line, "Making previews 1 of 6")
        await job.finished()
        XCTAssertEqual(order.first, "2026-11-14/IMG_0005.JPG", "the visible tile first")
        XCTAssertEqual(Array(order.dropFirst()), ["2026-11-14/IMG_0001.JPG", "2026-11-14/IMG_0002.JPG", "2026-11-14/IMG_0003.JPG",
                                                  "2026-11-14/IMG_0004.JPG", "2026-11-14/IMG_0006.JPG"])
        XCTAssertNil(job.line)

        // Stop, checked between files.
        try? fm.removeItem(at: cache)
        PreviewCache.forgetKeys()
        let again = PreviewCache.plan(.originals, files: files, listed: folder, shoot: shoot)
        let stopping = PreviewJob()
        stopping.observer = { _ in if stopping.done == 2 { stopping.stop() } }
        stopping.start(again.work, side: .originals, shoot: shoot, concurrency: 1)
        await stopping.finished()
        XCTAssertEqual(stopping.done, 2)
        XCTAssertFalse(stopping.running)
    }

    func testStartingAgainWhileRunningAddsOnlyNewWork() async throws {
        let (shoot, _) = try photoshoot(library(), count: 4)
        let (files, folder) = listed(shoot)
        let plan = PreviewCache.plan(.originals, files: files, listed: folder, shoot: shoot)
        let job = PreviewJob()
        job.start(Array(plan.work.prefix(3)), side: .originals, shoot: shoot, concurrency: 1)
        job.start(plan.work, side: .originals, shoot: shoot, concurrency: 1)
        XCTAssertEqual(job.total, 4, "one job, the same work never twice")
        await job.finished()
        XCTAssertEqual(job.done, 4)
    }

    func testThreeAtATimeOverANetworkVolumeHalfTheCoresOnALocalOne() {
        XCTAssertEqual(PreviewJob.concurrency(local: false), 3)
        // Combined pass F: a quarter of the cores, at most 4 (was half).
        XCTAssertEqual(PreviewJob.concurrency(local: true), min(4, max(1, ProcessInfo.processInfo.activeProcessorCount / 4)))
    }

    // 208-D3 removed the navigation check's fixed-slot list; 210-B2's reachability check does not hold slot positions.
    func testTheProgressSlotIsAlwaysThere() throws {
        let view = try source("LightTable/Views/PhotoshootView.swift")
        XCTAssertTrue(view.contains(".navigationTag(\"photoshoot.previewStatus\")"))
        XCTAssertEqual(PreviewJob.stopLabel, "Stop")
        XCTAssertEqual(PreviewCache.offlineLine, "Originals offline")
    }

    // MARK: Decoding: the camera's embedded JPEG first

    func testASmallEmbeddedThumbnailIsNotUsedTheImageIsDevelopedInstead() throws {
        let file = root.appending(path: "Big with thumbnail.jpg")
        try jpeg(file, width: 3000, height: 2000, thumbnail: true)
        let made = try XCTUnwrap(PreviewCache.image(file))
        XCTAssertFalse(made.embedded, "the embedded thumbnail is far under 1600")
        XCTAssertEqual(max(made.image.width, made.image.height), 1600)
    }

    func testTheRealCR2UsesItsEmbeddedJPEG() throws {
        let path = ProcessInfo.processInfo.environment["LT_RAW_SAMPLE"]
            ?? TestSamples.folder + "/lt-raw-sample/5DM39758.CR2"
        try XCTSkipUnless(fm.fileExists(atPath: path), "no CR2 sample on this Mac")
        let url = URL(fileURLWithPath: path)
        let clock = ContinuousClock()
        var made: (image: CGImage, embedded: Bool)?
        let fast = clock.measure { made = PreviewCache.image(url) }
        let embedded = try XCTUnwrap(made)
        XCTAssertTrue(embedded.embedded)
        XCTAssertEqual(max(embedded.image.width, embedded.image.height), 1600)
        var developed: CGImage?
        let slow = clock.measure { developed = PreviewCache.developed(url) }
        let full = try XCTUnwrap(developed)
        let fastBytes = Previews.webp(embedded.image)?.count ?? 0, slowBytes = Previews.webp(full)?.count ?? 0
        // What alpha 38 to 48 asked ImageIO for (a thumbnail "from the image always"), for comparison.
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary))
        var always: CGImage?
        let before = clock.measure {
            always = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                                     kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary)
        }
        let alwaysBytes = always.flatMap(Previews.webp)?.count ?? 0
        let size = (try? fm.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
        print("LT49 CR2 measure (\(size) bytes): embedded \(fast) \(embedded.image.width)x\(embedded.image.height) webp \(fastBytes) bytes; full raw develop \(slow) \(full.width)x\(full.height) webp \(slowBytes) bytes; alpha 48 thumbnail-always \(before) webp \(alwaysBytes) bytes")
        XCTAssertNotEqual(fastBytes, slowBytes, "the develop is a different picture from the camera's JPEG")
    }

    // MARK: 9: one cache per tile

    func testCachePreviewsAreNotCopiedIntoTheThumbnailsCache() {
        XCTAssertFalse(Thumbnails.keepsOnDisk(cache.appending(path: "x/originals/a.JPG-0123456789ab.webp")))
        XCTAssertTrue(Thumbnails.keepsOnDisk(photography.appending(path: "Fixture Studio/Gallery/IMG_0001.jpg")))
    }

    // MARK: Clear previews

    func testClearRemovesOnlyFilesInsideTheCacheRootAndNeverFollowsALink() async throws {
        let (shoot, _) = try photoshoot(library())
        try await fill(shoot)
        let outside = root.appending(path: "Outside")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("keep me".utf8).write(to: outside.appending(path: "precious.jpg"))
        try fm.createSymbolicLink(at: cache.appending(path: "link-to-outside"), withDestinationURL: outside)
        try fm.createSymbolicLink(at: cache.appending(path: "file-link.jpg"), withDestinationURL: outside.appending(path: "precious.jpg"))
        let usage = PreviewCache.usage(root: cache)
        XCTAssertGreaterThanOrEqual(usage.files, 4, "three previews and the manifest")
        XCTAssertGreaterThan(usage.bytes, 0)

        let outcome = PreviewCache.clear(root: cache)
        XCTAssertGreaterThanOrEqual(outcome.removed, 4)
        XCTAssertEqual(Set(outcome.refused.map(\.name)), ["link-to-outside", "file-link.jpg"])
        XCTAssertEqual(try String(contentsOf: outside.appending(path: "precious.jpg"), encoding: .utf8), "keep me")
        XCTAssertEqual(PreviewCache.usage(root: cache).files, 0, "nothing of the cache's own left")
        XCTAssertTrue(fm.fileExists(atPath: shoot.folder.appending(path: PhotoshootRecord.fileName).path))
        // A root that is not a Previews cache is refused outright.
        let refused = PreviewCache.clear(root: outside)
        XCTAssertEqual(refused.removed, 0)
        XCTAssertTrue(fm.fileExists(atPath: outside.appending(path: "precious.jpg").path))
    }

    /// S3a follow-up: a developed preview's hidden temp file left by a force-quit is the cache's own file and goes too.
    func testClearAlsoRemovesAStaleHiddenTempFileInTheDevelopedFolder() async throws {
        let (shoot, _) = try photoshoot(library())
        try await fill(shoot)
        let developed = cache.appending(path: "developed", directoryHint: .isDirectory)
        try fm.createDirectory(at: developed, withIntermediateDirectories: true)
        let stale = developed.appending(path: ".IMG_0001-lighttable-1a2b3c4d.jpg")
        try Data("half a picture".utf8).write(to: stale)
        XCTAssertTrue(fm.fileExists(atPath: stale.path))
        _ = PreviewCache.clear(root: cache)
        XCTAssertFalse(fm.fileExists(atPath: stale.path), "the stale hidden temp file is gone")
        XCTAssertFalse(fm.fileExists(atPath: developed.path), "and so is the emptied developed folder")
    }

    // MARK: Batch Delete and the photoshoot's folder

    func testBatchDeleteLeavesEverythingUnderPhotographyAsItWas() async throws {
        let library = library()
        // Here the working copy is under Photography too, so the run's one allowed move is the checked original.
        let (shoot, working) = try photoshoot(library)
        try await fill(shoot)
        let old = shoot.folder.appending(path: "previews/2026-11-14/IMG_0001.JPG-0123456789ab.webp")
        try fm.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("an old preview".utf8).write(to: old)
        try fm.createDirectory(at: photography.appending(path: "Working"), withIntermediateDirectories: true)
        try fm.moveItem(at: working, to: photography.appending(path: "Working/Rooftops"))
        var record = shoot.record
        record.photoDumpPath = photography.appending(path: "Working/Rooftops").path
        let moved = Photoshoot(folder: shoot.folder, record: record)
        let before = try snapshot(photography)
        let trash = TestTrash(trashFolder)
        let group = try XCTUnwrap(CheckedDelete.plan(["2026-11-14/IMG_0001.JPG"], in: moved, picks: [], protected: []))
        let outcome = BatchDelete.run([group], excluding: [], protected: [], trash: trash.handler())
        XCTAssertEqual(outcome.moved, 1)
        XCTAssertEqual(trash.given.map(\.lastPathComponent), ["IMG_0001.JPG"], "the checked original only")
        var after = try snapshot(photography)
        var expected = before
        expected["Working/Rooftops/2026-11-14/IMG_0001.JPG"] = nil
        // The flag and the removed mark are records the run has always written.
        for record in [PhotoshootPicks.fileName, OriginalsIndex.fileName] {
            let path = Ingest.relative(moved.folder.appending(path: record), in: photography)
            after[path] = nil
            expected[path] = nil
        }
        XCTAssertEqual(after, expected)
        XCTAssertTrue(fm.fileExists(atPath: old.path), "the old preview stays")
        XCTAssertFalse(try source("LightTable/Model/BatchDelete.swift").contains("Previews."), "Batch Delete has no preview handling at all")
    }

    func testOnlyRecordFilesAreEverWrittenInThePhotoshootsFolder() async throws {
        let library = library()
        let (shoot, _) = try photoshoot(library, count: 0)
        let card = root.appending(path: "Fake Card/DCIM/100TEST")
        for i in 1...3 { try jpeg(card.appending(path: "IMG_000\(i).JPG"), shade: CGFloat(i) / 4) }
        XCTAssertEqual(Ingest.run(Ingest.candidates(in: card), from: card, into: shoot).copied.count, 3)
        try await fill(shoot)
        try await fill(shoot)
        let finals = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        try jpeg(finals.appending(path: "IMG_0001.jpg"))
        try await fill(shoot, .finals)
        _ = try PhotoshootPicks.flag(["2026-11-14/IMG_0002.JPG"], flagged: true, in: shoot.folder, photoshoot: shoot.record.id,
                                     originals: shoot.record.photoDumpPath)
        let groups = BatchDelete.plan([shoot], flags: { _ in ["2026-11-14/IMG_0002.JPG"] }, picks: { _ in [] })
        let outcome = BatchDelete.run(groups, excluding: [], protected: [], trash: TestTrash(trashFolder).handler())
        XCTAssertEqual(outcome.moved, 1)

        let allowed: Set<String> = [PhotoshootRecord.fileName, PhotoshootPicks.fileName, OriginalsIndex.fileName, FinalsRecord.fileName,
                                    "gallery.json", "lightroom-handoff.txt", IngestJournal.fileName,
                                    // Alpha 51: the Lightroom catalogue folder New Photoshoot makes, empty until he makes a catalog there.
                                    "Catalogue", "Catalogue/Lightroom", BackupIndex.fileName,
                                    // Alpha 62: the empty Collages folder New Photoshoot makes.
                                    "Collages",
                                    // The Videos folder pass: the empty Videos folder beside it, and the Videos folder's index.
                                    VideosFolder.folderName, VideosIndex.fileName]
        var found: [String] = []
        let walk = try XCTUnwrap(fm.enumerator(atPath: shoot.folder.path))
        for case let path as String in walk {
            var isFolder: ObjCBool = false
            fm.fileExists(atPath: shoot.folder.appending(path: path).path, isDirectory: &isFolder)
            // The Finals folder is the photoshoot's own; what is in it is the person's (the final made above).
            if path == "Finals" || path.hasPrefix("Finals/") { continue }
            found.append(path)
        }
        XCTAssertEqual(Set(found).subtracting(allowed), [], "only LightTable's records in the photoshoot's folder")
    }

    // MARK: Review fixes (alpha 49 review)

    /// Must-fix 1: a cache folder that is a link (to a bigger drive, or into Photography) is never cleared through.
    func testClearRefusesASymlinkedCacheRootAndDeletesNothing() throws {
        let target = root.appending(path: "Somewhere else", directoryHint: .isDirectory)
        try fm.createDirectory(at: target.appending(path: "x/originals"), withIntermediateDirectories: true)
        try Data("sentinel".utf8).write(to: target.appending(path: "x/originals/sentinel.webp"))
        let linked = root.appending(path: "Linked Support/LightTable/Previews", directoryHint: .isDirectory)
        try fm.createDirectory(at: linked.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: linked, withDestinationURL: target)
        PreviewCache.root = linked
        let outcome = PreviewCache.clear()
        XCTAssertEqual(outcome.removed, 0)
        XCTAssertNotNil(outcome.refusal)
        XCTAssertTrue(outcome.refusal?.contains("link") ?? false, outcome.refusal ?? "")
        XCTAssertEqual(try String(contentsOf: target.appending(path: "x/originals/sentinel.webp"), encoding: .utf8), "sentinel")

        // A link one level up (the LightTable folder) is refused the same way.
        let realParent = root.appending(path: "Real parent", directoryHint: .isDirectory)
        try fm.createDirectory(at: realParent.appending(path: "Previews/x"), withIntermediateDirectories: true)
        try Data("sentinel".utf8).write(to: realParent.appending(path: "Previews/x/keep.webp"))
        let support = root.appending(path: "Support Two", directoryHint: .isDirectory)
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: support.appending(path: "LightTable"), withDestinationURL: realParent)
        PreviewCache.root = support.appending(path: "LightTable/Previews", directoryHint: .isDirectory)
        XCTAssertNotNil(PreviewCache.clear().refusal)
        XCTAssertTrue(fm.fileExists(atPath: realParent.appending(path: "Previews/x/keep.webp").path))

        // A root other than the cache's own is refused, with a sentence.
        PreviewCache.root = cache
        XCTAssertNotNil(PreviewCache.clear(root: target).refusal)
        XCTAssertTrue(fm.fileExists(atPath: target.appending(path: "x/originals/sentinel.webp").path))
    }

    /// Should-fix 2: a second photoshoot with the same id never shows (or acts on) the first's manifest.
    func testASecondPhotoshootWithTheSameIdNeverShowsTheFirstsPreviews() async throws {
        let library = library()
        let (first, _) = try photoshoot(library, name: "First")
        let copyFolder = photography.appending(path: "Fixture Studio/First copy")
        try fm.createDirectory(at: copyFolder, withIntermediateDirectories: true)
        var record = first.record
        record.photoDumpPath = dump.appending(path: "Elsewhere").path
        let second = Photoshoot(folder: copyFolder, record: record)
        // Asked before either has a manifest: it may say `<id>` now, but must not keep saying it.
        XCTAssertEqual(PreviewCache.key(for: second), first.record.id)
        try await fill(first)
        XCTAssertNotEqual(PreviewCache.key(for: second), first.record.id, "re-resolved once the first claimed the id")
        // The second's working copy is offline (it never existed): nothing of the first's may show.
        let offline = PreviewCache.offline(.originals, shoot: second)
        XCTAssertEqual(offline.files, [])
        XCTAssertEqual(offline.previews, [:])
        // Even read straight from the first's folder, a manifest for another working copy is ignored.
        XCTAssertEqual(PreviewCache.offline(.originals, shoot: second, in: PreviewCache.folder(for: first)).files, [])
        XCTAssertThrowsError(try PreviewManifest.record(.originals, [:], photoshoot: record.id, folder: copyFolder.path, photoDumpPath: record.photoDumpPath,
                                                        finalsPath: record.finalsPath, in: PreviewCache.folder(for: first)),
                             "never written over another working copy's manifest")
    }

    /// Should-fix 3: an original iCloud has not downloaded is never read to make a preview.
    func testICloudPlaceholderOriginalsAreNotReadInBulk() async throws {
        let (shoot, working) = try photoshoot(library())
        let placeholder = working.appending(path: "2026-11-14/IMG_0002.JPG").path
        var asked: [String] = []
        PreviewCache.isDownloaded = { url in
            asked.append(url.path)
            return url.path != placeholder
        }
        let (files, folder) = listed(shoot)
        let plan = PreviewCache.plan(.originals, files: files, listed: folder, shoot: shoot)
        let job = PreviewJob()
        // One at a time: the stand-in records what it is asked.
        job.start(plan.work, side: .originals, shoot: shoot, concurrency: 1)
        await job.finished()
        XCTAssertEqual(Set(job.made.keys), ["2026-11-14/IMG_0001.JPG", "2026-11-14/IMG_0003.JPG"])
        XCTAssertEqual(job.notDownloaded, ["2026-11-14/IMG_0002.JPG"])
        XCTAssertEqual(job.failed, [], "not a failure: made later, once it is downloaded")
        XCTAssertTrue(asked.contains(placeholder))
        XCTAssertEqual(PreviewCache.notDownloadedNote, "Not downloaded from iCloud yet")
        XCTAssertNil(PreviewCache.make(try XCTUnwrap(plan.work.first { $0.key == "2026-11-14/IMG_0002.JPG" })))
    }

    /// Should-fix 4: the manifest is never written through a key folder that links out of the cache.
    func testTheManifestIsNeverWrittenThroughALinkedKeyFolder() throws {
        let (shoot, _) = try photoshoot(library())
        let outside = root.appending(path: "Outside the cache", directoryHint: .isDirectory)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: cache.appending(path: shoot.record.id), withDestinationURL: outside)
        let entry = PreviewManifest.Entry(size: 1, mtime: 1, preview: nil)
        XCTAssertThrowsError(try PreviewManifest.record(.originals, ["a.JPG": entry], shoot: shoot))
        XCTAssertThrowsError(try PreviewManifest.setPreviews(.originals, ["a.JPG": "a.webp"], in: PreviewCache.folder(for: shoot)))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: outside.path), [])
    }

    /// Should-fix 8: a manifest from a newer LightTable is not used offline, and never written.
    func testANewerManifestIsNotUsedOffline() async throws {
        let (shoot, working) = try photoshoot(library())
        try await fill(shoot)
        let url = PreviewManifest.url(in: PreviewCache.folder(for: shoot))
        var json = try XCTUnwrap(JSONFile.read(url))
        json["version"] = 2
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        try fm.moveItem(at: working, to: dump.appending(path: "Unplugged"))
        XCTAssertTrue(PreviewManifest.read(in: PreviewCache.folder(for: shoot)).newer)
        XCTAssertEqual(PreviewCache.offline(.originals, shoot: shoot).files, [])
        XCTAssertEqual(PreviewManifest.newerNote, "The preview list is from a newer LightTable")
    }

    /// Should-fix 7: a cancelled reload never starts the job.
    func testAReloadChecksForCancellationBeforeStartingTheJob() throws {
        let view = try source("LightTable/Views/PhotoshootView.swift")
        // REJ-2 put a comment and the Rejected filter's merge between the guard and the previews assignment.
        XCTAssertTrue(view.contains("guard side == self.side, !Task.isCancelled else { return }\n        // REJ-2: the Rejected filter's plan adds its previews to the others' instead of dropping them.\n        previews = rejectedOnly ? previews.merging(plan.shown) { $1 } : plan.shown"))
    }
}
