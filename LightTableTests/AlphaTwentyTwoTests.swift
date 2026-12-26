//
//  AlphaTwentyTwoTests.swift
//  LightTableTests
//
//  The PhotoBomb return path, over throwaway galleries and status files in the temporary folder (never PhotoBomb's
//  own): the status file's parser and its refusals, matching by real path and mtime, the chips, the reading only
//  while watched, and Open With LightTable's lookup.
//

import XCTest

@MainActor
final class AlphaTwentyTwoTests: XCTestCase {
    private var root: URL!
    private var finals: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: PhotoBombStatus.realPath(FileManager.default.testTemporaryDirectory.path)!)
            .appending(path: "LightTableAlpha22-\(UUID().uuidString)")
        finals = root.appending(path: "Finals")
        for path in ["a.jpg", "b.jpg", "Set/c.jpg"] {
            let url = finals.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([0xFF, 0xD8, 0xFF]).write(to: url)
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func mtime(_ url: URL) -> Int {
        var info = stat()
        stat(url.path, &info)
        return Int(info.st_mtimespec.tv_sec)
    }

    private func file(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object) }

    private func status(_ items: [[String: Any]], version: Any = 1) throws -> Data {
        try file(["version": version, "updatedAt": "2026-11-08T10:00:00Z", "items": items])
    }

    // MARK: Parser

    func testParsesAVersionOneFileAndLeavesOutUnknownStatesChannelsAndFields() throws {
        let data = try status([
            ["path": "/x/a.jpg", "mtime": 100, "state": "posted", "sentAt": "2026-11-08T09:00:00Z", "extra": ["any": 1],
             "channels": [["name": "bluesky", "state": "posted", "at": "2026-11-08T09:30:00Z", "link": "https://bsky.app/x"],
                          ["name": "mastodon", "state": "posted"], ["name": "reddit", "state": "exploded"]]],
            ["path": "/x/b.jpg", "state": "teleported"],
            ["path": "relative.jpg", "state": "queued"],
            ["state": "queued"],
            ["path": "/x/c.jpg", "state": "failed", "reason": "too_large"],
        ])
        let items = try XCTUnwrap(PhotoBombStatus.parse(data))
        XCTAssertEqual(items.map(\.path), ["/x/a.jpg", "/x/c.jpg"])
        XCTAssertEqual(items[0].mtime, 100)
        // Since alpha 26 a channel name PhotoBomb adds later is kept as plain text; an unknown state still leaves it out.
        XCTAssertEqual(items[0].channels, [.init(name: .bluesky, state: .posted, problem: nil, hasLink: true),
                                           .init(name: try XCTUnwrap(PhotoBombStatus.ChannelName("mastodon")), state: .posted, problem: nil, hasLink: false)])
        XCTAssertNil(items[1].mtime)
        XCTAssertEqual(items[1].reason, "too_large")
    }

    func testRefusesWrongVersionMalformedAndOversizedFiles() throws {
        XCTAssertNil(PhotoBombStatus.parse(try status([], version: 2)))
        XCTAssertNil(PhotoBombStatus.parse(try status([], version: "1")))
        XCTAssertNil(PhotoBombStatus.parse(try status([], version: true)))
        XCTAssertNil(PhotoBombStatus.parse(try file(["items": []])))
        XCTAssertNil(PhotoBombStatus.parse(try file(["version": 1, "items": "none"])))
        XCTAssertNil(PhotoBombStatus.parse(Data("{\"version\":1,\"items\":[".utf8)))
        XCTAssertNil(PhotoBombStatus.parse(try file([1, 2])))
        XCTAssertEqual(PhotoBombStatus.parse(try status([])), [])

        let big = root.appending(path: "big.json")
        var data = try status([["path": "/x/a.jpg", "state": "queued"]])
        data.append(Data(repeating: 0x20, count: PhotoBombStatus.maxBytes))
        try data.write(to: big)
        XCTAssertNil(PhotoBombStatus.read(big))
        XCTAssertNil(PhotoBombStatus.parse(data))
    }

    func testReadsAFileAndNothingFromAMissingFileOrAFolder() throws {
        let url = root.appending(path: "status.json")
        try status([["path": "/x/a.jpg", "state": "queued"]]).write(to: url)
        XCTAssertEqual(PhotoBombStatus.read(url)?.count, 1)
        XCTAssertNil(PhotoBombStatus.read(root.appending(path: "missing.json")))
        XCTAssertNil(PhotoBombStatus.read(finals))
    }

    // MARK: Matching

    func testMatchesByRealPathAndMtimeIncludingThroughALink() throws {
        // The gallery opened through a link: PhotoBomb's real paths still match, as do paths through the link.
        let parent = root.appending(path: "Linked")
        try FileManager.default.createSymbolicLink(at: parent, withDestinationURL: root)
        let link = parent.appending(path: "Finals")
        let gallery = Gallery(folder: link)
        XCTAssertEqual(gallery.photos.count, 3)
        let a = finals.appending(path: "a.jpg"), b = finals.appending(path: "b.jpg"), c = finals.appending(path: "Set/c.jpg")
        let items: [PhotoBombStatus.Item] = [
            .init(path: link.appending(path: "a.jpg").path, mtime: mtime(a), state: .queued, channels: []),
            .init(path: b.path, mtime: mtime(b) - 60, state: .posted, channels: []),
            .init(path: c.path, mtime: nil, state: .inPrepare, channels: []),
            .init(path: "/nowhere/d.jpg", mtime: nil, state: .queued, channels: []),
        ]
        let found = PhotoBombStatus.match(items, photos: gallery.photos, folder: gallery.folder)
        XCTAssertEqual(found["a.jpg"]?.state, .queued, "a path through the link matches")
        XCTAssertNil(found["b.jpg"], "a changed file shows no chip")
        XCTAssertEqual(found["Set/c.jpg"]?.state, .inPrepare, "the real path matches")
        XCTAssertEqual(found.count, 2)
    }

    func testOnlyItemsUnderTheGalleryFolderAreResolvedAndAtMostACap() throws {
        let gallery = Gallery(folder: finals)
        let a = finals.appending(path: "a.jpg").path
        let elsewhere = (0..<20_000).map { PhotoBombStatus.Item(path: "/elsewhere/\($0).jpg", state: .queued, channels: []) }
        XCTAssertEqual(PhotoBombStatus.match(elsewhere + [.init(path: a, state: .posted, channels: [])], photos: gallery.photos,
                                             folder: finals)["a.jpg"]?.state, .posted, "paths elsewhere cost nothing")
        let inside = (0..<PhotoBombStatus.maxResolved).map { PhotoBombStatus.Item(path: finals.appending(path: "x\($0).jpg").path, state: .queued, channels: []) }
        XCTAssertNil(PhotoBombStatus.match(inside + [.init(path: a, state: .posted, channels: [])], photos: gallery.photos,
                                           folder: finals)["a.jpg"], "past the cap nothing more is resolved")
    }

    func testMtimeZeroMeansUnknownSoARefusedItemStillShows() throws {
        let gallery = Gallery(folder: finals)
        let data = try status([["path": finals.appending(path: "a.jpg").path, "mtime": 0, "state": "refused", "reason": "file_missing"]])
        let items = try XCTUnwrap(PhotoBombStatus.parse(data))
        XCTAssertNil(items.first?.mtime)
        let found = PhotoBombStatus.match(items, photos: gallery.photos, folder: finals)
        XCTAssertEqual(found["a.jpg"].map(PhotoBombStatus.chip)?.label, "Refused")
    }

    func testDryRunsAndPostsWithoutALinkAreNeverCalledPosted() throws {
        let data = try status([
            ["path": "/x/dry.jpg", "state": "dry_run", "channels": [["name": "bluesky", "state": "dry_run", "at": "2026-11-08T10:00:00Z"]]],
            ["path": "/x/old.jpg", "state": "posted", "channels": [["name": "reddit", "state": "posted", "link": "http://insecure.example"],
                                                                   ["name": "reddit", "state": "posted"]]],
            ["path": "/x/mix.jpg", "state": "posted", "channels": [
                ["name": "reddit", "state": "posted", "link": "https://www.reddit.com/r/a/1"],
                ["name": "reddit", "state": "posted", "link": "https://www.reddit.com/r/b/2"],
                ["name": "bluesky", "state": "posted"],
                ["name": "instagram", "state": "dry_run"]]],
        ])
        let items = try XCTUnwrap(PhotoBombStatus.parse(data))
        XCTAssertEqual(items.map { PhotoBombStatus.chip($0).label },
                       ["Dry run, not posted", "Marked posted, no link", "Posted to Reddit · Marked posted, no link · Dry run on Instagram"])
        XCTAssertEqual(items.map(\.reported), ["dry_run", "posted_no_link", "posted"])
        XCTAssertEqual(items[2].channels.map(\.reported), ["posted", "posted", "posted_no_link", "dry_run"])
        XCTAssertEqual(PhotoBombStatus.chip(items[1]).tone, .waiting)
        XCTAssertEqual(PhotoBombStatus.chip(items[2]).tone, .done)
    }

    // MARK: Chips

    func testChipsWordEachStateAndCutThePlainReason() {
        func chip(_ state: PhotoBombStatus.State, reason: String? = nil, channels: [PhotoBombStatus.Channel] = []) -> PhotoBombStatus.Chip {
            PhotoBombStatus.chip(.init(path: "/x", state: state, reason: reason, channels: channels))
        }
        XCTAssertEqual(chip(.notSeen).label, "Sent")
        XCTAssertEqual(chip(.alreadyHere).label, "Sent")
        XCTAssertEqual(chip(.queued).label, "Queued")
        XCTAssertEqual(chip(.dryRun).label, "Dry run, not posted")
        XCTAssertEqual(chip(.inPrepare).label, "In Prepare")
        XCTAssertEqual(chip(.heldForApproval).label, "Held for approval")
        XCTAssertEqual(chip(.removed).label, "Removed")
        XCTAssertEqual(chip(.posted).label, "Marked posted, no link")
        XCTAssertEqual(chip(.posted, channels: [.init(name: .reddit, state: .posted, hasLink: true), .init(name: .bluesky, state: .posted, hasLink: true),
                                                .init(name: .reddit, state: .posted, hasLink: true),
                                                .init(name: .instagram, state: .failed)]).label, "Posted to Bluesky and Reddit")
        XCTAssertEqual(chip(.refused, reason: "no_release").detail, "no_release")
        XCTAssertNil(chip(.refused).detail)
        XCTAssertEqual(chip(.failed, channels: [.init(name: .instagram, state: .failed, problem: "rate_limited")]).detail, "rate_limited")

        let spoofed = chip(.failed, reason: "bad\u{202E}gpj.exe\u{0007}\n" + String(repeating: "x", count: 200))
        XCTAssertEqual(spoofed.label, "Failed")
        XCTAssertEqual(spoofed.detail?.count, PhotoBombStatus.reasonLength)
        XCTAssertTrue(spoofed.detail!.hasPrefix("badgpj.exe"))
        XCTAssertFalse(spoofed.detail!.unicodeScalars.contains { [.control, .format].contains($0.properties.generalCategory) })
        XCTAssertEqual(spoofed.accessibilityLabel, "PhotoBomb: Failed, " + spoofed.detail!)
    }

    // MARK: Watching

    func testReadsOnlyWhileWatchedAndPutsTheStatusOnTheGallery() async throws {
        let gallery = Gallery(folder: finals)
        let url = root.appending(path: "status.json")
        try status([["path": finals.appending(path: "a.jpg").path, "state": "held_for_approval"]]).write(to: url)
        XCTAssertEqual(PhotoBombStatus.watching, 0)
        await PhotoBombStatus.watch(gallery, file: nil)
        XCTAssertEqual(PhotoBombStatus.watching, 0, "no file named, so no timer")

        let task = Task { await PhotoBombStatus.watch(gallery, file: url, every: .milliseconds(20)) }
        try await waitUntil { gallery.photoBombStatus["a.jpg"]?.state == .heldForApproval }
        XCTAssertEqual(PhotoBombStatus.watching, 1)
        try status([["path": finals.appending(path: "a.jpg").path, "state": "posted"]]).write(to: url)
        try await waitUntil { gallery.photoBombStatus["a.jpg"]?.state == .posted }

        task.cancel()
        await task.value
        XCTAssertEqual(PhotoBombStatus.watching, 0)
        try status([]).write(to: url)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(gallery.photoBombStatus["a.jpg"]?.state, .posted, "nothing is read once the gallery is off screen")
    }

    func testABrokenFileClearsTheChips() async throws {
        let gallery = Gallery(folder: finals)
        gallery.photoBombStatus = ["a.jpg": .init(path: "/x", state: .queued, channels: [])]
        let url = root.appending(path: "status.json")
        try Data("not json".utf8).write(to: url)
        let task = Task { await PhotoBombStatus.watch(gallery, file: url, every: .milliseconds(20)) }
        try await waitUntil { gallery.photoBombStatus.isEmpty }
        task.cancel()
        await task.value
    }

    func testListPhotosReportsTheStatusWithoutLinksOrReasons() async throws {
        let library = Library(persist: false, showDemo: false)
        let gallery = library.add(finals)
        gallery.photoBombStatus = ["a.jpg": .init(path: "/x", state: .failed, reason: "secret_reason",
                                                  channels: [.init(name: .bluesky, state: .failed, problem: "p")]),
                                   "b.jpg": .init(path: "/y", state: .posted, channels: [.init(name: .reddit, state: .posted, hasLink: true),
                                                                                         .init(name: .bluesky, state: .posted)]),
                                   "Set/c.jpg": .init(path: "/z", state: .dryRun, channels: [.init(name: .bluesky, state: .dryRun)])]
        let tools = ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: .init()))
        let registry = try tools.makeRegistry()
        guard case .ok(let out) = try await registry.tools["list_photos"]!.run(["gallery": .string(ArtemisTools.id(of: gallery))]) else {
            return XCTFail("list_photos asked for confirmation")
        }
        let rows = out["photos"]?.arrayValue ?? []
        let a = rows.first { $0["photo"]?.stringValue == "a.jpg" }
        XCTAssertEqual(a?["photobomb"], ["state": "failed", "channels": [["name": "bluesky", "state": "failed"]]])
        XCTAssertEqual(rows.first { $0["photo"]?.stringValue == "b.jpg" }?["photobomb"],
                       ["state": "posted", "channels": [["name": "reddit", "state": "posted"], ["name": "bluesky", "state": "posted_no_link"]]])
        XCTAssertEqual(rows.first { $0["photo"]?.stringValue == "Set/c.jpg" }?["photobomb"],
                       ["state": "dry_run", "channels": [["name": "bluesky", "state": "dry_run"]]])
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition())
    }

    // MARK: Open With LightTable

    func testOpenFindsThePhotoInItsGallerySelectsItAndOpensTheGallery() async throws {
        let library = Library(persist: false, showDemo: false)
        let persona = library.personas.add(name: "Test Studio", id: "test")
        let gallery = library.add(finals, persona: persona.id)
        let navigator = Navigator(start: .personas)
        let found = OpenInLightTable.locate(finals.appending(path: "Set/c.jpg"), in: library.galleries)
        XCTAssertEqual(found?.gallery, gallery)
        XCTAssertEqual(found?.photo, "Set/c.jpg")

        var shownBeforeMoving = false
        let opened = await OpenInLightTable.open([finals.appending(path: "Set/c.jpg")], galleries: library.galleries,
                                                 scope: library.scope(of:), navigator: navigator, underSheet: false,
                                                 show: { shownBeforeMoving = navigator.current == .personas })
        XCTAssertTrue(opened)
        XCTAssertTrue(shownBeforeMoving, "the window is brought back before the gallery opens")
        XCTAssertEqual(navigator.current, .gallery(gallery.id, .photos))
        XCTAssertEqual(navigator.scope, .persona("test"))
        XCTAssertEqual(gallery.selectionRequest, ["Set/c.jpg"])
    }

    func testOpenIgnoresEverythingOutsideAGallery() async throws {
        let library = Library(persist: false, showDemo: false)
        library.add(finals)
        let outside = root.appending(path: "Elsewhere")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let stray = outside.appending(path: "x.jpg")
        try Data([0xFF, 0xD8, 0xFF]).write(to: stray)
        let note = finals.appending(path: "notes.txt")
        try Data("hi".utf8).write(to: note)
        let linkOut = finals.appending(path: "out.jpg")
        try FileManager.default.createSymbolicLink(at: linkOut, withDestinationURL: stray)
        let linkIn = outside.appending(path: "in.jpg")
        try FileManager.default.createSymbolicLink(at: linkIn, withDestinationURL: finals.appending(path: "a.jpg"))
        let before = try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted()

        let web: URL = try XCTUnwrap(URL(string: "https://example.com/a.jpg"))
        for url: URL in [web, stray, note, linkOut, finals, finals.appending(path: "Set"), finals.appending(path: "missing.jpg")] {
            XCTAssertNil(OpenInLightTable.locate(url, in: library.galleries), url.lastPathComponent)
        }
        XCTAssertEqual(OpenInLightTable.locate(linkIn, in: library.galleries)?.photo, "a.jpg", "a link that leads into a gallery counts")

        let navigator = Navigator(start: .personas)
        var shown = 0
        let none = await OpenInLightTable.open([stray, note, linkOut], galleries: library.galleries, scope: library.scope(of:),
                                               navigator: navigator, underSheet: false, show: { shown += 1 })
        XCTAssertFalse(none)
        let underSheet = await OpenInLightTable.open([finals.appending(path: "a.jpg")], galleries: library.galleries,
                                                     scope: library.scope(of:), navigator: navigator, underSheet: true, show: { shown += 1 })
        XCTAssertFalse(underSheet)
        XCTAssertEqual(shown, 0, "the window is not brought forward for a file it will not show")
        XCTAssertEqual(navigator.current, .personas)
        XCTAssertEqual(navigator.history.count, 1)
        XCTAssertEqual(library.galleries.count, 1, "nothing is added")
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted(), before, "nothing is made or changed")
    }

    func testNestedGalleriesPickTheInnermost() throws {
        let inner = Gallery(folder: finals.appending(path: "Set"))
        let outer = Gallery(folder: finals)
        let found = OpenInLightTable.locate(finals.appending(path: "Set/c.jpg"), in: [outer, inner])
        XCTAssertEqual(found?.gallery, inner)
        XCTAssertEqual(found?.photo, "c.jpg")
    }
}
