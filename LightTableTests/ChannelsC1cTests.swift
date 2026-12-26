import XCTest

final class ChannelRowStateTests: XCTestCase {
    private let list = SalesChannel.examples

    func testKnownChannelShowsItsNameAndFreeFlag() throws {
        let row = try XCTUnwrap(ChannelRowState.make(record: ChannelRecord(channel: "pexels", status: .listed, sold: 2), list: list))
        XCTAssertEqual(row.name, "Pexels")
        XCTAssertTrue(row.releasedFree)
        XCTAssertEqual(row.statusLabel, "Listed")
        XCTAssertEqual(row.sold, 2)
    }

    func testUnknownChannelShowsItsId() throws {
        let row = try XCTUnwrap(ChannelRowState.make(record: ChannelRecord(channel: "gone"), list: list))
        XCTAssertEqual(row.name, "gone")
        XCTAssertFalse(row.releasedFree)
        XCTAssertNil(row.status)
    }

    func testUnreadableOrNamelessRecordsAreNotEditable() {
        XCTAssertNil(ChannelRowState.make(record: ChannelRecord(readable: false), list: list))
        XCTAssertNil(ChannelRowState.make(record: ChannelRecord(), list: list))
    }

    func testAddableLeavesOutChannelsAlreadyRecorded() {
        let addable = ChannelRowState.addable(records: [ChannelRecord(channel: "marketplace")], list: list)
        XCTAssertFalse(addable.contains { $0.id == "marketplace" })
        XCTAssertEqual(addable.count, list.count - 1)
    }
}

final class ChannelFieldCommitTests: XCTestCase {
    func testNeverEditedGivesNil() {
        XCTAssertNil(ChannelFieldCommit.valueToCommit(draft: "stale", edited: false, saved: "old" as String?))
        XCTAssertNil(ChannelFieldCommit.valueToCommit(draft: "9", edited: false, saved: 3 as Int?))
    }

    func testStaleDraftIsNotWrittenWhenItEqualsWhatIsSaved() {
        XCTAssertNil(ChannelFieldCommit.valueToCommit(draft: " same ", edited: true, saved: "same" as String?))
        XCTAssertNil(ChannelFieldCommit.valueToCommit(draft: "3", edited: true, saved: 3 as Int?))
        XCTAssertNil(ChannelFieldCommit.valueToCommit(draft: "", edited: true, saved: nil as String?))
    }

    func testEditedDifferentTextIsWrittenTrimmed() {
        XCTAssertEqual(ChannelFieldCommit.valueToCommit(draft: " new ", edited: true, saved: "old" as String?), "new")
    }

    func testNonNumberRevertsWithoutWriting() {
        XCTAssertNil(ChannelFieldCommit.valueToCommit(draft: "abc", edited: true, saved: 3 as Int?))
        XCTAssertNil(ChannelFieldCommit.valueToCommit(draft: "", edited: true, saved: 3 as Int?))
        XCTAssertNil(ChannelFieldCommit.valueToCommit(draft: "2.5", edited: true, saved: 3 as Int?))
    }

    func testNegativeIsPassedOnAndRefusedByTheRuleNotClamped() {
        XCTAssertEqual(ChannelFieldCommit.valueToCommit(draft: "-1", edited: true, saved: 3 as Int?), -1)
        let records = [ChannelRecord(channel: "marketplace", status: .planned)]
        let verdict = WebshopRules.check(.update(index: 0, channel: "marketplace", .editionAllocation(-1)),
                                         webshop: Webshop(include: true, rights: WebshopRights(limited: true)),
                                         channels: records, list: SalesChannel.examples)
        XCTAssertNotNil(verdict.reason)
    }

    func testTheNewFilesUseNoNetworkOrProcessSymbols() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for name in ["Model/ChannelRowState.swift", "Model/ChannelsOverview.swift", "Views/ChannelRecordsEditor.swift",
                     "Views/ChannelsOverviewSection.swift"] {
            let text = try String(contentsOf: root.appending(path: "LightTable/" + name), encoding: .utf8)
            for symbol in ["URLSession", "Process", "NWConnection", "ssh", "NSWorkspace"] {
                XCTAssertFalse(text.contains(symbol), "\(symbol) must not appear in \(name)")
            }
        }
    }
}

