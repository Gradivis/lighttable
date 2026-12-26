//
//  MobileMirrorTests.swift
//  LightTableTests
//
//  MOBILE-SHOOTS (Mac half): the one-way mirror of every photoshoot's previews to `.MobileMirror/` for LightTable on
//  iPhone. Every photoshoot, preview and mirror is a synthetic one in a temporary folder; no real photo is read.
//

import ImageIO
import UniformTypeIdentifiers
import XCTest

final class MobileMirrorTests: XCTestCase {
    private var root: URL!
    private var mirror: URL!
    private var savedRoot: URL!
    private var savedDownloaded: ((URL) -> Bool)!
    private var savedMemoryShort: (() -> Bool)!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let base = fm.testTemporaryDirectory.appending(path: "LightTableMobileMirror-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        // By its real path: the mirror refuses a folder reached through a link, and /var is one.
        root = URL(fileURLWithPath: try XCTUnwrap(PreviewCache.real(base.path)), isDirectory: true)
        mirror = root.appending(path: "iCloud/Photography/\(MobileMirror.folderName)", directoryHint: .isDirectory)
        try fm.createDirectory(at: mirror.deletingLastPathComponent(), withIntermediateDirectories: true)
        savedRoot = PreviewCache.root
        savedDownloaded = PreviewCache.isDownloaded
        PreviewCache.root = root.appending(path: "Application Support/LightTable/Previews", directoryHint: .isDirectory)
        PreviewCache.isDownloaded = { _ in true }
        PreviewCache.forgetKeys()
        savedMemoryShort = MobileMirror.memoryShort
        MobileMirror.memoryShort = { false }
    }

    override func tearDownWithError() throws {
        MobileMirror.memoryShort = savedMemoryShort
        PreviewCache.root = savedRoot
        PreviewCache.isDownloaded = savedDownloaded
        PreviewCache.forgetKeys()
    }

    // MARK: Fixtures

