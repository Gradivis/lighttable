//
//  ArtemisPreviewsToolTests.swift
//  LightTableTests
//
//  MCP-PREVIEWS: get_previews from Artemis's side of the bridge. A fake photoshoot with finals under a unique temporary
//  folder; the preview cache (PreviewCache.root, already a temporary folder under tests) and Thumbnails' disk cache
//  (moved to a temporary folder here) hold small JPEGs written by the test. Nothing is deleted.
//

import ImageIO
import UniformTypeIdentifiers
import XCTest

@MainActor
final class ArtemisPreviewsToolTests: XCTestCase {
    private var root: URL!
    private var thumbnailsBefore: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableArtemisPreviews/\(UUID().uuidString)", directoryHint: .isDirectory)
        for folder in [root.appending(path: "Photography/Fixture Studio"), root.appending(path: "Bench"), root.appending(path: "Thumbnails")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        thumbnailsBefore = Thumbnails.folder
        Thumbnails.folder = root.appending(path: "Thumbnails", directoryHint: .isDirectory)
    }

    override func tearDown() {
        Thumbnails.folder = thumbnailsBefore
    }

    // MARK: Set-up

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(root.appending(path: "Photography/Fixture Studio"))
        p.photoDumpFolder = FolderRef(root.appending(path: "Bench"))
        registry.update(p)
        return Library(persist: false, showDemo: false, personas: registry, places: StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)")))
    }

    /// "Lisbon Night": Finals with A, B, C, a hidden-flagged H and a dot-named .D; Stock with S.
    private func shoot(_ library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Lisbon Night", kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        XCTAssertFalse(shoot.record.finalsPath.isEmpty)
        let finals = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        let stock = shoot.folder.appending(path: "Stock", directoryHint: .isDirectory)
        for folder in [finals, stock] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        for name in ["A.jpg", "B.jpg", "C.jpg", "H.jpg", ".D.jpg"] { try picture(finals.appending(path: name), 40, 30) }
        var hidden = URLResourceValues()
        hidden.isHidden = true
        var h = finals.appending(path: "H.jpg")
        try h.setResourceValues(hidden)
        XCTAssertEqual(try h.resourceValues(forKeys: [.isHiddenKey]).isHidden, true)
        try picture(stock.appending(path: "S.jpg"), 40, 30)
        return shoot
    }

    private func picture(_ url: URL, _ width: Int, _ height: Int) throws {
        let space = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    /// A finals preview in PreviewCache, under the name PhotoshootView's plan would give it.
    private func cachePreview(_ shoot: Photoshoot, _ name: String, _ width: Int, _ height: Int) throws -> URL {
        let finals = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        let file = finals.appending(path: name)
        let stamp = try XCTUnwrap(PreviewCache.stamp(file))
        let target = PreviewCache.sideFolder(.finals, in: PreviewCache.folder(for: shoot))
            .appending(path: PreviewCache.newName(name, stamp: stamp, digest: PreviewCache.digest(.finals, of: file), ext: "jpg"))
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try picture(target, width, height)
        return target
    }

    private func cacheThumbnail(_ file: URL, _ width: Int, _ height: Int) throws -> URL {
        let target = Thumbnails.folder.appending(path: try XCTUnwrap(Thumbnails.cacheKey(for: file, pixelSize: Thumbnails.pixelSize)) + ".jpg")
        try picture(target, width, height)
        return target
    }

    private func registry(_ library: Library) throws -> ToolRegistry {
        try ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: ArtemisSwitches.Values())).makeRegistry()
    }

    private func ok(_ registry: ToolRegistry, _ a: [String: JSON]) async throws -> JSON {
        XCTAssertEqual(registry.tools["get_previews"]?.mayNeedConfirmation, false)
        guard case let .ok(out) = try await registry.tools["get_previews"]!.run(a) else { XCTFail("asked"); return .null }
        return out
    }

    private func refused(_ registry: ToolRegistry, _ a: [String: JSON]) async -> String? {
        do { _ = try await registry.tools["get_previews"]!.run(a); return nil } catch let error as ToolError { return error.message } catch { return "\(error)" }
    }

    private func item(_ out: JSON, _ name: String) -> JSON? {
        out["items"]?.arrayValue?.first { $0["file"]?.stringValue.map { URL(fileURLWithPath: $0).lastPathComponent == name || $0 == name } ?? false }
    }

    private func cacheFiles() -> Set<String> {
        let roots = [PreviewCache.root, Thumbnails.folder]
        return Set(roots.flatMap { (fm.enumerator(atPath: $0.path)?.allObjects as? [String] ?? []).map { "\($0)" } })
    }

    // MARK: Tests

    func testACachedPreviewIsReturnedWithItsSize() async throws {
        let library = library()
        let shoot = try shoot(library)
        let preview = try cachePreview(shoot, "A.jpg", 160, 120)
        let out = try await ok(try registry(library), ["photoshoot": "Lisbon Night", "items": ["A"]])
        let a = try XCTUnwrap(item(out, "A.jpg"))
        XCTAssertEqual(a["status"], "ok")
        XCTAssertEqual(a["path_of_preview"]?.stringValue, preview.path)
        XCTAssertEqual(a["width"], 160)
        XCTAssertEqual(a["height"], 120)
        XCTAssertEqual(a["source"], "preview cache")
    }

    func testLongEdgePicksAmongCachedSizesOnly() async throws {
        let library = library()
        let shoot = try shoot(library)
        let finals = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        let big = try cachePreview(shoot, "B.jpg", 160, 120)
        let small = try cacheThumbnail(finals.appending(path: "B.jpg"), 72, 54)
        let registry = try registry(library)
        let none = try await ok(registry, ["photoshoot": "Lisbon Night", "items": ["B.jpg"]])
        XCTAssertEqual(item(none, "B.jpg")?["path_of_preview"]?.stringValue, small.path)
        XCTAssertEqual(item(none, "B.jpg")?["source"], "thumbnail cache")
        let hundred = try await ok(registry, ["photoshoot": "Lisbon Night", "items": ["B.jpg"], "long_edge": 100])
        XCTAssertEqual(item(hundred, "B.jpg")?["path_of_preview"]?.stringValue, big.path)
        let huge = try await ok(registry, ["photoshoot": "Lisbon Night", "items": ["B.jpg"], "long_edge": 4000])
        XCTAssertEqual(item(huge, "B.jpg")?["path_of_preview"]?.stringValue, big.path)
    }

    func testAnUncachedFileIsNotCachedAndNothingIsMade() async throws {
        let library = library()
        let shoot = try shoot(library)
        _ = try cachePreview(shoot, "A.jpg", 160, 120)
        let before = cacheFiles()
        let out = try await ok(try registry(library), ["photoshoot": "Lisbon Night", "folder": "Finals"])
        let c = try XCTUnwrap(item(out, "C.jpg"))
        XCTAssertEqual(c["status"], "not_cached")
        XCTAssertEqual(c["path_of_preview"], .null)
        XCTAssertEqual(c["width"], .null)
        XCTAssertEqual(cacheFiles(), before)
    }

    func testAFolderListingRespectsMaxAndIncludesHiddenButNotDotNamed() async throws {
        let library = library()
        _ = try shoot(library)
        let registry = try registry(library)
        let all = try await ok(registry, ["photoshoot": "Lisbon Night", "folder": "Finals"])
        let names = all["items"]?.arrayValue?.compactMap { $0["file"]?.stringValue.map { URL(fileURLWithPath: $0).lastPathComponent } }
        XCTAssertEqual(names, ["A.jpg", "B.jpg", "C.jpg", "H.jpg"])
        XCTAssertEqual(all["total"], 4)
        XCTAssertEqual(all["truncated"], false)
        let two = try await ok(registry, ["photoshoot": "Lisbon Night", "folder": "Finals", "max": 2])
        XCTAssertEqual(two["items"]?.arrayValue?.count, 2)
        XCTAssertEqual(two["total"], 4)
        XCTAssertEqual(two["truncated"], true)
        let stock = try await ok(registry, ["photoshoot": "Lisbon Night", "folder": "stock"])
        XCTAssertEqual(stock["items"]?.arrayValue?.count, 1)
        XCTAssertEqual(item(stock, "S.jpg")?["status"], "not_cached")
        let hidden = try await ok(registry, ["photoshoot": "Lisbon Night", "items": ["H"]])
        XCTAssertEqual(item(hidden, "H.jpg")?["status"], "not_cached")
    }

    func testUnknownShootFileAndFolderAreRefused() async throws {
        let library = library()
        let shoot = try shoot(library)
        let registry = try registry(library)
        let noShoot = await refused(registry, ["photoshoot": "Nowhere", "folder": "Finals"])
        XCTAssertTrue(noShoot?.contains("No photoshoot") == true, noShoot ?? "ran")
        let asks: [[String: JSON]] = [
            ["photoshoot": "Lisbon Night", "folder": "Nope"],
            ["photoshoot": "Lisbon Night", "folder": "V1 Finals"],
            ["photoshoot": "Lisbon Night", "folder": "/tmp"],
            ["photoshoot": "Lisbon Night"],
            ["photoshoot": "Lisbon Night", "folder": "Finals", "items": ["A"]],
            ["photoshoot": "Lisbon Night", "folder": "Finals", "max": 101],
        ]
        for ask in asks {
            let why = await refused(registry, ask)
            XCTAssertNotNil(why, "\(ask)")
        }
        let dot = URL(fileURLWithPath: shoot.record.finalsPath).appending(path: ".D.jpg").path
        let out = try await ok(registry, ["photoshoot": "Lisbon Night", "items": .array(["Z.jpg", "/etc/hosts", .string(dot)])])
        XCTAssertEqual(item(out, "Z.jpg")?["status"], "not_found")
        XCTAssertEqual(item(out, "/etc/hosts")?["status"], "refused")
        XCTAssertEqual(out["items"]?.arrayValue?.last?["status"], "refused")
    }
}