final class ChannelsOverviewTests: XCTestCase {
    private let list = SalesChannel.examples

    private func rows(_ webshop: [String: Webshop], _ channels: [String: [ChannelRecord]],
                      channel: String? = nil, status: ChannelStatus? = nil) -> [ChannelsOverviewRow] {
        ChannelsOverview.rows(webshop: webshop, channels: channels, list: list, filterChannel: channel, filterStatus: status)
    }

    func testIncludeOnlyPhotoWithNoRecordsIsShown() {
        let result = rows(["b.jpg": Webshop(include: true, title: "B")], [:])
        XCTAssertEqual(result.map(\.key), ["b.jpg"])
        XCTAssertEqual(result[0].channelsText, "")
        XCTAssertEqual(result[0].totalSold, 0)
    }

    func testPhotoNeitherIncludedNorOnAChannelIsNotShown() {
        XCTAssertTrue(rows(["a.jpg": Webshop(include: false)], ["c.jpg": []]).isEmpty)
    }

    func testRecordsWithoutIncludeAreShownWithShortText() {
        let result = rows([:], ["x/a.jpg": [ChannelRecord(channel: "marketplace", status: .listed), ChannelRecord(channel: "zz", status: .planned)]])
        XCTAssertEqual(result[0].fileName, "a.jpg")
        XCTAssertEqual(result[0].channelsText, "Marketplace: Listed, zz: Planned")
    }

    func testFilterByChannelAndByStatus() {
        let channels = ["a.jpg": [ChannelRecord(channel: "marketplace", status: .listed)],
                        "b.jpg": [ChannelRecord(channel: "stock", status: .planned)],
                        "c.jpg": [ChannelRecord(channel: "stock", status: .listed)]]
        XCTAssertEqual(rows([:], channels, channel: "stock").map(\.key), ["b.jpg", "c.jpg"])
        XCTAssertEqual(rows([:], channels, status: .listed).map(\.key), ["a.jpg", "c.jpg"])
        XCTAssertEqual(rows([:], channels, channel: "stock", status: .listed).map(\.key), ["c.jpg"])
        XCTAssertTrue(rows(["d.jpg": Webshop(include: true)], [:], channel: "stock").isEmpty)
    }

    func testRemainingOnlyWhenLimitedAndSoldIsTheSum() {
        let records = [ChannelRecord(channel: "marketplace", editionAllocation: 3, sold: 1), ChannelRecord(channel: "stock", editionAllocation: 2, sold: 2)]
        let limited = rows(["a.jpg": Webshop(include: true, rights: WebshopRights(limited: true))], ["a.jpg": records])
        XCTAssertEqual(limited[0].remaining, 2)
        XCTAssertEqual(limited[0].remainingText, "2")
        XCTAssertEqual(limited[0].totalSold, 3)
        let open = rows(["a.jpg": Webshop(include: true)], ["a.jpg": records])
        XCTAssertNil(open[0].remaining)
        XCTAssertEqual(open[0].remainingText, "-")
    }

    func testIsEditedNeverTrueForAReseedOrTypingBack() {
        XCTAssertFalse(ChannelFieldCommit.isEdited(draft: "old", saved: "old", focused: true))
        XCTAssertTrue(ChannelFieldCommit.isEdited(draft: "new", saved: "old", focused: true))
        XCTAssertFalse(ChannelFieldCommit.isEdited(draft: "old", saved: "old", focused: true))
        XCTAssertFalse(ChannelFieldCommit.isEdited(draft: "new", saved: "old", focused: false))
    }

