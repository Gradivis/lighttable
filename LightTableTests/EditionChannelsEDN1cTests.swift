//
//  EditionChannelsEDN1cTests.swift
//  LightTableTests
//
//  EDN1c: the channels read the edition register, and picks.json `sold` counts are imported
//  into it once. Temporary folders only; the real settings and photoshoots are never opened.
//

import XCTest

@MainActor
final class EditionChannelsEDN1cTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let sha = "1a2b3c4d5e6f708192a3b4c5d6e7f8091a2b3c4d5e6f708192a3b4c5d6e7f809"
    private let list = SalesChannel.examples

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableEditionChannelsTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private var image: LicencePhoto { LicencePhoto(hash: sha, path: "/Shoots/Rooftops/Finals/IMG_1.jpg") }
    private var contents: EditionFile.Contents { EditionFile.read(in: root) }
    private var prints: [EditionPrint] { contents.prints(for: image) }
    private var fileData: Data? { try? Data(contentsOf: EditionFile.url(in: root)) }

    private func sale(_ number: Int? = nil, on channel: String = "marketplace", state: String = EditionPrint.sold) -> EditionPrint {
        EditionPrint(number: number, state: state, channel: channel)
    }

    private func seed(_ list: [EditionPrint]) throws {
        for print in list { try EditionFile.apply(.record(print, photo: image, limited: true), in: root) }
    }

    private func importSold(_ counts: [String: Int], photo: LicencePhoto? = nil) throws -> Bool {
        try EditionFile.apply(.importSold(counts, photo: photo ?? image, date: "2026-12-04"), in: root)
    }

    // MARK: The import

    func testImportAddsUnnumberedSoldPrintsMarkedImportedOnce() throws {
        XCTAssertTrue(try importSold(["marketplace": 2, "shop": 1]))
        let imported = prints
        XCTAssertEqual(imported.count, 3)
        XCTAssertTrue(imported.allSatisfy { $0.number == nil && $0.state == EditionPrint.sold && $0.kind == EditionPrint.publicKind })
        XCTAssertEqual(imported.filter { $0.channel == "marketplace" }.count, 2)
        XCTAssertEqual(imported.first?.note, EditionWords.importedNote)
        XCTAssertEqual(contents.importedSold(for: image), ["marketplace", "shop"])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(fileData)) as? [String: Any])
        let entry = try XCTUnwrap((object["editions"] as? [String: Any])?[sha] as? [String: Any])
        XCTAssertEqual(entry["importedSold"] as? [String: String], ["marketplace": "2026-12-04", "shop": "2026-12-04"])
        XCTAssertTrue((entry["prints"] as? [[String: Any]])?.allSatisfy { $0["imported"] as? String == "picks.json" && $0["number"] == nil } == true)
        // Once: a second import, even with other counts, leaves the file byte for byte.
        let before = fileData
        XCTAssertFalse(try importSold(["marketplace": 5, "shop": 1]))
        XCTAssertEqual(fileData, before)
    }

    func testImportAddsOnlyTheShortfallOverPrintsAlreadyRecorded() throws {
        try seed([sale(), sale(on: "shop"), sale(state: EditionPrint.returned)])
        XCTAssertTrue(try importSold(["marketplace": 3]))
        XCTAssertEqual(prints.filter { $0.channel == "marketplace" && $0.isActive }.count, 3, "one recorded and active, two imported")
        XCTAssertEqual(prints.filter { $0.note == EditionWords.importedNote }.count, 2)
        // Numbered sales after the import still take the next free number, global across channels.
        try seed([sale()])
        XCTAssertEqual(prints.compactMap(\.number).sorted(), [1, 2, 3])
    }

    func testImportKeepsEverythingElseInTheFile() throws {
        let url = EditionFile.url(in: root)
        let fixture: [String: Any] = ["version": 1, "other": ["kept": true],
                                      "editions": [sha: ["paths": ["/old/IMG_1.jpg"], "mine": 7,
                                                         "prints": [["id": "p1", "kind": "public", "number": 4, "state": "sold", "extra": "x"]]]]]
        try JSONSerialization.data(withJSONObject: fixture).write(to: url)
        XCTAssertTrue(try importSold(["shop": 1]))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual((object["other"] as? [String: Any])?["kept"] as? Bool, true)
        let entry = try XCTUnwrap((object["editions"] as? [String: Any])?[sha] as? [String: Any])
        XCTAssertEqual(entry["mine"] as? Int, 7)
        let list = try XCTUnwrap(entry["prints"] as? [[String: Any]])
        XCTAssertEqual(list.first?["extra"] as? String, "x")
        XCTAssertEqual(list.count, 2)
    }

    func testImportIsRefusedForANewerRegister() throws {
        try JSONSerialization.data(withJSONObject: ["version": 99, "editions": [:]]).write(to: EditionFile.url(in: root))
        let before = fileData
        XCTAssertThrowsError(try importSold(["marketplace": 1]))
        XCTAssertEqual(fileData, before)
    }

    func testAProvisionalImportMovesUnderTheHashWithItsMarker() throws {
        let provisional = LicencePhoto(path: image.path)
        XCTAssertTrue(try importSold(["marketplace": 1], photo: provisional))
        XCTAssertEqual(contents.importedSold(for: image), ["marketplace"], "seen through the provisional record")
        try EditionFile.apply(.seen(image), in: root)
        XCTAssertNil(contents.editions[provisional.key])
        XCTAssertEqual(contents.editions[sha]?.importedSold, ["marketplace": "2026-12-04"])
        XCTAssertFalse(try importSold(["marketplace": 1]))
    }

    func testPendingIsLimitedFinalsWithCountsNotImported() {
        let webshop = ["a.jpg": Webshop(rights: WebshopRights(limited: true)), "b.jpg": Webshop(),
                       "c.jpg": Webshop(rights: WebshopRights(limited: true)), "d.jpg": Webshop(rights: WebshopRights(limited: true))]
        let channels = ["a.jpg": [ChannelRecord(channel: "marketplace", sold: 2), ChannelRecord(channel: "shop", sold: 0),
                                  ChannelRecord(readable: false)],
                        "b.jpg": [ChannelRecord(channel: "marketplace", sold: 1)],
                        "c.jpg": [ChannelRecord(channel: "marketplace", sold: 1)],
                        "d.jpg": [ChannelRecord(channel: "marketplace", sold: 1), ChannelRecord(channel: "shop", sold: 3)]]
        let items = EditionImport.pending(webshop: webshop, channels: channels) { key in
            switch key {
            case "c.jpg": nil
            case "d.jpg": ChannelEdition(prints: [], imported: ["marketplace"])
            default: ChannelEdition(prints: [])
            }
        }
        XCTAssertEqual(items, [EditionImport.Item(key: "a.jpg", counts: ["marketplace": 2]), EditionImport.Item(key: "d.jpg", counts: ["shop": 3])],
                       "b is not limited, c's image is not known yet, d's marketplace is imported already")
    }

    func testTheLibraryImportsOnceAndLeavesPicksAlone() async throws {
        let settings = root.appending(path: "Settings", directoryHint: .isDirectory)
        let library = Library(persist: false, showDemo: false, personas: PersonaRegistry(folder: settings, keys: KeyStore.memory().store),
                              places: StoragePlaces(folder: settings))
        await library.reloadEditions()
        let items = [EditionImport.Item(key: "a.jpg", counts: ["marketplace": 2]), EditionImport.Item(key: "b.jpg", counts: ["shop": 1])]
        let first = await library.importLegacySold(items, photos: ["a.jpg": image])
        XCTAssertEqual(first, EditionWords.imported(2), "b's image is not known, so it is left for later")
        let again = await library.importLegacySold(items, photos: ["a.jpg": image])
        XCTAssertEqual(again, EditionWords.imported(0))
        XCTAssertEqual(library.editions.prints(for: image).count, 2)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: settings.path).filter { $0.hasPrefix("picks") }, [])
    }

    // MARK: Channels read the register

    func testChannelEditionCountsActivePublicPrintsPerChannel() {
        let edition = ChannelEdition(prints: [sale(1), sale(2, state: EditionPrint.reserved), sale(3, state: EditionPrint.returned),
                                              sale(4, on: "shop"), EditionPrint(kind: EditionPrint.apKind, number: 1, state: EditionPrint.held, channel: "marketplace"),
                                              sale(5, on: "")])
        XCTAssertEqual(edition.held, ["marketplace": 2, "shop": 1])
        XCTAssertEqual(edition.held(on: "stock"), 0)
        XCTAssertEqual(edition.held(on: nil), 0)
    }

    func testTheRowShowsTheRegistersSoldNotPicks() throws {
        let record = ChannelRecord(channel: "marketplace", editionAllocation: 3, sold: 5)
        let edition = ChannelEdition(prints: [sale(1), sale(2)])
        XCTAssertEqual(try XCTUnwrap(ChannelRowState.make(record: record, list: list, edition: edition)).sold, 2)
        XCTAssertEqual(try XCTUnwrap(ChannelRowState.make(record: record, list: list)).sold, 5, "picks.json only while the image is not known")
    }

    func testAllocationCantGoBelowTheRegistersCount() {
        let webshop = Webshop(rights: WebshopRights(limited: true))
        let records = [ChannelRecord(channel: "marketplace", editionAllocation: 4, sold: 0)]
        let edition = ChannelEdition(prints: [sale(1), sale(2), sale(3)])
        let lower = WebshopRules.check(.update(index: 0, channel: "marketplace", .editionAllocation(2)), webshop: webshop, channels: records,
                                       list: list, edition: edition)
        XCTAssertNotNil(lower.reason)
        let fine = WebshopRules.check(.update(index: 0, channel: "marketplace", .editionAllocation(3)), webshop: webshop, channels: records,
                                      list: list, edition: edition)
        XCTAssertNil(fine.reason)
    }

    func testWarningsUseTheRegisterAndNamePendingImports() {
        let webshop = Webshop(rights: WebshopRights(limited: true))
        let records = [ChannelRecord(channel: "marketplace", editionAllocation: 1, sold: 0), ChannelRecord(channel: "shop", sold: 2)]
        let edition = ChannelEdition(prints: [sale(1), sale(2)])
        let warnings = WebshopRules.warnings(webshop: webshop, channels: records, list: list, edition: edition)
        let marketplace = list.first { $0.id == "marketplace" }?.name ?? "marketplace"
        let shop = list.first { $0.id == "shop" }?.name ?? "shop"
        XCTAssertEqual(warnings, [EditionWords.overAllocation(marketplace, sold: 2, cap: 1), EditionWords.importPending(shop, count: 2)])
        let imported = ChannelEdition(prints: [sale(1)], imported: ["shop"])
        XCTAssertEqual(WebshopRules.warnings(webshop: webshop, channels: records, list: list, edition: imported), [],
                       "no allocation on shop means it may sell any of the 7")
    }

    func testOverviewRemainingAndSoldFromTheRegister() {
        let webshop = ["a.jpg": Webshop(include: true, rights: WebshopRights(limited: true)), "b.jpg": Webshop(include: true, rights: WebshopRights(limited: true))]
        let channels = ["a.jpg": [ChannelRecord(channel: "marketplace", editionAllocation: 7, sold: 6)]]
        let rows = ChannelsOverview.rows(webshop: webshop, channels: channels, list: list,
                                         prints: ["a.jpg": [sale(1), sale(2, state: EditionPrint.reserved), sale(3, state: EditionPrint.cancelled)]])
        XCTAssertEqual(rows.map(\.remaining), [5, nil], "b's image is not known yet")
        XCTAssertEqual(rows.map(\.totalSold), [1, 0])
    }

    func testRecordSaleRefusedWhenTheChannelsAllocationIsUsed() throws {
        try seed([sale(), sale(on: "shop")])
        var draft = EditionSaleDraft(prints: prints, versions: nil)
        draft.print.channel = "marketplace"
        let name = list.first { $0.id == "marketplace" }?.name ?? "marketplace"
        XCTAssertEqual(draft.refusal(prints, limited: true, allocations: ["marketplace": 1], list: list), EditionWords.allocationUsed(name, cap: 1))
        XCTAssertNil(draft.refusal(prints, limited: true, allocations: ["marketplace": 2], list: list))
        XCTAssertNil(draft.refusal(prints, limited: true, allocations: ["shop": 1], list: list), "another channel's allocation")
        draft.choose(kind: EditionPrint.apKind, prints: prints)
        XCTAssertNil(draft.refusal(prints, limited: true, allocations: ["marketplace": 1], list: list), "an AP is outside the 7")
    }
}
