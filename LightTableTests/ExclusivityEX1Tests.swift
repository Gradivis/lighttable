//
//  ExclusivityEX1Tests.swift
//  LightTableTests
//
//  Slice EX1: an exclusive agency is a customer (a buyer or client marked "Exclusive agency").
//  A live licence to it blocks every other customer's licence and every channel record, and it can't be licensed a
//  photo already anywhere else. From the caller's side: Library.setChannels and Library.changeLicences, as the Finals
//  panel and the licence sheet send them. Fake photoshoots and settings in a temporary folder of the test's own; nothing
//  is deleted, and the real Application Support is never opened.
//

import XCTest

@MainActor
final class ExclusivityEX1Tests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/compat", directoryHint: .isDirectory)
    private let key = "Shot One.JPG"
    private let list = SalesChannel.examples
    private let sha = "9f2c4e1a0b7d3c5e8f6a1b2c3d4e5f60718293a4b5c6d7e8f9a0b1c2d3e4f5a6"
    private let testagency = LicenceCustomer(kind: LicenceCustomer.buyer, id: "testagency")
    /// A made-up second agency, a client this time.
    private let northlight = LicenceCustomer(kind: LicenceCustomer.client, id: "northlight-images")
    private let acme = LicenceCustomer(kind: LicenceCustomer.client, id: "acme-studio")
    /// 2026-12-02 12:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_796_212_800)

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableEX1-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private var settings: URL { root.appending(path: "Settings", directoryHint: .isDirectory) }

    private func library() -> Library {
        Library(persist: false, showDemo: false, personas: PersonaRegistry(folder: settings, keys: KeyStore.memory().store),
                places: StoragePlaces(folder: settings))
    }

    private func makeShoot(_ records: [[String: Any]] = [], other: [[String: Any]] = []) throws -> Photoshoot {
        let folder = root.appending(path: "Shoot", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let picks: [String: Any] = ["version": 1, "photoshoot": "shoot-ex1",
                                    "photos": ["finals": [key: ["channels": records], "Other.JPG": ["channels": other]]]]
        try JSONSerialization.data(withJSONObject: picks).write(to: folder.appending(path: PhotoshootPicks.fileName))
        return Photoshoot(folder: folder, record: PhotoshootRecord(json: ["id": "shoot-ex1", "name": "Shoot"]))
    }

    private func loaded(_ library: Library, _ shoot: Photoshoot) async -> Photoshoot {
        await library.reloadPicks(of: shoot)
        return shoot
    }

    private func refused(_ outcome: WebshopOutcome, file: StaticString = #filePath, line: UInt = #line) async -> String? {
        do {
            try await outcome.value
            XCTFail("expected a refusal", file: file, line: line)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func ok(_ problem: String?, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(problem, file: file, line: line)
    }

    private func same(_ problem: String?, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(problem, expected, file: file, line: line)
    }

    private var photo: LicencePhoto { LicencePhoto(hash: sha, path: "/Shoots/Shoot/Finals/\(key)") }

    /// A licence with nothing said about exclusivity: an agency's is exclusive through its customer alone.
    private func licence(_ customer: LicenceCustomer, end: String = "", exclusivity: String = "") -> Licence {
        var licence = Licence(customer: customer)
        licence.exclusivity = exclusivity
        licence.endDate = end
        return licence
    }

    private func licensed(_ library: Library, for photo: LicencePhoto? = nil) -> Exclusivity.Licensed {
        Exclusivity.Licensed(licences: library.licences.licences(for: photo ?? self.photo),
                             names: [testagency: "Testagency", northlight: "Northlight Images", acme: "Acme Studio"],
                             agencies: [testagency, northlight])
    }

    private func context(_ library: Library, _ shoot: Photoshoot) -> Exclusivity.Photo {
        Exclusivity.Photo(channels: library.channels(of: shoot)[key] ?? [], licensed: licensed(library), list: list)
    }

    private func save(_ licence: Licence, _ library: Library, _ shoot: Photoshoot) async -> String? {
        await library.changeLicences(.save(licence, photo: photo), exclusivity: context(library, shoot), now: now)
    }

    private func add(_ channel: String, _ library: Library, _ shoot: Photoshoot) -> WebshopOutcome {
        library.setChannels(.add(channel: channel), for: key, in: shoot, list: list, licensed: licensed(library), now: now)
    }

    private func channelIDs(_ library: Library, _ shoot: Photoshoot) -> [String] {
        (library.channels(of: shoot)[key] ?? []).compactMap(\.channel)
    }

    // MARK: An agency holds the photo

    func testTestagencyThenPexelsMarketplaceAndAnotherLicenceAreAllBlocked() async throws {
        let library = library()
        let shoot = try await loaded(library, try makeShoot())
        ok(await save(licence(testagency), library, shoot))

        same(await refused(add("pexels", library, shoot)),
             "This photo is held exclusively by Testagency, so it can't also go on Pexels. Remove the Testagency licence first if that has ended.")
        same(await refused(add("marketplace", library, shoot)),
             "This photo is held exclusively by Testagency, so it can't also go on Marketplace. Remove the Testagency licence first if that has ended.")
        XCTAssertEqual(channelIDs(library, shoot), [])
        same(await save(licence(acme), library, shoot),
             "This photo is held exclusively by Testagency, so it can't also be licensed to Acme Studio. Remove the Testagency licence first if that has ended.")
        XCTAssertEqual(library.licences.licences(for: photo).map(\.customer), [testagency])
        XCTAssertEqual(Exclusivity.holder(of: context(library, shoot), now: now), "Testagency")
        XCTAssertEqual(Exclusivity.line("Testagency"), "Exclusive: Testagency")
    }

    func testASecondMadeUpAgencyBehavesTheSame() async throws {
        let library = library()
        let shoot = try await loaded(library, try makeShoot())
        ok(await save(licence(northlight), library, shoot))
        same(await refused(add("pexels", library, shoot)),
             "This photo is held exclusively by Northlight Images, so it can't also go on Pexels. Remove the Northlight Images licence first if that has ended.")
        same(await save(licence(acme), library, shoot),
             "This photo is held exclusively by Northlight Images, so it can't also be licensed to Acme Studio. Remove the Northlight Images licence first if that has ended.")
        XCTAssertEqual(Exclusivity.holder(of: context(library, shoot), now: now), "Northlight Images")

        // The same customer without the switch is an ordinary one.
        var plain = context(library, shoot)
        plain.licensed.agencies = []
        XCTAssertNil(Exclusivity.holder(of: plain, now: now))
        XCTAssertNil(Exclusivity.blocker(for: .channel("pexels"), in: plain, now: now))
    }

    func testTwoAgenciesBlockEachOther() async throws {
        let library = library()
        let shoot = try await loaded(library, try makeShoot())
        ok(await save(licence(testagency), library, shoot))
        same(await save(licence(northlight), library, shoot),
             "This photo is held exclusively by Testagency, so it can't also be licensed to Northlight Images. Remove the Testagency licence first if that has ended.")

        let other = Exclusivity.Photo(licensed: Exclusivity.Licensed(licences: [licence(northlight)], names: [testagency: "Testagency", northlight: "Northlight Images"],
                                                                     agencies: [testagency, northlight]), list: list)
        XCTAssertEqual(Exclusivity.blocker(for: .licence(licence(testagency)), in: other, now: now),
                       "This photo is held exclusively by Northlight Images, so it can't also be licensed to Testagency. Remove the Northlight Images licence first if that has ended.")
    }

    func testARenewalOrSecondLicenceToTheSameAgencyIsAllowed() async throws {
        let library = library()
        let shoot = try await loaded(library, try makeShoot())
        var first = licence(testagency, end: "2027-06-30")
        ok(await save(first, library, shoot))
        ok(await save(licence(testagency, end: "2028-06-30"), library, shoot))
        first.paidStatus = "paid"
        ok(await save(first, library, shoot))
        XCTAssertEqual(library.licences.licences(for: photo).count, 2)
    }

    func testALicenceMarkedExclusiveHoldsForAnyCustomer() async throws {
        let library = library()
        let shoot = try await loaded(library, try makeShoot())
        ok(await save(licence(acme, exclusivity: Licence.exclusive), library, shoot))
        same(await refused(add("pexels", library, shoot)),
             "This photo is held exclusively by Acme Studio, so it can't also go on Pexels. Remove the Acme Studio licence first if that has ended.")
    }

    // MARK: Prior records block an agency

    func testPexelsThenTestagencyIsBlocked() async throws {
        let library = library()
        let shoot = try await loaded(library, try makeShoot())
        try await add("pexels", library, shoot).value
        same(await save(licence(testagency), library, shoot),
             "This photo is released free on Pexels, which never ends, so it can't be licensed exclusively to Testagency.")
        XCTAssertTrue(library.licences.licences(for: photo).isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: LicenceFile.url(in: settings).path), "a refused licence writes nothing")
    }

    func testAPexelsRecordBlocksTestagencyForever() throws {
        // A Pexels record dated long ago, checked far in the future: released free never expires.
        let records = [ChannelRecord(channel: "pexels", status: .withdrawn, date: "1990-01-01")]
        let photo = Exclusivity.Photo(channels: records, licensed: Exclusivity.Licensed(names: [testagency: "Testagency"], agencies: [testagency]),
                                      list: list)
        let farFuture = Date(timeIntervalSince1970: 4_102_444_800) // 2100-01-01
        XCTAssertEqual(Exclusivity.blocker(for: .licence(licence(testagency)), in: photo, now: farFuture),
                       "This photo is released free on Pexels, which never ends, so it can't be licensed exclusively to Testagency.")
    }

    func testAMarketplaceRecordOrALicenceToAnotherCustomerBlocksTestagency() async throws {
        let library = library()
        let shoot = try await loaded(library, try makeShoot([["channel": "marketplace", "status": "withdrawn"]]))
        same(await save(licence(testagency), library, shoot),
             "This photo already has a Marketplace record, so it can't be licensed exclusively to Testagency. Remove that record first if it should go.")

        let bare = try await loaded(library, try makeShoot())
        ok(await save(licence(acme, end: "2001-01-01"), library, bare))
        same(await save(licence(testagency), library, bare),
             "This photo is already licensed to Acme Studio, so it can't be licensed exclusively to Testagency. Remove that licence first if it should go.")
    }

    // MARK: Inside the write

    func testTheLicenceFileIsCheckedInsideTheWrite() throws {
        try LicenceFile.apply(.save(licence(testagency), photo: photo), in: settings, now: now)
        let before = try Data(contentsOf: LicenceFile.url(in: settings))
        let incoming = licence(acme)
        // Memory knew nothing of the Testagency licence: only the file's licences are handed to the check.
        let base = Exclusivity.Photo(licensed: Exclusivity.Licensed(names: [testagency: "Testagency", acme: "Acme Studio"], agencies: [testagency]),
                                     list: list)
        XCTAssertThrowsError(try LicenceFile.apply(.save(incoming, photo: photo), in: settings, now: now) { held in
            var photo = base
            photo.licensed.licences = held
            return Exclusivity.blocker(for: .licence(incoming), in: photo, now: self.now)
        }) { error in
            XCTAssertEqual((error as? WebshopRefused)?.reason,
                           "This photo is held exclusively by Testagency, so it can't also be licensed to Acme Studio. Remove the Testagency licence first if that has ended.")
        }
        XCTAssertEqual(try Data(contentsOf: LicenceFile.url(in: settings)), before)
    }

    // MARK: Expiry

    func testAnAgencyLicencePastItsEndDateNoLongerBlocks() async throws {
        let library = library()
        let shoot = try await loaded(library, try makeShoot())
        ok(await save(licence(testagency, end: "2026-12-02"), library, shoot))
        // Still held on its end date itself.
        XCTAssertEqual(Exclusivity.holder(of: context(library, shoot), now: now), "Testagency")
        XCTAssertNotNil(Exclusivity.blocker(for: .channel("pexels"), in: context(library, shoot), now: now))

        let nextDay = now.addingTimeInterval(24 * 3600)
        XCTAssertNil(Exclusivity.holder(of: context(library, shoot), now: nextDay))
        try await library.setChannels(.add(channel: "marketplace"), for: key, in: shoot, list: list, licensed: licensed(library), now: nextDay).value
        ok(await library.changeLicences(.save(licence(acme), photo: photo), exclusivity: context(library, shoot), now: nextDay))
        XCTAssertEqual(channelIDs(library, shoot), ["marketplace"])
    }

    func testUnrelatedPhotosAreUnaffected() async throws {
        let library = library()
        let shoot = try await loaded(library, try makeShoot(other: [["channel": "pexels"]]))
        ok(await save(licence(testagency), library, shoot))
        try await library.setChannels(.add(channel: "marketplace"), for: "Other.JPG", in: shoot, list: list, now: now).value
        XCTAssertEqual((library.channels(of: shoot)["Other.JPG"] ?? []).compactMap(\.channel), ["pexels", "marketplace"])
        let elsewhere = LicencePhoto(hash: String(repeating: "a", count: 64), path: "/Shoots/Shoot/Finals/Other.JPG")
        let context = Exclusivity.Photo(channels: library.channels(of: shoot)["Other.JPG"] ?? [], licensed: licensed(library, for: elsewhere), list: list)
        ok(await library.changeLicences(.save(licence(acme), photo: elsewhere), exclusivity: context, now: now))
        XCTAssertNil(Exclusivity.holder(of: context, now: now))
    }

    // MARK: The switch on the customer, the seed and compatibility

    func testExclusiveAgencyIsKeptOnBuyersAndClients() throws {
        try fm.createDirectory(at: settings, withIntermediateDirectories: true)
        try LicenceFile.apply(.saveBuyer(LicenceFile.Buyer(id: "b1", name: "Agency", exclusiveAgency: true)), in: settings)
        try LicenceFile.apply(.saveBuyer(LicenceFile.Buyer(id: "b2", name: "Shop buyer")), in: settings)
        let buyers = try XCTUnwrap(JSONFile.read(LicenceFile.url(in: settings))?["buyers"] as? [String: Any])
        XCTAssertEqual((buyers["b1"] as? [String: Any])?["exclusiveAgency"] as? Bool, true)
        XCTAssertNil((buyers["b2"] as? [String: Any])?["exclusiveAgency"], "written only when on")
        XCTAssertEqual(LicenceFile.read(in: settings).buyers.map(\.exclusiveAgency), [true, false])

        var client = Client(id: "northlight-images", name: "Northlight Images")
        client.exclusiveAgency = true
        let merged = ClientStore.merged(client, into: ["zzOther": 1])
        XCTAssertEqual(merged["exclusiveAgency"] as? Bool, true)
        XCTAssertEqual(merged["zzOther"] as? Int, 1)
        client.exclusiveAgency = false
        XCTAssertNil(ClientStore.merged(client, into: ["exclusiveAgency": true])["exclusiveAgency"])
        let folder = root.appending(path: "Clients/northlight-images", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["version": 1, "id": "northlight-images", "name": "Northlight Images", "exclusiveAgency": true])
            .write(to: ClientStore.recordURL(in: folder))
        XCTAssertEqual(ClientStore.read(folder: folder)?.exclusiveAgency, true)
    }

    func testTestagencyIsSeededOnceAndNeverOverAnExistingName() async throws {
        let library = library()
        await library.reloadLicences()
        await library.seedExclusiveAgencies()
        // AG1: Agencia is seeded beside it, as a plain agency.
        XCTAssertEqual(library.licences.buyers.map(\.name), ["Agencia", "Testagency"])
        XCTAssertEqual(library.licences.buyers.map(\.exclusiveAgency), [false, true])
        XCTAssertEqual(JSONFile.read(LicenceFile.url(in: settings))?[LicenceFile.seededKey] as? [String], ["Testagency", "Agencia"])

        // Removed by hand: not seeded again.
        ok(await library.changeLicences(.removeBuyer(id: "testagency")))
        await library.seedExclusiveAgencies()
        XCTAssertEqual(library.licences.buyers.map(\.name), ["Agencia"])

        // A buyer of that name already there is left alone, never marked an agency.
        let other = root.appending(path: "Other", directoryHint: .isDirectory)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        try LicenceFile.apply(.saveBuyer(LicenceFile.Buyer(id: "mine", name: "testagency")), in: other)
        try LicenceFile.apply(.seedAgency(Library.seededAgencies[0]), in: other)
        let read = LicenceFile.read(in: other)
        XCTAssertEqual(read.buyers.map(\.id), ["mine"])
        XCTAssertFalse(read.buyers[0].exclusiveAgency)
    }

    func testOldLicencesClientsAndChannelListsReadUnchanged() throws {
        // licences.json of LIC1a: read as before, nobody an agency, and its non-exclusive licences hold nothing.
        try fm.createDirectory(at: settings, withIntermediateDirectories: true)
        try fm.copyItem(at: fixtures.appending(path: "alpha121/licences.json"), to: LicenceFile.url(in: settings))
        let before = try Data(contentsOf: LicenceFile.url(in: settings))
        let contents = LicenceFile.read(in: settings)
        XCTAssertTrue(contents.writable)
        XCTAssertFalse(contents.buyers.contains { $0.exclusiveAgency })
        let licences = contents.licences(for: LicencePhoto(hash: sha, path: "/x"))
        XCTAssertFalse(licences.isEmpty)
        let photo = Exclusivity.Photo(licensed: Exclusivity.Licensed(licences: licences), list: list)
        XCTAssertNil(Exclusivity.holder(of: photo, now: now))
        XCTAssertNil(Exclusivity.blocker(for: .channel("marketplace"), in: photo, now: now))
        XCTAssertEqual(try Data(contentsOf: LicenceFile.url(in: settings)), before, "reading writes nothing")
        // A buyer saved again keeps every key as before and gains no exclusiveAgency.
        try LicenceFile.apply(.saveBuyer(contents.buyers[0]), in: settings)
        let buyer = (JSONFile.read(LicenceFile.url(in: settings))?["buyers"] as? [String: Any])?[contents.buyers[0].id] as? [String: Any]
        XCTAssertNil(buyer?["exclusiveAgency"])

        // The channel seeds are as C1 made them, and a channel's own `exclusive` key no longer matters.
        XCTAssertEqual(SalesChannel.examples.map(\.id), ["own-shop", "marketplace", "stock", "pexels", "exhibition", "direct-sale"])
        let flagged = [SalesChannel(id: "agency", name: "Agency", exclusive: true)]
        XCTAssertNil(WebshopRules.check(.add(channel: "marketplace"), webshop: nil, channels: [ChannelRecord(channel: "agency")], list: flagged, now: now).reason)
    }
}