    func testAStaleIndexAndChannelPairIsRefusedAfterAReorderOrRemoval() {
        let shop = Webshop(include: true, rights: WebshopRights(limited: true))
        let before = [ChannelRecord(channel: "marketplace"), ChannelRecord(channel: "stock"), ChannelRecord(channel: "pexels")]
        let removed = [ChannelRecord(channel: "stock"), ChannelRecord(channel: "pexels")]
        let reordered = [ChannelRecord(channel: "stock"), ChannelRecord(channel: "marketplace"), ChannelRecord(channel: "pexels")]
        let change = ChannelChange.update(index: 1, channel: "stock", .url("https://x.example"))
        XCTAssertNil(WebshopRules.check(change, webshop: shop, channels: before, list: SalesChannel.examples).reason)
        for list in [removed, reordered] {
            let verdict = WebshopRules.check(change, webshop: shop, channels: list, list: SalesChannel.examples)
            XCTAssertEqual(verdict.reason, "That channel record has changed since it was shown, so nothing was saved.")
        }
    }

    func testCountsAboveTheCeilingAreRefusedAndTheCeilingItselfIsAllowed() {
        let records = [ChannelRecord(channel: "marketplace", editionAllocation: 5, sold: 1)]
        for limited in [true, false] {
            let shop = Webshop(include: true, rights: WebshopRights(limited: limited))
            for field in [ChannelField.editionAllocation(1_000_001), .sold(1_000_001)] {
                let verdict = WebshopRules.check(.update(index: 0, channel: "marketplace", field), webshop: shop, channels: records, list: SalesChannel.examples)
                XCTAssertEqual(verdict.reason, "A count can't be more than 1,000,000.")
            }
        }
        let shop = Webshop(include: true, rights: WebshopRights())
        XCTAssertNil(WebshopRules.check(.update(index: 0, channel: "marketplace", .sold(1_000_000)), webshop: shop, channels: records, list: SalesChannel.examples).reason)
    }

    func testRowsAreSortedByKeyStably() {
        let result = rows(["m.jpg": Webshop(include: true), "a.jpg": Webshop(include: true)], ["z.jpg": [ChannelRecord(channel: "stock")]])
        XCTAssertEqual(result.map(\.key), ["a.jpg", "m.jpg", "z.jpg"])
    }
}

