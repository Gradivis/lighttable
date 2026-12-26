//
//  EmptyStartTests.swift
//  LightTableTests
//
//  A new user starts with no sales channels and no customers. Someone who has them already, even only the ones an
//  earlier version put there, keeps every one, and their files are left byte for byte as they were.
//

import XCTest

@MainActor
final class EmptyStartTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var settings: URL { root.appending(path: "Settings", directoryHint: .isDirectory) }

    override func setUpWithError() throws {
        root = fm.testTemporaryDirectory.appending(path: "LightTableEmptyStart-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: settings, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? fm.removeItem(at: root) }

    func testANewUserHasNoChannelsAndNoCustomers() throws {
        XCTAssertEqual(SalesChannel.list(in: PreferencesStore(folder: settings)), [])
        let contents = LicenceFile.read(in: settings)
        XCTAssertTrue(contents.buyers.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: LicenceFile.url(in: settings).path), "nothing is written to say so")
    }

    /// An earlier version's settings folder holding only what it put there itself.
    func testAnExistingUsersOldListsAndRecordsSurviveUntouched() throws {
        let preferences = settings.appending(path: PreferencesStore.fileName), licences = LicenceFile.url(in: settings)
        // Both import markers, as any LightTable since SET1 leaves them: without one, opening the store writes it.
        let old: [String: Any] = ["version": 1, "migratedFromDefaults": true, PreferencesStore.set1MigratedKey: true,
                                  "channels": SalesChannel.examples.map(\.json)]
        try JSONSerialization.data(withJSONObject: old, options: [.prettyPrinted, .sortedKeys]).write(to: preferences)
        for agency in Library.seededAgencies + [ExportPresetSeeds.marketplaceArtBuyer] { try LicenceFile.apply(.seedAgency(agency), in: settings) }
        let before = (try Data(contentsOf: preferences), try Data(contentsOf: licences))

        let store = PreferencesStore(folder: settings)
        XCTAssertEqual(SalesChannel.list(in: store), SalesChannel.examples, "every old channel, in its order, with its flags")
        let contents = LicenceFile.read(in: settings)
        XCTAssertNil(contents.problem)
        XCTAssertEqual(Set(contents.buyers.map(\.name)), ["Testagency", "Agencia", "Marketplace Art"])
        XCTAssertEqual(contents.buyer("testagency")?.category, .exclusiveAgency)
        XCTAssertEqual(contents.buyer("agencia")?.rfExcludesFreeSites, true, "the rule on a customer is kept too")
        XCTAssertEqual(try Data(contentsOf: preferences), before.0, "read, not rewritten")
        XCTAssertEqual(try Data(contentsOf: licences), before.1)

        // Adding one keeps the rest.
        let new = try XCTUnwrap(SalesChannel.adding("Village fair", releasedFree: false, to: SalesChannel.list(in: store)))
        SalesChannel.save(new.list, in: store)
        XCTAssertEqual(SalesChannel.list(in: PreferencesStore(folder: settings)), SalesChannel.examples + [new.channel])
    }

    /// The old list was never written while it was unchanged, so its records can name channels the empty list does not have.
    func testARecordOnAChannelNotInTheListIsKeptAndPexelsIsStillReleasedFree() throws {
        let shop = ChannelRowState.make(record: ChannelRecord(channel: "marketplace"), list: [])
        XCTAssertEqual(shop?.name, "marketplace", "shown by its id")
        XCTAssertEqual(shop?.releasedFree, false)
        let free = ChannelRowState.make(record: ChannelRecord(channel: "pexels"), list: [])
        XCTAssertEqual(free?.releasedFree, true)
        XCTAssertEqual(WebshopRules.freeChannels([ChannelRecord(channel: "pexels"), ChannelRecord(channel: "marketplace")], list: []), ["pexels"])
        XCTAssertNotNil(WebshopRules.check(.right(.digital, true), webshop: nil, channels: [ChannelRecord(channel: "pexels")], list: []).reason)
    }

    func testANewChannelNeedsANameThatIsNotThere() throws {
        let one = try XCTUnwrap(SalesChannel.adding("  Village Fair ", releasedFree: true, to: []))
        XCTAssertEqual(one.channel, SalesChannel(id: "village-fair", name: "Village Fair", releasedFree: true))
        XCTAssertEqual(one.list, [one.channel])
        for name in ["", "   ", "village fair", "Village-Fair"] { XCTAssertNil(SalesChannel.adding(name, releasedFree: false, to: one.list), name) }
    }
}