    private func jpeg(_ url: URL, shade: CGFloat = 0.5) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: shade, green: 0.3, blue: 1 - shade, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private let lightCraftEdit = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:lc="http://ns.lightcraft.app/lc/1.0/"><lc:settings>{"version":1,"process":8,"light":{"exposure":0.7}}</lc:settings></rdf:Description></rdf:RDF></x:xmpmeta>
        """

    /// A photoshoot with its own folder, an Originals folder (`photoDumpPath`) and a Finals folder.
    private func photoshoot(_ id: String, name: String, persona: String, originals: [String], finals: [String]) throws -> Photoshoot {
        let folder = root.appending(path: "Photoshoots/\(name)", directoryHint: .isDirectory)
        let work = root.appending(path: "Workbench/\(name)", directoryHint: .isDirectory)
        let finalsFolder = folder.appending(path: "Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        try fm.createDirectory(at: finalsFolder, withIntermediateDirectories: true)
        for (i, path) in originals.enumerated() { try jpeg(work.appending(path: path), shade: 0.1 * CGFloat(i)) }
        for (i, path) in finals.enumerated() { try jpeg(finalsFolder.appending(path: path), shade: 0.9 - 0.1 * CGFloat(i)) }
        let record = PhotoshootRecord(id: id, name: name, kind: .portfolio, persona: persona, client: nil, created: Date(timeIntervalSince1970: 1_790_000_000),
                                      finalsPath: finalsFolder.path, photoDumpPath: work.path, backups: [], galleries: [])
        return Photoshoot(folder: folder, record: record)
    }

    private func json(_ url: URL) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any], url.lastPathComponent)
    }

    private func files(_ folder: URL) -> [String] {
        ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    private let personas = [Persona(id: "fx", name: "Fixture Studio"), { var p = Persona(id: "example", name: "Example"); p.isExample = true; return p }()]

    private func export(_ shoots: [Photoshoot], unreadable: Set<String> = [], holdRemovals: Bool = false,
                        makeLimit: Int = MobileMirror.makeLimit) -> MobileMirror.Outcome {
        MobileMirror.export(personas: personas, photoshoots: shoots, sort: .name, pins: [], to: mirror, unreadable: unreadable,
                            holdRemovals: holdRemovals, makeLimit: makeLimit)
    }

    private func indexIDs() throws -> [String] {
        try XCTUnwrap(try json(mirror.appending(path: MobileMirror.indexName))["photoshoots"] as? [[String: Any]]).compactMap { $0["id"] as? String }
    }

    // MARK: The whole cycle

    func testLayoutOrderEditedIncrementalAndRemovals() throws {
        let alpha = try photoshoot("shoot-a", name: "Alpha", persona: "fx", originals: ["b.jpg", "a.jpg", "2026-11-15/c.jpg"], finals: ["f2.jpg", "f1.jpg"])
        let beta = try photoshoot("shoot-b", name: "Beta", persona: "fx", originals: ["x.jpg"], finals: [])
        let example = try photoshoot("shoot-e", name: "Example One", persona: "example", originals: ["e.jpg"], finals: [])

        // a.jpg carries a LightCraft edit with its developed preview already in the cache: that one is mirrored.
        let work = URL(fileURLWithPath: alpha.record.photoDumpPath, isDirectory: true)
        let edited = work.appending(path: "a.jpg")
        try Data(lightCraftEdit.utf8).write(to: edited.deletingPathExtension().appendingPathExtension("xmp"))
        let entry = try XCTUnwrap(DevelopedOriginals.entry(of: edited, key: "a.jpg", in: PreviewCache.folder(for: alpha)))
        guard case let .needsRender(developed)? = entry.state else { return XCTFail("the fixture's developed preview should be missing") }
        try jpeg(developed, shade: 0.99)

        // Something beside the mirror that must never be touched.
        let outside = mirror.deletingLastPathComponent().appending(path: "keep.txt")
        try Data("keep".utf8).write(to: outside)

        // First run: nothing was cached for the plain previews, so they are made through the preview cache.
        let first = export([beta, example, alpha])
        XCTAssertNil(first.refusal)
        XCTAssertEqual(first.exported, 2)
        XCTAssertEqual(first.copied, 3 + 2 + 1)

        let index = try json(mirror.appending(path: MobileMirror.indexName))
        XCTAssertEqual(index["version"] as? Int, 1)
        XCTAssertNotNil(index["generated"] as? String)
        let personaList = try XCTUnwrap(index["personas"] as? [[String: Any]])
        XCTAssertEqual(personaList.map { $0["id"] as? String }, ["fx"], "example personas are left out")
        XCTAssertEqual(personaList.first?["name"] as? String, "Fixture Studio")
        let shoots = try XCTUnwrap(index["photoshoots"] as? [[String: Any]])
        XCTAssertEqual(shoots.map { $0["id"] as? String }, ["shoot-a", "shoot-b"], "Home's order (by name here); the example's photoshoot left out")
        let a = shoots[0]
        XCTAssertEqual(a["name"] as? String, "Alpha")
        XCTAssertEqual(a["persona"] as? String, "fx")
        XCTAssertEqual(a["kind"] as? String, GalleryType.portfolio.rawValue)
        XCTAssertNotNil(a["created"] as? String)
        XCTAssertEqual(a["originals"] as? Int, 3)
        XCTAssertEqual(a["finals"] as? Int, 2)
        XCTAssertFalse((a["stamp"] as? String ?? "").isEmpty)
        let indexCover = try XCTUnwrap(a["cover"] as? String)
        XCTAssertTrue(indexCover.hasPrefix("fx/shoot-a/finals/"), indexCover)
        XCTAssertTrue(fm.fileExists(atPath: mirror.appending(path: indexCover).path))

        let alphaDir = mirror.appending(path: "fx/shoot-a", directoryHint: .isDirectory)
        let manifest = try json(alphaDir.appending(path: MobileMirror.manifestName))
        XCTAssertEqual(manifest["version"] as? Int, 1)
        XCTAssertEqual(manifest["id"] as? String, "shoot-a")
        XCTAssertEqual(manifest["name"] as? String, "Alpha")
        XCTAssertEqual(manifest["persona"] as? String, "fx")
        let originals = try XCTUnwrap(manifest["originals"] as? [[String: Any]])
        XCTAssertEqual(originals.map { $0["name"] as? String }, ["2026-11-15/c.jpg", "a.jpg", "b.jpg"], "the grid's order")
        XCTAssertEqual(originals.map { $0["edited"] as? Bool }, [false, true, false])
        let finals = try XCTUnwrap(manifest["finals"] as? [[String: Any]])
        XCTAssertEqual(finals.map { $0["name"] as? String }, ["f1.jpg", "f2.jpg"])
        for item in originals + finals {
            let file = try XCTUnwrap(item["file"] as? String)
            XCTAssertTrue(file.hasPrefix("originals/") || file.hasPrefix("finals/"), file)
            XCTAssertEqual(file.split(separator: "/").count, 2, "flat inside its side's folder: \(file)")
            XCTAssertTrue(fm.fileExists(atPath: alphaDir.appending(path: file).path), file)
        }
        XCTAssertEqual(manifest["cover"] as? String, finals[0]["file"] as? String, "no featured image: the first final, as the card")
        let editedFile = try XCTUnwrap(originals[1]["file"] as? String)
        XCTAssertEqual(try Data(contentsOf: alphaDir.appending(path: editedFile)), try Data(contentsOf: developed), "the developed preview, byte for byte")
        XCTAssertEqual(files(alphaDir.appending(path: "originals")).count, 3)
        XCTAssertEqual(files(alphaDir.appending(path: "finals")).count, 2)
        XCTAssertFalse(fm.fileExists(atPath: mirror.appending(path: "example").path))

        // Second run: nothing changed, so every photoshoot is skipped and nothing is copied.
        let second = export([beta, example, alpha])
        XCTAssertEqual(second.copied, 0)
        XCTAssertEqual(second.skipped, 2)
        XCTAssertEqual(second.exported, 0)

        // An original deleted: its mirror file goes, the rest stay, nothing is copied again.
        let gone = try XCTUnwrap(originals[2]["file"] as? String)
        try fm.removeItem(at: work.appending(path: "b.jpg"))
        let third = export([beta, example, alpha])
        XCTAssertEqual(third.copied, 0)
        XCTAssertEqual(third.exported, 1)
        XCTAssertEqual(third.removed, 1)
        XCTAssertFalse(fm.fileExists(atPath: alphaDir.appending(path: gone).path))
        let after = try XCTUnwrap(try json(alphaDir.appending(path: MobileMirror.manifestName))["originals"] as? [[String: Any]])
        XCTAssertEqual(after.map { $0["name"] as? String }, ["2026-11-15/c.jpg", "a.jpg"])
        XCTAssertEqual(files(alphaDir.appending(path: "originals")).count, 2)

        // A photoshoot no longer in the Library: its mirror folder goes; nothing outside the mirror is touched.
        let fourth = export([alpha])
        XCTAssertEqual(fourth.removedPhotoshoots, 1)
        XCTAssertFalse(fm.fileExists(atPath: mirror.appending(path: "fx/shoot-b").path))
        XCTAssertTrue(fm.fileExists(atPath: alphaDir.appending(path: MobileMirror.manifestName).path))
        XCTAssertEqual((try json(mirror.appending(path: MobileMirror.indexName))["photoshoots"] as? [[String: Any]])?.map { $0["id"] as? String }, ["shoot-a"])
        XCTAssertTrue(fm.fileExists(atPath: outside.path))
        XCTAssertTrue(fm.fileExists(atPath: URL(fileURLWithPath: beta.record.photoDumpPath).appending(path: "x.jpg").path), "sources are only read")
    }

    // MARK: Unreachable originals, and the safety rails

    func testUnreachableOriginalsAreSkippedAndCountedNeverAnError() throws {
        var shoot = try photoshoot("shoot-u", name: "Offline", persona: "fx", originals: [], finals: ["f.jpg"])
        shoot.record.photoDumpPath = root.appending(path: "Unmounted Drive/Offline").path
        let outcome = export([shoot])
        XCTAssertNil(outcome.refusal)
        XCTAssertEqual(outcome.exported, 1)
        let manifest = try json(mirror.appending(path: "fx/shoot-u/\(MobileMirror.manifestName)"))
        XCTAssertEqual((manifest["originals"] as? [Any])?.count, 0)
        XCTAssertEqual((manifest["finals"] as? [Any])?.count, 1)
    }

    func testARootNotNamedMobileMirrorIsRefusedAndAnEmptyLibraryRemovesNothing() throws {
        let shoot = try photoshoot("shoot-s", name: "Safe", persona: "fx", originals: ["a.jpg"], finals: [])
        let wrong = root.appending(path: "Elsewhere", directoryHint: .isDirectory)
        XCTAssertNotNil(MobileMirror.export(personas: personas, photoshoots: [shoot], sort: .name, pins: [], to: wrong).refusal)
        XCTAssertFalse(fm.fileExists(atPath: wrong.path))

        XCTAssertEqual(export([shoot]).exported, 1)
        let empty = export([])
        XCTAssertEqual(empty.removedPhotoshoots, 0, "a Library with no photoshoots (not read yet) never empties the mirror")
        XCTAssertTrue(fm.fileExists(atPath: mirror.appending(path: "fx/shoot-s/\(MobileMirror.manifestName)").path))
        XCTAssertEqual((try json(mirror.appending(path: MobileMirror.indexName))["photoshoots"] as? [Any])?.count, 1, "index.json kept as it was")
    }

    // MARK: Review fixes

    func testPhotoshootsThatCantBeReadNowKeepTheirMirror() throws {
        let alpha = try photoshoot("shoot-a", name: "Alpha", persona: "fx", originals: ["a.jpg"], finals: [])
        let beta = try photoshoot("shoot-b", name: "Beta", persona: "fx", originals: ["b.jpg"], finals: [])
        XCTAssertEqual(export([alpha, beta]).exported, 2)
        let betaManifest = mirror.appending(path: "fx/shoot-b/\(MobileMirror.manifestName)")

        // photoshoot.json still downloading (or its drive away): its mirror and its index entry stay as they were.
        let downloading = export([alpha], unreadable: ["shoot-b"])
        XCTAssertEqual(downloading.removedPhotoshoots, 0)
        XCTAssertTrue(fm.fileExists(atPath: betaManifest.path))
        XCTAssertEqual(try indexIDs(), ["shoot-a", "shoot-b"])

        // A remembered folder that can't be found at all (its id unknown): no photoshoot is removed.
        XCTAssertEqual(export([alpha], holdRemovals: true).removedPhotoshoots, 0)
        XCTAssertTrue(fm.fileExists(atPath: betaManifest.path))

        XCTAssertEqual(export([alpha]).removedPhotoshoots, 1, "really gone from the Library: removed")
        XCTAssertFalse(fm.fileExists(atPath: betaManifest.path))
    }

    func testAnEmptyLibraryNeverWritesAnIndexEvenWhenTheOldOneIsGone() throws {
        let shoot = try photoshoot("shoot-a", name: "Alpha", persona: "fx", originals: ["a.jpg"], finals: [])
        XCTAssertEqual(export([shoot]).exported, 1)
        try fm.removeItem(at: mirror.appending(path: MobileMirror.indexName))
        let outcome = export([])
        XCTAssertNil(outcome.refusal)
        XCTAssertFalse(fm.fileExists(atPath: mirror.appending(path: MobileMirror.indexName).path))
        XCTAssertTrue(fm.fileExists(atPath: mirror.appending(path: "fx/shoot-a/\(MobileMirror.manifestName)").path))
    }

    func testNoPhotographyFolderMeansNoPassAndNothingMade() throws {
        let shoot = try photoshoot("shoot-a", name: "Alpha", persona: "fx", originals: ["a.jpg"], finals: [])
        let away = root.appending(path: "No iCloud/Photography/\(MobileMirror.folderName)", directoryHint: .isDirectory)
        let outcome = MobileMirror.export(personas: personas, photoshoots: [shoot], sort: .name, pins: [], to: away)
        XCTAssertNil(outcome.refusal)
        XCTAssertEqual(outcome.exported, 0)
        XCTAssertFalse(fm.fileExists(atPath: away.deletingLastPathComponent().path))
    }

    func testLinksAreNeverWrittenThroughOrPruned() throws {
        let shoot = try photoshoot("shoot-a", name: "Alpha", persona: "fx", originals: ["a.jpg"], finals: [])
        let elsewhere = root.appending(path: "Elsewhere", directoryHint: .isDirectory)
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let precious = elsewhere.appending(path: "precious.txt")
        try Data("keep".utf8).write(to: precious)

        // A side folder that is a link: the photoshoot is skipped, the folder it points at untouched.
        let shootDir = mirror.appending(path: "fx/shoot-a", directoryHint: .isDirectory)
        try fm.createDirectory(at: shootDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: shootDir.appending(path: "originals"), withDestinationURL: elsewhere)
        let outcome = export([shoot])
        XCTAssertEqual(outcome.exported, 0)
        XCTAssertEqual(outcome.copied, 0)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: elsewhere.path), ["precious.txt"])

        // A persona folder that is a link is never pruned, nor anything behind it.
        let other = try photoshoot("shoot-b", name: "Beta", persona: "fx", originals: ["b.jpg"], finals: [])
        try fm.createSymbolicLink(at: mirror.appending(path: "linked"), withDestinationURL: elsewhere)
        _ = export([other])
        XCTAssertTrue(fm.fileExists(atPath: precious.path))
        XCTAssertTrue(MobileMirror.isLink(mirror.appending(path: "linked")))

        // The mirror's own folder reached through a link: refused, nothing written.
        let linkedParent = root.appending(path: "Linked/Photography", directoryHint: .isDirectory)
        try fm.createDirectory(at: linkedParent, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: linkedParent.appending(path: MobileMirror.folderName), withDestinationURL: elsewhere)
        let refused = MobileMirror.export(personas: personas, photoshoots: [other], sort: .name, pins: [],
                                          to: linkedParent.appending(path: MobileMirror.folderName, directoryHint: .isDirectory))
        XCTAssertNotNil(refused.refusal)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: elsewhere.path), ["precious.txt"])
    }

    func testAPassMakesAtMostItsLimitAndTheNextGoesOn() throws {
        let shoot = try photoshoot("shoot-a", name: "Alpha", persona: "fx", originals: ["a.jpg", "b.jpg", "c.jpg"], finals: [])
        let first = export([shoot], makeLimit: 1)
        XCTAssertTrue(first.capped)
        let manifest = mirror.appending(path: "fx/shoot-a/\(MobileMirror.manifestName)")
        XCTAssertEqual((try json(manifest)["originals"] as? [Any])?.count, 1)
        let stamp = try XCTUnwrap((try json(mirror.appending(path: MobileMirror.indexName))["photoshoots"] as? [[String: Any]])?.first?["stamp"] as? String)
        XCTAssertTrue(stamp.hasSuffix("+incomplete"))

        let second = export([shoot])
        XCTAssertFalse(second.capped)
        XCTAssertEqual(second.exported, 1, "an incomplete photoshoot is looked at again")
        XCTAssertEqual((try json(manifest)["originals"] as? [Any])?.count, 3)
        XCTAssertEqual(export([shoot]).skipped, 1)
    }

    func testMemoryShortMakesNothingAndTheNextPassGoesOn() throws {
        let shoot = try photoshoot("shoot-a", name: "Alpha", persona: "fx", originals: ["a.jpg", "b.jpg"], finals: [])
        MobileMirror.memoryShort = { true }
        let short = export([shoot])
        XCTAssertTrue(short.capped)
        let manifest = mirror.appending(path: "fx/shoot-a/\(MobileMirror.manifestName)")
        XCTAssertEqual((try json(manifest)["originals"] as? [Any])?.count, 0)

        MobileMirror.memoryShort = { false }
        XCTAssertFalse(export([shoot]).capped)
        XCTAssertEqual((try json(manifest)["originals"] as? [Any])?.count, 2)
    }

    func testEveryPersonaUsedIsListedUnassignedAndUnknownToo() throws {
        let known = try photoshoot("shoot-k", name: "Known", persona: "fx", originals: ["a.jpg"], finals: [])
        let none = try photoshoot("shoot-n", name: "None", persona: "", originals: ["b.jpg"], finals: [])
        let ghost = try photoshoot("shoot-g", name: "Ghost", persona: "ghost", originals: ["c.jpg"], finals: [])
        _ = export([known, none, ghost])
        let listed = try XCTUnwrap(try json(mirror.appending(path: MobileMirror.indexName))["personas"] as? [[String: String]])
        XCTAssertEqual(listed, [["id": "fx", "name": "Fixture Studio"], ["id": "ghost", "name": "ghost"], ["id": "unassigned", "name": "Unassigned"]])
        XCTAssertTrue(fm.fileExists(atPath: mirror.appending(path: "unassigned/shoot-n/\(MobileMirror.manifestName)").path))
    }

    func testPlaceholdersTakeNothingFromThePassLimit() throws {
        let names = (1...5).map { "p\($0).jpg" } + ["real-1.jpg", "real-2.jpg"]
        let shoot = try photoshoot("shoot-p", name: "Placeholders", persona: "fx", originals: names, finals: [])
        PreviewCache.isDownloaded = { !$0.lastPathComponent.hasPrefix("p") }
        let outcome = export([shoot], makeLimit: 3)
        XCTAssertFalse(outcome.capped, "only the two downloaded files were to make, within the limit")
        XCTAssertEqual(outcome.notDownloaded, 5)
        let manifest = try json(mirror.appending(path: "fx/shoot-p/\(MobileMirror.manifestName)"))
        XCTAssertEqual((manifest["originals"] as? [[String: Any]])?.map { $0["name"] as? String }, ["real-1.jpg", "real-2.jpg"])
        let stamp = try XCTUnwrap((try json(mirror.appending(path: MobileMirror.indexName))["photoshoots"] as? [[String: Any]])?.first?["stamp"] as? String)
        XCTAssertTrue(stamp.hasSuffix("+incomplete"), "looked at again once iCloud has them")
    }

    func testALinkAboveTheMirrorIsRefusedAndNothingWritten() throws {
        let shoot = try photoshoot("shoot-l", name: "Linked", persona: "fx", originals: ["a.jpg"], finals: [])
        let realPhotography = root.appending(path: "Real Photography", directoryHint: .isDirectory)
        try fm.createDirectory(at: realPhotography, withIntermediateDirectories: true)
        let linkedPhotography = root.appending(path: "Drive/Photography", directoryHint: .isDirectory)
        try fm.createDirectory(at: linkedPhotography.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: linkedPhotography, withDestinationURL: realPhotography)
        let outcome = MobileMirror.export(personas: personas, photoshoots: [shoot], sort: .name, pins: [],
                                          to: linkedPhotography.appending(path: MobileMirror.folderName, directoryHint: .isDirectory))
        XCTAssertNotNil(outcome.refusal)
        XCTAssertEqual(outcome.exported, 0)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: realPhotography.path), [])
    }
}