/// Slice S3: the X on a channel record, confirmed by Remove in the panel's note slot. Fake photoshoots in a temporary
/// folder of the test's own; nothing is ever deleted.
@MainActor
final class ChannelRemoveS3Tests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let key = "Day 1/Shot One.JPG"
    private let seeds = SalesChannel.examples
    private let stale = "That channel record has changed since it was shown, so nothing was removed."

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableChannelRemoveS3-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private var start: [String: Any] {
        ["version": 1, "photoshoot": "shoot-harbour", "zzTop": ["kept": true],
         "photos": [
            "originals": ["A.CR3": ["rating": 1]],
            "finals": [
                key: ["rating": 4, "zzNote": "theirs",
                      "webshop": ["include": true, "title": "Neon Halo",
                                  "rights": ["limited": true, "print": false, "digital": false, "commercial": false]],
                      "channels": [
                        ["channel": "marketplace", "status": "listed", "edition_allocation": 3, "sold": 2, "zzChannel": "x"],
                        ["channel": "stock", "status": "submitted", "note": "Theirs", "zzStills": [1, 2]],
                        ["channel": "pexels", "status": "planned", "url": "https://example.com/p", "zzPexels": true],
                      ]],
                "Other.jpg": ["rating": 2, "channels": [["channel": "stock", "status": "listed"]]],
            ],
         ]]
    }

    private func library() -> Library {
        let settings = root.appending(path: "Settings")
        return Library(persist: false, showDemo: false, personas: PersonaRegistry(folder: settings, keys: KeyStore.memory().store),
                       places: StoragePlaces(folder: settings))
    }

    private func shoot() throws -> Photoshoot {
        let folder = root.appending(path: "Harbour", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: start).write(to: folder.appending(path: PhotoshootPicks.fileName))
        return Photoshoot(folder: folder, record: PhotoshootRecord(json: ["id": "shoot-harbour", "name": "Harbour"]))
    }

    private func url(_ shoot: Photoshoot) -> URL { shoot.folder.appending(path: PhotoshootPicks.fileName) }
    private func json(_ shoot: Photoshoot) throws -> [String: Any] { try XCTUnwrap(JSONFile.read(url(shoot))) }
    private func bytes(_ shoot: Photoshoot) throws -> Data { try Data(contentsOf: url(shoot)) }

    private func records(_ json: [String: Any], _ key: String) -> [Any] {
        ((((json["photos"] as? [String: Any])?["finals"] as? [String: Any])?[key] as? [String: Any])?["channels"] as? [Any]) ?? []
    }

    private func encoded(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) }

    private func same(_ a: Any?, _ b: Any?, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(NSDictionary(dictionary: ["v": a ?? NSNull()]), NSDictionary(dictionary: ["v": b ?? NSNull()]), message, file: file, line: line)
    }

    private func expectRefused(_ outcome: WebshopOutcome, file: StaticString = #filePath, line: UInt = #line) async -> String? {
        do {
            try await outcome.value
            XCTFail("refused", file: file, line: line)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// The path the X and Remove take: ask about the record as memory shows it (or `shown`), then send what Remove gives.
    private func remove(_ index: Int, shown: ChannelRecord? = nil, _ library: Library, _ shoot: Photoshoot) throws -> WebshopOutcome {
        let record = try shown ?? XCTUnwrap(library.channels(of: shoot)[key]?[index])
        var ask = ChannelRemovalAsk()
        ask.ask(index: index, shown: record, name: record.channel ?? "")
        let change = try XCTUnwrap(ask.remove(XCTUnwrap(ask.pending)))
        return library.setChannels(change, for: key, in: shoot, list: seeds)
    }

    /// Another tool (another Mac, a hand edit) rewrites this final's channel list on disk; memory keeps what it read.
    private func writeOnDisk(_ channels: [Any], _ shoot: Photoshoot) throws {
        var moved = start
        var photos = moved["photos"] as! [String: Any]
        var finals = photos["finals"] as! [String: Any]
        var entry = finals[key] as! [String: Any]
        entry["channels"] = channels
        finals[key] = entry
        photos["finals"] = finals
        moved["photos"] = photos
        try JSONSerialization.data(withJSONObject: moved).write(to: url(shoot))
    }

    func testTheQuestionNamesTheRecordAndWhatIsInIt() {
        let full = ChannelRemovalConfirm(index: 0, shown: ChannelRecord(channel: "marketplace", editionAllocation: 3, sold: 2), name: "Marketplace Art")
        XCTAssertEqual(full.question, "Remove the Marketplace Art record (3 allocated, 2 sold)? This can't be undone; Withdrawn keeps it.")
        let sold = ChannelRemovalConfirm(index: 0, shown: ChannelRecord(channel: "stock", sold: 1), name: "Stock")
        XCTAssertEqual(sold.question, "Remove the Stock record (1 sold)? This can't be undone; Withdrawn keeps it.")
        let empty = ChannelRemovalConfirm(index: 0, shown: ChannelRecord(channel: "stock"), name: "Stock")
        XCTAssertEqual(empty.question, "Remove the Stock record? This can't be undone; Withdrawn keeps it.")
    }

    func testOneRemoveAnswersItsQuestionOnceAndKeepOrAnotherXSendsNothing() {
        var ask = ChannelRemovalAsk()
        ask.ask(index: 1, shown: ChannelRecord(channel: "stock"), name: "Stock")
        let first = ask.pending!
        XCTAssertEqual(ask.remove(first), .remove(index: 1, shown: ChannelRecord(channel: "stock")))
        XCTAssertNil(ask.remove(first), "a double click sends nothing the second time")

        ask.ask(index: 1, shown: ChannelRecord(channel: "stock"), name: "Stock")
        let kept = ask.pending!
        ask.keep()
        XCTAssertNil(ask.remove(kept))

        ask.ask(index: 0, shown: ChannelRecord(channel: "marketplace"), name: "Marketplace")
        let replaced = ask.pending!
        ask.ask(index: 0, shown: ChannelRecord(channel: "marketplace"), name: "Marketplace")
        XCTAssertNil(ask.remove(replaced), "a later question about the same record is a different one")
    }

    func testConfirmedRemoveDropsOnlyThatRecordAndKeepsEveryOtherByteForByte() async throws {
        let shoot = try shoot()
        let library = library()
        await library.reloadPicks(of: shoot)
        let before = try json(shoot)
        let kept = records(before, key)

        try await remove(1, library, shoot).value

        let after = try json(shoot)
        let left = records(after, key)
        XCTAssertEqual(left.count, 2)
        XCTAssertEqual(try encoded(left[0]), try encoded(kept[0]), "unknown keys and values kept exactly")
        XCTAssertEqual(try encoded(left[1]), try encoded(kept[2]))
        XCTAssertEqual(library.channels(of: shoot)[key]?.map(\.channel), ["marketplace", "pexels"], "memory matches the file")

        var expected = before
        var photos = expected["photos"] as! [String: Any]
        var finals = photos["finals"] as! [String: Any]
        var entry = finals[key] as! [String: Any]
        entry["channels"] = [kept[0], kept[2]]
        finals[key] = entry
        photos["finals"] = finals
        expected["photos"] = photos
        same(after, expected, "nothing else in picks.json changes, the other final's stills record included")
        XCTAssertEqual(after["version"] as? Int, 1)
    }

    func testAStaleIndexIsRefusedAndNothingChanges() async throws {
        let shoot = try shoot()
        let library = library()
        await library.reloadPicks(of: shoot)
        let bytes = try bytes(shoot)
        let memory = library.channels(of: shoot)[key]

        let reason = await expectRefused(try remove(3, shown: ChannelRecord(channel: "pexels"), library, shoot))
        XCTAssertEqual(reason, stale)
        XCTAssertEqual(try self.bytes(shoot), bytes)
        XCTAssertEqual(library.channels(of: shoot)[key], memory)
    }

    func testAStaleChannelIsRefusedAndNeverRetargeted() async throws {
        let shoot = try shoot()
        let library = library()
        await library.reloadPicks(of: shoot)
        let bytes = try bytes(shoot)

        let stills = try XCTUnwrap(library.channels(of: shoot)[key]?[1])
        let reason = await expectRefused(try remove(0, shown: stills, library, shoot))
        XCTAssertEqual(reason, stale, "index 0 is Marketplace, so the Stills record is not looked for elsewhere")
        XCTAssertEqual(try self.bytes(shoot), bytes)

        let list = records(start, key)
        try writeOnDisk([list[1], list[0], list[2]], shoot)
        let other = try self.bytes(shoot)

        let onDisk = await expectRefused(try remove(1, library, shoot))
        XCTAssertEqual(onDisk, stale, "another tool moved the records: what memory showed is checked against the file again")
        XCTAssertEqual(try self.bytes(shoot), other)
    }

    func testADuplicateMovedUpIsNeverRemovedInPlaceOfTheOneShown() async throws {
        let shoot = try shoot()
        try writeOnDisk([["channel": "stock", "status": "planned"], ["channel": "stock", "status": "listed", "sold": 5]], shoot)
        let library = library()
        await library.reloadPicks(of: shoot)
        let shown = try XCTUnwrap(library.channels(of: shoot)[key]?[0])

        try writeOnDisk([["channel": "stock", "status": "listed", "sold": 5]], shoot)
        let bytes = try bytes(shoot)
        await library.reloadPicks(of: shoot)
        XCTAssertEqual(library.channels(of: shoot)[key]?.first?.sold, 5, "memory caught up with the other Mac")

        let reason = await expectRefused(try remove(0, shown: shown, library, shoot))
        XCTAssertEqual(reason, stale)
        XCTAssertEqual(try self.bytes(shoot), bytes, "the record with 5 sold is still there")

        let library2 = self.library()
        try writeOnDisk([["channel": "stock", "status": "planned"], ["channel": "stock", "status": "listed", "sold": 5]], shoot)
        await library2.reloadPicks(of: shoot)
        try writeOnDisk([["channel": "stock", "status": "listed", "sold": 5]], shoot)
        let synced = try self.bytes(shoot)
        let inFile = await expectRefused(try remove(0, library2, shoot))
        XCTAssertEqual(inFile, stale, "memory still shows the planned one; the file now holds the sold one, and is checked again")
        XCTAssertEqual(try self.bytes(shoot), synced)
    }

    func testARecordWhoseContentsChangedSinceItWasShownIsNotRemoved() async throws {
        let shoot = try shoot()
        let library = library()
        await library.reloadPicks(of: shoot)
        let shown = try XCTUnwrap(library.channels(of: shoot)[key]?[1])

        var list = records(start, key)
        var stills = list[1] as! [String: Any]
        stills["sold"] = 3
        list[1] = stills
        try writeOnDisk(list, shoot)
        let bytes = try bytes(shoot)

        let inFile = await expectRefused(try remove(1, shown: shown, library, shoot))
        XCTAssertEqual(inFile, stale, "another Mac sold 3 since; memory has not seen it, the file has")
        XCTAssertEqual(try self.bytes(shoot), bytes)

        await library.reloadPicks(of: shoot)
        let inMemory = await expectRefused(try remove(1, shown: shown, library, shoot))
        XCTAssertEqual(inMemory, stale)
        XCTAssertEqual(try self.bytes(shoot), bytes)
    }

    func testAskingThenKeepingThroughTheRealPathWritesNothing() async throws {
        let shoot = try shoot()
        let library = library()
        await library.reloadPicks(of: shoot)
        let bytes = try bytes(shoot)
        let memory = library.channels(of: shoot)[key]

        var ask = ChannelRemovalAsk()
        ask.ask(index: 1, shown: try XCTUnwrap(memory?[1]), name: "Stock")
        let confirm = try XCTUnwrap(ask.pending)
        ask.keep()
        if let change = ask.remove(confirm) { try await library.setChannels(change, for: key, in: shoot, list: seeds).value }

        XCTAssertFalse(ask.isAsking)
        XCTAssertEqual(try self.bytes(shoot), bytes, "asking and keeping write nothing")
        XCTAssertEqual(library.channels(of: shoot)[key], memory)
    }

    func testRemovingTheLastRecordLeavesAnEmptyList() async throws {
        let shoot = try shoot()
        try writeOnDisk([["channel": "stock", "status": "planned", "zz": 1]], shoot)
        let library = library()
        await library.reloadPicks(of: shoot)

        try await remove(0, library, shoot).value

        let entry = try XCTUnwrap((((try json(shoot))["photos"] as? [String: Any])?["finals"] as? [String: Any])?[key] as? [String: Any])
        XCTAssertEqual((entry["channels"] as? [Any])?.count, 0)
        XCTAssertNotNil(entry["channels"], "written as \"channels\": []")
        XCTAssertEqual(entry["rating"] as? Int, 4)
        await library.reloadPicks(of: shoot)
        XCTAssertEqual(library.channels(of: shoot)[key], [])
    }

    func testAnUnreadableEntryInTheFileIsNeverRemoved() async throws {
        let shoot = try shoot()
        try writeOnDisk(["not a record", ["channel": "stock", "status": "planned"]], shoot)
        let library = library()
        await library.reloadPicks(of: shoot)
        let bytes = try bytes(shoot)
        XCTAssertEqual(library.channels(of: shoot)[key]?.first?.readable, false)

        let reason = await expectRefused(try remove(0, shown: ChannelRecord(readable: false), library, shoot))
        XCTAssertEqual(reason, stale)
        XCTAssertEqual(try self.bytes(shoot), bytes)

        try writeOnDisk([["channel": "stock", "status": "planned"]], shoot)
        let library2 = self.library()
        await library2.reloadPicks(of: shoot)
        try writeOnDisk(["not a record"], shoot)
        let replaced = try self.bytes(shoot)
        let inFile = await expectRefused(try remove(0, library2, shoot))
        XCTAssertEqual(inFile, stale, "memory says a record, the file now holds a string: refused in the write")
        XCTAssertEqual(try self.bytes(shoot), replaced)
    }

    func testWithdrawnStillWorksAndKeepsTheRecord() async throws {
        let shoot = try shoot()
        let library = library()
        await library.reloadPicks(of: shoot)

        try await library.setChannels(.update(index: 1, channel: "stock", .status(.withdrawn)), for: key, in: shoot, list: seeds).value

        let left = records(try json(shoot), key)
        XCTAssertEqual(left.count, 3)
        XCTAssertEqual((left[1] as? [String: Any])?["status"] as? String, "withdrawn")
        XCTAssertEqual((left[1] as? [String: Any])?["note"] as? String, "Theirs")
    }

    func testADraftCommittedBeforeTheRemovalLandsOnItsOwnRecord() async throws {
        let shoot = try shoot()
        let library = library()
        await library.reloadPicks(of: shoot)

        try await library.setChannels(.update(index: 2, channel: "pexels", .note("typed")), for: key, in: shoot, list: seeds).value
        try await remove(1, library, shoot).value

        let left = records(try json(shoot), key).map { $0 as! [String: Any] }
        XCTAssertEqual(left.map { $0["channel"] as? String }, ["marketplace", "pexels"])
        XCTAssertEqual(left[1]["note"] as? String, "typed")
        XCTAssertNil(left[0]["note"], "never on another record")
    }

    func testAStaleDraftAfterTheRemovalIsRefusedAndLandsNowhere() async throws {
        let shoot = try shoot()
        let library = library()
        await library.reloadPicks(of: shoot)
        try await remove(1, library, shoot).value
        let bytes = try bytes(shoot)

        for change in [ChannelChange.update(index: 2, channel: "pexels", .note("typed")),
                       .update(index: 1, channel: "stock", .note("typed"))] {
            let reason = await expectRefused(library.setChannels(change, for: key, in: shoot, list: seeds))
            XCTAssertEqual(reason, "That channel record has changed since it was shown, so nothing was saved.")
        }
        XCTAssertEqual(try self.bytes(shoot), bytes)
        XCTAssertNil(library.channels(of: shoot)[key]?[1].note)
    }

    func testTypingThenXAsksAboutTheCommittedRecordAndRemovesExactlyIt() async throws {
        let shoot = try shoot()
        let library = library()
        await library.reloadPicks(of: shoot)
        let kept = records(try json(shoot), key)

        // The X ends typing first; its draft commits, then the record is read again for the question.
        let typed = library.setChannels(.update(index: 0, channel: "marketplace", .sold(3)), for: key, in: shoot, list: seeds)
        var ask = ChannelRemovalAsk()
        ask.ask(index: 0, channel: "marketplace", in: library.channels(of: shoot)[key] ?? [], name: "Marketplace Art")
        try await typed.value
        let confirm = try XCTUnwrap(ask.pending)
        XCTAssertEqual(confirm.question, "Remove the Marketplace Art record (3 allocated, 3 sold)? This can't be undone; Withdrawn keeps it.")

        try await library.setChannels(XCTUnwrap(ask.remove(confirm)), for: key, in: shoot, list: seeds).value

        let left = records(try json(shoot), key)
        XCTAssertEqual(left.count, 2)
        XCTAssertEqual(try encoded(left[0]), try encoded(kept[1]))
        XCTAssertEqual(try encoded(left[1]), try encoded(kept[2]))
        XCTAssertEqual(library.channels(of: shoot)[key]?.map(\.channel), ["stock", "pexels"])
    }

    func testAnXWhoseRecordMovedAsksNothingAndWritesNothing() async throws {
        let shoot = try shoot()
        let library = library()
        await library.reloadPicks(of: shoot)
        try await remove(1, library, shoot).value
        let bytes = try bytes(shoot)

        var ask = ChannelRemovalAsk()
        ask.ask(index: 0, shown: ChannelRecord(channel: "marketplace"), name: "Marketplace")
        let now = library.channels(of: shoot)[key] ?? []
        ask.ask(index: 1, channel: "stock", in: now, name: "Stock")
        XCTAssertNil(ask.pending, "the X shown on stills now finds pexels there, so no question, and the earlier one is dropped")
        ask.ask(index: 2, channel: "pexels", in: now, name: "Pexels")
        XCTAssertNil(ask.pending, "past the end of the list")
        XCTAssertEqual(try self.bytes(shoot), bytes)
    }

    func testADraftCommittedAfterTheQuestionAsksAgainAboutTheSavedRecord() async throws {
        let shoot = try shoot()
        let library = library()
        await library.reloadPicks(of: shoot)
        let kept = records(try json(shoot), key)

        var ask = ChannelRemovalAsk()
        ask.ask(index: 0, channel: "marketplace", in: library.channels(of: shoot)[key] ?? [], name: "Marketplace Art")
        let early = try XCTUnwrap(ask.pending)
        XCTAssertEqual(early.question, "Remove the Marketplace Art record (3 allocated, 2 sold)? This can't be undone; Withdrawn keeps it.")

        let typed = ChannelChange.update(index: 0, channel: "marketplace", .sold(3))
        let outcome = library.setChannels(typed, for: key, in: shoot, list: seeds)
        ask.refresh(after: typed, in: library.channels(of: shoot)[key] ?? [])
        try await outcome.value
        let fresh = try XCTUnwrap(ask.pending)
        XCTAssertEqual(fresh.question, "Remove the Marketplace Art record (3 allocated, 3 sold)? This can't be undone; Withdrawn keeps it.")
        XCTAssertNil(ask.remove(early), "a Remove on the question from before the draft sends nothing")

        try await library.setChannels(XCTUnwrap(ask.remove(fresh)), for: key, in: shoot, list: seeds).value
        let left = records(try json(shoot), key)
        XCTAssertEqual(left.count, 2)
        XCTAssertEqual(try encoded(left[0]), try encoded(kept[1]))
        XCTAssertEqual(try encoded(left[1]), try encoded(kept[2]))
    }

    func testADraftOnAnotherRecordLeavesTheQuestionAlone() {
        var ask = ChannelRemovalAsk()
        let records = [ChannelRecord(channel: "marketplace", sold: 2), ChannelRecord(channel: "stock")]
        ask.ask(index: 0, channel: "marketplace", in: records, name: "Marketplace")
        let asked = ask.pending
        ask.refresh(after: .update(index: 1, channel: "stock", .note("typed")), in: records)
        ask.refresh(after: .add(channel: "pexels"), in: records)
        XCTAssertEqual(ask.pending?.token, asked?.token)
    }

    func testAnUnreadableRecordIsNeverAskedAbout() {
        var ask = ChannelRemovalAsk()
        let unreadable = ChannelRecord(channel: "marketplace", readable: false)
        ask.ask(index: 0, channel: "marketplace", in: [unreadable], name: "Marketplace")
        XCTAssertNil(ask.pending)
        ask.ask(index: 0, channel: "marketplace", in: [ChannelRecord(channel: "marketplace")], name: "Marketplace")
        ask.refresh(after: .update(index: 0, channel: "marketplace", .note("typed")), in: [unreadable])
        XCTAssertNil(ask.pending, "a record that became unreadable drops the question")
    }

    func testARecordWithSalesCanBeRemovedOnceConfirmed() {
        let record = ChannelRecord(channel: "marketplace", sold: 2)
        XCTAssertNil(WebshopRules.check(.remove(index: 0, shown: record), webshop: nil, channels: [record], list: seeds).reason)
    }
}
