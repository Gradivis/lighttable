//
//  WebshopCOneTests.swift
//  LightTableTests
//
//  Slice C1a: per-final webshop licensing and sales channels in picks.json, under
//  `photos.finals["<relative path>"]` beside the rating and content flags; the rights and edition rules; the channel
//  list in preferences.json. Fake photoshoots and preferences in a temporary folder of the test's own; nothing is ever
//  deleted, and the real Application Support is never opened.
//

import XCTest

@MainActor
final class WebshopCOneTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/compat", directoryHint: .isDirectory)
    private let key = "Day 1/Shot One.JPG"

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableWebshopC1-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func library() -> Library {
        let settings = root.appending(path: "Settings")
        return Library(persist: false, showDemo: false, personas: PersonaRegistry(folder: settings, keys: KeyStore.memory().store),
                       places: StoragePlaces(folder: settings))
    }

    private func shoot(_ name: String, picks: [String: Any]? = nil, fixture: String? = nil) throws -> Photoshoot {
        let folder = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: PhotoshootPicks.fileName)
        if let fixture { try fm.copyItem(at: fixtures.appending(path: fixture), to: url) }
        if let picks { try JSONSerialization.data(withJSONObject: picks).write(to: url) }
        return Photoshoot(folder: folder, record: PhotoshootRecord(json: ["id": "shoot-\(name.lowercased())", "name": name]))
    }

    private func json(_ shoot: Photoshoot) throws -> [String: Any] {
        try XCTUnwrap(JSONFile.read(shoot.folder.appending(path: PhotoshootPicks.fileName)))
    }

    private func bytes(_ shoot: Photoshoot) throws -> Data {
        try Data(contentsOf: shoot.folder.appending(path: PhotoshootPicks.fileName))
    }

    private func entry(_ json: [String: Any], _ side: String, _ key: String) -> [String: Any]? {
        ((json["photos"] as? [String: Any])?[side] as? [String: Any])?[key] as? [String: Any]
    }

    private func same(_ a: Any?, _ b: Any?, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(NSDictionary(dictionary: ["v": a ?? NSNull()]), NSDictionary(dictionary: ["v": b ?? NSNull()]), message, file: file, line: line)
    }

    private func expectRefused(_ task: Task<Void, Error>, file: StaticString = #filePath, line: UInt = #line) async -> String? {
        do {
            try await task.value
            XCTFail("refused", file: file, line: line)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func expectRefused(_ outcome: WebshopOutcome, file: StaticString = #filePath, line: UInt = #line) async -> String? {
        await expectRefused(outcome.task, file: file, line: line)
    }

    private let seeds = SalesChannel.examples
    private func record(_ channel: String, allocation: Int? = nil, sold: Int? = nil) -> ChannelRecord {
        ChannelRecord(channel: channel, editionAllocation: allocation, sold: sold)
    }

    // MARK: Stored in picks.json beside the rating and content, keeping everything else

    func testWebshopAndChannelsRoundTripKeepingEverythingElse() async throws {
        let start: [String: Any] = [
            "version": 1, "photoshoot": "shoot-harbour", "zzTop": ["kept": true],
            "stages": ["finals": ["files": [key: ["selected": "2026-11-15T12:00:00Z"]]]],
            "flags": ["deletion": ["files": ["B.CR3": ["flagged": "2026-11-15T16:00:00Z"]]]],
            "photos": [
                "originals": ["Day 1/Shot One.CR3": ["rating": 3, "zzOriginal": 1]],
                "finals": [
                    key: ["rating": 4, "content": ["nudity"], "zzNote": "theirs",
                          "webshop": ["include": false, "zzShop": 1, "rights": ["zzRight": true]],
                          "channels": [["channel": "marketplace", "status": "listed", "zzChannel": "x"]]],
                    "Other.jpg": ["rating": 2],
                ],
                "zzSide": ["x": ["rating": 9]],
            ],
        ]
        let shoot = try shoot("Harbour", picks: start)
        let library = library()
        await library.reloadPicks(of: shoot)

        try await library.setWebshop(.include(true), for: key, in: shoot, list: seeds).value
        try await library.setWebshop(.title("Neon Halo"), for: key, in: shoot, list: seeds).value
        try await library.setWebshop(.right(.limited, true), for: key, in: shoot, list: seeds).value
        try await library.setChannels(.add(channel: "own-shop"), for: key, in: shoot, list: seeds).value
        try await library.setChannels(.update(index: 0, channel: "marketplace", .editionAllocation(3)), for: key, in: shoot, list: seeds).value
        try await library.setChannels(.update(index: 1, channel: "own-shop", .editionAllocation(4)), for: key, in: shoot, list: seeds).value
        try await library.setChannels(.update(index: 0, channel: "marketplace", .sold(2)), for: key, in: shoot, list: seeds).value
        try await library.setChannels(.update(index: 0, channel: "marketplace", .url("https://example.com/a")), for: key, in: shoot, list: seeds).value
        try await library.setChannels(.update(index: 0, channel: "marketplace", .note("Their terms")), for: key, in: shoot, list: seeds).value
        try await library.setChannels(.update(index: 0, channel: "marketplace", .date("2026-11-25")), for: key, in: shoot, list: seeds).value
        try await library.setChannels(.update(index: 1, channel: "own-shop", .status(.submitted)), for: key, in: shoot, list: seeds).value

        let saved = try json(shoot)
        XCTAssertEqual(saved["version"] as? Int, 1, "additive: still version 1")
        same(saved["zzTop"], start["zzTop"])
        same(saved["stages"], start["stages"])
        same(saved["flags"], start["flags"])
        let photos = try XCTUnwrap(saved["photos"] as? [String: Any])
        same(photos["originals"], (start["photos"] as! [String: Any])["originals"], "the Originals side gets no webshop block")
        same(photos["zzSide"], ["x": ["rating": 9]])
        same(entry(saved, "finals", "Other.jpg"), ["rating": 2], "another final is left as it was")

        let final = try XCTUnwrap(entry(saved, "finals", key), "keyed by the relative path, spaces and subfolder included")
        XCTAssertEqual(final["rating"] as? Int, 4)
        XCTAssertEqual(final["content"] as? [String], ["nudity"])
        XCTAssertEqual(final["zzNote"] as? String, "theirs")
        let block = try XCTUnwrap(final["webshop"] as? [String: Any])
        XCTAssertEqual(block["include"] as? Bool, true)
        XCTAssertEqual(block["title"] as? String, "Neon Halo")
        XCTAssertEqual(block["zzShop"] as? Int, 1)
        same(block["rights"], ["zzRight": true, "limited": true, "print": false, "digital": false, "commercial": false])
        same(block["edition"], ["size": 10, "public": 7, "keeper": 1, "exhibition": 2])
        for reserved in ["shopProductId", "syncState", "lastSynced", "prices"] { XCTAssertNil(block[reserved], "\(reserved) is C2's") }
        let channels = try XCTUnwrap(final["channels"] as? [[String: Any]])
        XCTAssertEqual(channels.count, 2)
        same(channels[0], ["channel": "marketplace", "status": "listed", "zzChannel": "x", "edition_allocation": 3, "sold": 2,
                           "url": "https://example.com/a", "note": "Their terms", "date": "2026-11-25"])
        same(channels[1], ["channel": "own-shop", "status": "submitted", "edition_allocation": 4])

        let read = try XCTUnwrap(PhotoshootPicks.readChecked(in: shoot.folder))
        XCTAssertEqual(read.webshop[key]?.title, "Neon Halo")
        XCTAssertEqual(read.webshop[key]?.rights, WebshopRights(limited: true))
        XCTAssertEqual(read.webshop[key]?.edition, .standard)
        XCTAssertEqual(read.channels[key]?.map(\.channel), ["marketplace", "own-shop"])
        XCTAssertEqual(read.channels[key]?.first?.sold, 2)
        XCTAssertEqual(read.ratings[.finals]?[key], 4)
        XCTAssertEqual(library.webshop(of: shoot)[key], read.webshop[key], "the screen's values are the file's")
        XCTAssertEqual(library.channels(of: shoot)[key], read.channels[key])
        XCTAssertTrue(WebshopRules.warnings(webshop: read.webshop[key], channels: read.channels[key] ?? [], list: seeds).isEmpty)
    }

    /// Alpha 35's picks.json (no `photos`) re-written for a rating is unchanged apart from that rating; alpha 57's reads
    /// with no webshop block; a final with no block is not in the shop and has no licensing.
    func testAnOlderPicksJsonIsUnchangedApartFromTheRequestedChange() async throws {
        let shoot = try shoot("Old", fixture: "alpha35/picks.json")
        let before = try json(shoot)
        let library = library()
        await library.reloadPicks(of: shoot)
        try await library.mark(["IMG_0142.jpg"], .rating(3), side: .finals, in: shoot).value
        var after = try json(shoot)
        XCTAssertNil(entry(after, "finals", "IMG_0142.jpg")?["webshop"])
        XCTAssertNil(entry(after, "finals", "IMG_0142.jpg")?["channels"])
        after["photos"] = nil
        after["photoshoot"] = before["photoshoot"]
        same(after, before)

        let current = try XCTUnwrap(PhotoshootPicks.readChecked(in: fixtures.appending(path: "alpha57")))
        XCTAssertEqual(current.webshop, [:])
        XCTAssertEqual(current.channels, [:])
        XCTAssertFalse(WebshopRules.isLicensed(current.webshop["IMG_0142.jpg"]), "nothing licensed by default")
    }

    // MARK: Rights rules

    func testLimitedEditionLocksTheOtherRightsOff() {
        let limited = Webshop(include: true, rights: WebshopRights(limited: true))
        for right in [WebshopRight.print, .digital, .commercial] {
            guard case let .refused(reason) = WebshopRules.check(.right(right, true), webshop: limited, channels: [], list: seeds) else {
                return XCTFail("\(right) is locked off while Limited edition is on")
            }
            XCTAssertFalse(reason.contains("\u{2014}"), "no em dashes")
            XCTAssertEqual(WebshopRules.check(.right(right, false), webshop: limited, channels: [], list: seeds), .allowed(note: nil))
        }
        // Turning Limited edition on turns the other three off.
        let open = Webshop(include: true, rights: WebshopRights(print: true, digital: true, commercial: true))
        XCTAssertEqual(open.applying(.right(.limited, true)).rights, WebshopRights(limited: true))
        XCTAssertEqual(WebshopRules.check(.right(.limited, true), webshop: open, channels: [], list: seeds), .allowed(note: nil))

        // With Limited edition off, any combination.
        var webshop = Webshop()
        for right in [WebshopRight.print, .digital, .commercial] {
            XCTAssertEqual(WebshopRules.check(.right(right, true), webshop: webshop, channels: [], list: seeds), .allowed(note: nil))
            webshop = webshop.applying(.right(right, true))
        }
        XCTAssertEqual(webshop.rights, WebshopRights(print: true, digital: true, commercial: true))
        XCTAssertEqual(WebshopRight.commercial.label, "Commercial (includes editorial)")
    }

    func testAReleasedFreeChannelBlocksDigitalAndCommercial() {
        let onPexels = [record("pexels")]
        for right in [WebshopRight.digital, .commercial] {
            guard case let .refused(reason) = WebshopRules.check(.right(right, true), webshop: Webshop(), channels: onPexels, list: seeds) else {
                return XCTFail("\(right) is blocked on a photo released free")
            }
            XCTAssertTrue(reason.contains("Pexels"), reason)
            XCTAssertFalse(reason.contains("\u{2014}"))
        }
        XCTAssertEqual(WebshopRules.check(.right(.print, true), webshop: Webshop(), channels: onPexels, list: seeds), .allowed(note: nil))
        guard case let .allowed(note) = WebshopRules.check(.right(.limited, true), webshop: Webshop(), channels: onPexels, list: seeds) else {
            return XCTFail("a limited edition stays possible")
        }
        XCTAssertNotNil(note, "a mild note only")
        // Any record on a released-free channel counts, whatever its status.
        var withdrawn = record("pexels")
        withdrawn.status = .withdrawn
        XCTAssertNotNil(WebshopRules.check(.right(.digital, true), webshop: Webshop(), channels: [withdrawn], list: seeds).reason)
        // And the other way round: a photo with a digital or commercial right can't be put on Pexels.
        let digital = Webshop(rights: WebshopRights(digital: true))
        XCTAssertNotNil(WebshopRules.check(.add(channel: "pexels"), webshop: digital, channels: [], list: seeds).reason)
        XCTAssertEqual(WebshopRules.check(.add(channel: "marketplace"), webshop: digital, channels: [], list: seeds), .allowed(note: nil))
        // released_free comes from the channel list, not the id.
        let custom = [SalesChannel(id: "unsplash", name: "Unsplash", releasedFree: true)]
        XCTAssertNotNil(WebshopRules.check(.right(.commercial, true), webshop: Webshop(), channels: [record("unsplash")], list: custom).reason)
    }

    // MARK: Edition caps

    func testEditionCapsAreRefusedNeverClamped() {
        XCTAssertEqual(WebshopEdition.size, 10)
        XCTAssertEqual(WebshopEdition.publicPrints, 7)
        XCTAssertEqual(WebshopEdition.keeper, 1)
        XCTAssertEqual(WebshopEdition.exhibition, 2)
        XCTAssertEqual(WebshopEdition.publicPrints + WebshopEdition.keeper + WebshopEdition.exhibition, WebshopEdition.size)

        let limited = Webshop(rights: WebshopRights(limited: true))
        let two = [record("marketplace", allocation: 4), record("own-shop")]
        XCTAssertEqual(WebshopRules.check(.update(index: 1, channel: "own-shop", .editionAllocation(3)), webshop: limited, channels: two, list: seeds),
                       .allowed(note: nil), "7 across channels is the cap")
        XCTAssertNotNil(WebshopRules.check(.update(index: 1, channel: "own-shop", .editionAllocation(4)), webshop: limited, channels: two, list: seeds).reason,
                        "8 across channels is refused")
        XCTAssertNotNil(WebshopRules.check(.update(index: 0, channel: "marketplace", .sold(5)), webshop: limited, channels: two, list: seeds).reason,
                        "sold above the allocation")
        XCTAssertEqual(WebshopRules.check(.update(index: 0, channel: "marketplace", .sold(4)), webshop: limited, channels: two, list: seeds), .allowed(note: nil))
        let sold = [record("marketplace", allocation: 4, sold: 3)]
        XCTAssertNotNil(WebshopRules.check(.update(index: 0, channel: "marketplace", .editionAllocation(2)), webshop: limited, channels: sold, list: seeds).reason,
                        "an allocation never goes below what has sold")
        XCTAssertNotNil(WebshopRules.check(.update(index: 0, channel: "marketplace", .editionAllocation(2)), webshop: Webshop(), channels: sold, list: seeds).reason,
                        "sold is sold, limited edition or not")
        XCTAssertNotNil(WebshopRules.check(.update(index: 0, channel: "marketplace", .editionAllocation(-1)), webshop: limited, channels: sold, list: seeds).reason)
        XCTAssertNotNil(WebshopRules.check(.update(index: 0, channel: "marketplace", .sold(-1)), webshop: limited, channels: sold, list: seeds).reason)
        XCTAssertNotNil(WebshopRules.check(.update(index: 0, channel: "stock", .sold(1)), webshop: limited, channels: sold, list: seeds).reason,
                        "a record that is not the one shown is never changed")
        XCTAssertNotNil(WebshopRules.check(.update(index: 5, channel: "marketplace", .sold(1)), webshop: limited, channels: sold, list: seeds).reason)
        XCTAssertNotNil(WebshopRules.check(.update(index: 0, channel: "marketplace", .date("25/11/2026")), webshop: limited, channels: sold, list: seeds).reason)
        // On a photo that is not a limited edition, an allocation is allowed with a note (and a warning once saved).
        guard case let .allowed(note) = WebshopRules.check(.update(index: 0, channel: "marketplace", .editionAllocation(2)), webshop: Webshop(),
                                                          channels: [record("marketplace")], list: seeds) else { return XCTFail("allowed") }
        XCTAssertNotNil(note)
        XCTAssertFalse(WebshopRules.warnings(webshop: Webshop(), channels: [record("marketplace", allocation: 2)], list: seeds).isEmpty)
    }

    func testARefusedEditWritesNothing() async throws {
        let start: [String: Any] = ["version": 1, "photos": ["finals": [key: [
            "webshop": ["include": true, "rights": ["limited": true]],
            "channels": [["channel": "marketplace", "edition_allocation": 4], ["channel": "own-shop", "edition_allocation": 3]],
        ]]]]
        let shoot = try shoot("Capped", picks: start)
        let before = try bytes(shoot)
        let library = library()
        await library.reloadPicks(of: shoot)
        let reason = await expectRefused(library.setChannels(.update(index: 1, channel: "own-shop", .editionAllocation(4)), for: key, in: shoot, list: seeds))
        XCTAssertEqual(reason?.contains("7"), true, reason ?? "")
        XCTAssertEqual(try bytes(shoot), before)
        XCTAssertEqual(library.channels(of: shoot)[key]?.map(\.editionAllocation), [4, 3], "memory unchanged")
        _ = await expectRefused(library.setWebshop(.right(.digital, true), for: key, in: shoot, list: seeds))
        XCTAssertEqual(try bytes(shoot), before)
        XCTAssertEqual(library.webshop(of: shoot)[key]?.rights, WebshopRights(limited: true))
    }

    /// Data already over a cap is reported by `warnings` and never changed by a write of something else.
    func testDataOverACapOnDiskWarnsAndIsLeftAsItIs() async throws {
        let overCap: [[String: Any]] = [["channel": "marketplace", "edition_allocation": 5, "sold": 6], ["channel": "stock", "edition_allocation": 5]]
        let edition: [String: Any] = ["size": 12, "public": 8, "keeper": 1, "exhibition": 2]
        let start: [String: Any] = ["version": 1, "photos": ["finals": [key: [
            "webshop": ["include": true, "rights": ["limited": true, "digital": true], "edition": edition], "channels": overCap,
        ]]]]
        let shoot = try shoot("Over", picks: start)
        let library = library()
        await library.reloadPicks(of: shoot)
        let warnings = WebshopRules.warnings(webshop: library.webshop(of: shoot)[key], channels: library.channels(of: shoot)[key] ?? [], list: seeds)
        XCTAssertGreaterThanOrEqual(warnings.count, 4, warnings.joined(separator: "\n"))
        for warning in warnings { XCTAssertFalse(warning.contains("\u{2014}")) }
        try await library.setWebshop(.title("Kept as it is"), for: key, in: shoot, list: seeds).value
        let final = try XCTUnwrap(entry(try json(shoot), "finals", key))
        same(final["channels"], overCap)
        same((final["webshop"] as? [String: Any])?["edition"], edition)
        same((final["webshop"] as? [String: Any])?["rights"], ["limited": true, "digital": true])
    }

    func testAReductionIsAlwaysAllowedEvenWhenDiskIsOverTheCap() {
        let limited = Webshop(rights: WebshopRights(limited: true))
        let over = [record("marketplace", allocation: 5), record("stock", allocation: 5)]
        XCTAssertEqual(WebshopRules.check(.update(index: 0, channel: "marketplace", .editionAllocation(3)), webshop: limited, channels: over, list: seeds),
                       .allowed(note: nil), "10 across channels before, 8 after: still a reduction")
        XCTAssertEqual(WebshopRules.check(.update(index: 0, channel: "marketplace", .editionAllocation(5)), webshop: limited, channels: over, list: seeds),
                       .allowed(note: nil), "no change is not a raise")
        XCTAssertNotNil(WebshopRules.check(.update(index: 0, channel: "marketplace", .editionAllocation(6)), webshop: limited, channels: over, list: seeds).reason,
                        "raising it is refused")
    }

    func testHugeCountsReadAsAbsentAndNeverTrapASum() async throws {
        XCTAssertEqual(WebshopJSON.count(NSNumber(value: 1_000_000)), 1_000_000)
        XCTAssertNil(WebshopJSON.count(NSNumber(value: 1_000_001)))
        XCTAssertNil(WebshopJSON.count(NSNumber(value: Int.max)))
        XCTAssertNil(WebshopJSON.count(NSNumber(value: 9_000_000_000_000_000_000 as Int)))

        let start: [String: Any] = ["version": 1, "photos": ["finals": [key: [
            "webshop": ["include": true, "rights": ["limited": true]],
            "channels": [["channel": "marketplace", "edition_allocation": Int.max - 1, "sold": Int.max], ["channel": "stock", "edition_allocation": 2]],
        ]]]]
        let shoot = try shoot("Huge", picks: start)
        let before = try bytes(shoot)
        let read = try XCTUnwrap(PhotoshootPicks.readChecked(in: shoot.folder))
        let records = try XCTUnwrap(read.channels[key])
        XCTAssertNil(records[0].editionAllocation, "read as absent")
        XCTAssertNil(records[0].sold)
        XCTAssertEqual(records[1].editionAllocation, 2)
        let library = library()
        await library.reloadPicks(of: shoot)
        _ = await expectRefused(library.setChannels(.update(index: 1, channel: "stock", .editionAllocation(Int.max)), for: key, in: shoot, list: seeds))
        XCTAssertEqual(try bytes(shoot), before, "the value on disk is left alone")
        // A sum that would overflow is refused, not trapped, even from memory the reader never produced.
        let huge = [record("marketplace", allocation: Int.max), record("stock", allocation: Int.max)]
        let limited = Webshop(rights: WebshopRights(limited: true))
        let mixed = [record("marketplace", allocation: Int.max), record("stock", allocation: 1)]
        XCTAssertNotNil(WebshopRules.check(.update(index: 1, channel: "stock", .editionAllocation(Int.max)), webshop: limited, channels: mixed, list: seeds).reason)
        XCTAssertFalse(WebshopRules.warnings(webshop: limited, channels: huge, list: seeds).isEmpty)
    }

    func testTheNotesReachTheCaller() async throws {
        let start: [String: Any] = ["version": 1, "photos": ["finals": [key: [
            "webshop": ["include": true, "rights": ["limited": true]], "channels": [["channel": "marketplace"]],
        ]]]]
        let shoot = try shoot("Notes", picks: start)
        let library = library()
        await library.reloadPicks(of: shoot)
        let add = library.setChannels(.add(channel: "pexels"), for: key, in: shoot, list: seeds)
        try await add.value
        XCTAssertEqual(add.note?.contains("Pexels"), true, add.note ?? "nil")
        let plain = library.setChannels(.add(channel: "stock"), for: key, in: shoot, list: seeds)
        try await plain.value
        XCTAssertNil(plain.note)

        let open = try self.shoot("NotesOpen", picks: ["version": 1, "photos": ["finals": [key: ["channels": [["channel": "marketplace"]]]]]])
        await library.reloadPicks(of: open)
        let allocation = library.setChannels(.update(index: 0, channel: "marketplace", .editionAllocation(2)), for: key, in: open, list: seeds)
        try await allocation.value
        XCTAssertNotNil(allocation.note, "the not-a-limited-edition note comes back")
        XCTAssertNotNil(WebshopRules.check(.add(channel: "pexels"), webshop: Webshop(rights: WebshopRights(limited: true)), channels: [], list: seeds).note)
        XCTAssertNil(WebshopRules.check(.add(channel: "pexels"), webshop: Webshop(), channels: [], list: seeds).note)
    }

    func testADuplicateChannelIsRefused() async throws {
        let shoot = try shoot("Dupe", picks: ["version": 1, "photos": ["finals": [key: ["channels": [["channel": "marketplace"]]]]]])
        let before = try bytes(shoot)
        let library = library()
        await library.reloadPicks(of: shoot)
        let reason = await expectRefused(library.setChannels(.add(channel: "marketplace"), for: key, in: shoot, list: seeds))
        XCTAssertEqual(reason?.contains("already"), true, reason ?? "")
        XCTAssertEqual(try bytes(shoot), before)
        XCTAssertEqual(library.channels(of: shoot)[key]?.count, 1)
    }

    /// Memory disagrees with a picks.json changed behind its back: the write is judged against the file.
    func testStaleMemoryIsCheckedAgainstTheFileAndReloaded() async throws {
        let memoryState: [String: Any] = ["version": 1, "photos": ["finals": [key: [
            "webshop": ["include": true, "rights": ["limited": true]],
            "channels": [["channel": "marketplace", "edition_allocation": 1], ["channel": "own-shop", "edition_allocation": 1]],
        ]]]]
        let shoot = try shoot("Stale", picks: memoryState)
        let library = library()
        await library.reloadPicks(of: shoot)
        let fileState: [String: Any] = ["version": 1, "photos": ["finals": [key: [
            "webshop": ["include": true, "rights": ["limited": true]],
            "channels": [["channel": "marketplace", "edition_allocation": 4], ["channel": "own-shop", "edition_allocation": 3]],
        ]]]]
        try JSONSerialization.data(withJSONObject: fileState).write(to: shoot.folder.appending(path: PhotoshootPicks.fileName))
        let before = try bytes(shoot)
        let outcome = library.setChannels(.update(index: 1, channel: "own-shop", .editionAllocation(4)), for: key, in: shoot, list: seeds)
        XCTAssertTrue(WebshopRules.check(.update(index: 1, channel: "own-shop", .editionAllocation(4)), webshop: library.webshop(of: shoot)[key],
                                         channels: [record("marketplace", allocation: 1), record("own-shop", allocation: 1)], list: seeds).reason == nil,
                      "memory alone would have allowed it")
        let reason = await expectRefused(outcome)
        XCTAssertEqual(reason?.contains("7"), true, reason ?? "")
        XCTAssertEqual(try bytes(shoot), before, "the file's bytes are unchanged")
        XCTAssertEqual(library.channels(of: shoot)[key]?.map(\.editionAllocation), [4, 3], "memory reloaded from the file")
    }

    func testTheChannelsKeyIsNeverWrittenToUserDefaults() throws {
        let folder = root.appending(path: "Prefs", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = "LightTableWebshopC1-\(UUID().uuidString)"
        let mirror = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { mirror.removePersistentDomain(forName: suite) }
        let store = PreferencesStore(folder: folder, mirror: mirror)
        store.set(false, forKey: "showDemo")
        SalesChannel.save([SalesChannel(id: "marketplace", name: "Marketplace")], in: store)
        XCTAssertNotNil(mirror.object(forKey: "showDemo"), "control: other keys are mirrored")
        XCTAssertNil(mirror.object(forKey: SalesChannel.preferencesKey), "channels stays in the file only")
        XCTAssertEqual(SalesChannel.list(in: PreferencesStore(folder: folder)).map(\.id), ["marketplace"])
    }

    // MARK: Lenient reading

    func testMalformedBlocksReadAsAbsentAndAreLeftOnDisk() async throws {
        let channels: [Any] = ["a string", ["channel": 3, "sold": -2, "edition_allocation": 2.5, "status": "on_hold", "date": "25/11/2026", "url": 7],
                               ["channel": "stock", "sold": true, "status": "listed"]]
        let block: [String: Any] = ["include": "yes", "title": 5, "rights": ["limited": "true", "print": 1], "edition": "ten"]
        let shoot = try shoot("Odd", picks: ["version": 1, "photos": ["finals": [key: ["webshop": block, "channels": channels]]]])
        let read = try XCTUnwrap(PhotoshootPicks.readChecked(in: shoot.folder))
        let webshop = try XCTUnwrap(read.webshop[key], "a block is there, read as well as it can be")
        XCTAssertFalse(webshop.include)
        XCTAssertEqual(webshop.title, "")
        XCTAssertEqual(webshop.rights, WebshopRights())
        XCTAssertNil(webshop.edition)
        let records = try XCTUnwrap(read.channels[key])
        XCTAssertEqual(records.count, 3, "one per entry, so positions match the file")
        XCTAssertFalse(records[0].readable)
        XCTAssertNil(records[1].channel)
        XCTAssertNil(records[1].sold)
        XCTAssertNil(records[1].editionAllocation)
        XCTAssertNil(records[1].status)
        XCTAssertNil(records[1].date)
        XCTAssertNil(records[1].url)
        XCTAssertEqual(records[2].channel, "stock")
        XCTAssertNil(records[2].sold)
        XCTAssertEqual(records[2].status, .listed)

        let library = library()
        await library.reloadPicks(of: shoot)
        try await library.setWebshop(.include(true), for: key, in: shoot, list: seeds).value
        let final = try XCTUnwrap(entry(try json(shoot), "finals", key))
        let saved = try XCTUnwrap(final["webshop"] as? [String: Any])
        XCTAssertEqual(saved["include"] as? Bool, true, "the requested change")
        XCTAssertEqual(saved["title"] as? Int, 5)
        same(saved["rights"], block["rights"])
        XCTAssertEqual(saved["edition"] as? String, "ten", "an edition of another kind is left, not replaced")
        same(final["channels"], channels)
        let refused = await expectRefused(library.setChannels(.update(index: 0, channel: "a string", .sold(1)), for: key, in: shoot, list: seeds))
        XCTAssertNotNil(refused)
    }

    // MARK: Refused like any other picks.json write

    func testANewerOrForeignPicksJsonIsNeverWritten() async throws {
        let cases: [(String, [String: Any])] = [
            ("Newer", ["version": 2, "photos": ["finals": [key: ["rating": 3]]]]),
            ("ForeignEntry", ["version": 1, "photos": ["finals": [key: "theirs"]]]),
            ("ForeignSide", ["version": 1, "photos": ["finals": ["a", "list"]]]),
            ("ForeignBlock", ["version": 1, "photos": ["finals": [key: ["webshop": "theirs"]]]]),
            ("ForeignRights", ["version": 1, "photos": ["finals": [key: ["webshop": ["rights": [true]]]]]]),
            ("ForeignChannels", ["version": 1, "photos": ["finals": [key: ["channels": ["a": 1]]]]]),
        ]
        for (name, start) in cases {
            let shoot = try shoot(name, picks: start)
            let before = try bytes(shoot)
            let library = library()
            await library.reloadPicks(of: shoot)
            let task = switch name {
            case "ForeignRights": library.setWebshop(.right(.print, true), for: key, in: shoot, list: seeds)
            case "ForeignChannels": library.setChannels(.add(channel: "stock"), for: key, in: shoot, list: seeds)
            default: library.setWebshop(.include(true), for: key, in: shoot, list: seeds)
            }
            let refused = await expectRefused(task)
            XCTAssertNotNil(refused, name)
            XCTAssertEqual(try bytes(shoot), before, name)
            XCTAssertNotNil(library.picksProblem(of: shoot), "\(name): said on the screen")
        }
    }

    // MARK: Filter

    func testTheLicensedFilterAndAnyContentShowingEverything() {
        let any = PhotoMarksFilter()
        XCTAssertTrue(any.passes(rating: 0, content: [], licensed: false), "Any Content shows every photo")
        XCTAssertTrue(any.passes(rating: 0, content: ["explicit"], licensed: true))
        XCTAssertTrue(any.passes(rating: 0, content: []), "existing callers unchanged")
        let licensed = PhotoMarksFilter(content: .licensed)
        XCTAssertEqual(PhotoMarksFilter.Content.licensed.label, "Licensed photos")
        XCTAssertTrue(licensed.passes(rating: 0, content: [], licensed: true))
        XCTAssertFalse(licensed.passes(rating: 5, content: [], licensed: false))
        XCTAssertTrue(WebshopRules.isLicensed(Webshop(include: true)))
        XCTAssertFalse(WebshopRules.isLicensed(Webshop(include: false, rights: WebshopRights(print: true))))
        XCTAssertFalse(WebshopRules.isLicensed(nil))
        XCTAssertTrue(PhotoMarksFilter.Content.all.contains(.licensed), "offered on screen since C1b")
    }

    // MARK: The channel list in preferences.json

    func testTheChannelListLivesInPreferencesAndStartsEmpty() throws {
        let folder = root.appending(path: "AppSupport", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: PreferencesStore.fileName)

        XCTAssertEqual(SalesChannel.list(in: PreferencesStore(folder: folder)), [], "absent: none")

        let file: [String: Any] = ["version": 1, "migratedFromDefaults": true, "showDemo": false, "zzOther": ["kept": 1],
                                   "channels": [["id": "marketplace", "name": "Marketplace Art", "released_free": false, "exclusive": true, "zzTerms": "x"],
                                                "not a channel"]]
        try JSONSerialization.data(withJSONObject: file).write(to: url)
        let store = PreferencesStore(folder: folder)
        let list = SalesChannel.list(in: store)
        XCTAssertEqual(list, [SalesChannel(id: "marketplace", name: "Marketplace Art", releasedFree: false, exclusive: true)])

        SalesChannel.save(list + [SalesChannel(id: "pexels", name: "Pexels", releasedFree: true, note: "Pexels License")], in: store)
        let saved = try XCTUnwrap(JSONFile.read(url))
        XCTAssertEqual(saved["showDemo"] as? Bool, false)
        same(saved["zzOther"], ["kept": 1])
        let entries = try XCTUnwrap(saved["channels"] as? [Any])
        same(entries[0], ["id": "marketplace", "name": "Marketplace Art", "released_free": false, "exclusive": true, "zzTerms": "x"])
        same(entries[1], ["id": "pexels", "name": "Pexels", "released_free": true, "note": "Pexels License"])
        XCTAssertEqual(entries.last as? String, "not a channel", "an entry this version can't read is kept")
        XCTAssertEqual(SalesChannel.list(in: PreferencesStore(folder: folder)).map(\.id), ["marketplace", "pexels"])

        for malformed: Any in ["oops", ["a": 1], [1, 2]] {
            var odd = file
            odd["channels"] = malformed
            try JSONSerialization.data(withJSONObject: odd).write(to: url)
            XCTAssertEqual(SalesChannel.list(in: PreferencesStore(folder: folder)), [], "malformed reads as absent")
        }
        XCTAssertEqual(SalesChannel.list(in: PreferencesStore(folder: nil)), [])
    }

    // MARK: Nothing talks out

    func testTheNewSourcesHaveNoNetworkSymbols() throws {
        let model = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "LightTable/Model")
        let source = try String(contentsOf: model.appending(path: "Webshop.swift"), encoding: .utf8)
        for symbol in ["URLSession", "URLRequest", "Process(", "NWConnection", "Network", "http", "ssh", "Socket", "CFStream", "WKWebView", "NSTask"] {
            XCTAssertFalse(source.contains(symbol), "\(symbol) in Webshop.swift")
        }
    }
}
