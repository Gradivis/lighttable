//
//  AgenciaAG1Tests.swift
//  LightTableTests
//
//  Slice AG1: Agencia is seeded as a plain agency carrying `rfExcludesFreeSites`. A
//  royalty-free licence to such an agency and a free release (a Free site licence, or a released-free channel record
//  such as Pexels) refuse each other; rights-managed licences are untouched, and a royalty-free licence past its end
//  date stops blocking. From the caller's side: Library.setChannels and Library.changeLicences, as the Finals panel and
//  the licence sheet send them. Fake photoshoots and settings in a temporary folder of the test's own; nothing is
//  deleted, and the real Application Support is never opened.
//

import XCTest

@MainActor
final class AgenciaAG1Tests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/compat", directoryHint: .isDirectory)
    private let key = "Shot One.JPG"
    private let list = SalesChannel.examples
    private let sha = "9f2c4e1a0b7d3c5e8f6a1b2c3d4e5f60718293a4b5c6d7e8f9a0b1c2d3e4f5a6"
    private let agencia = LicenceCustomer(kind: LicenceCustomer.buyer, id: "agencia")
    private let pexelsSite = LicenceCustomer(kind: LicenceCustomer.buyer, id: "pexels-site")
    private let stock = LicenceCustomer(kind: LicenceCustomer.buyer, id: "stock")
    /// 2026-12-02 12:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_796_212_800)

    private let releasedFree = "This photo is released free on Pexels, which never ends, so it can't be placed royalty-free with Agencia. A rights-managed licence to Agencia is still possible."
    private let placed = "This photo is placed royalty-free with Agencia, which doesn't take photos that are also on free sites, so it can't also be released free on Pexels. Remove the Agencia licence first if that has ended."

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAG1-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private var settings: URL { root.appending(path: "Settings", directoryHint: .isDirectory) }

    private func library() -> Library {
        Library(persist: false, showDemo: false, personas: PersonaRegistry(folder: settings, keys: KeyStore.memory().store),
                places: StoragePlaces(folder: settings))
    }

    /// The seeded agencies, a Free site called Pexels and a stock agency without the rule.
    private func customers() async -> Library {
        let library = library()
        await library.reloadLicences()
        await library.seedExclusiveAgencies()
        for buyer in [LicenceFile.Buyer(id: "pexels-site", name: "Pexels", category: .freeSite),
                      LicenceFile.Buyer(id: "stock", name: "Stock Agency", category: .agency)] {
            ok(await library.changeLicences(.saveBuyer(buyer)))
        }
        return library
    }

    private func makeShoot(_ records: [[String: Any]] = [], name: String = "Shoot") throws -> Photoshoot {
        let folder = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let picks: [String: Any] = ["version": 1, "photoshoot": "shoot-ag1", "photos": ["finals": [key: ["channels": records]]]]
        try JSONSerialization.data(withJSONObject: picks).write(to: folder.appending(path: PhotoshootPicks.fileName))
        return Photoshoot(folder: folder, record: PhotoshootRecord(json: ["id": "shoot-ag1-\(name)", "name": name]))
    }

    private func ok(_ problem: String?, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(problem, file: file, line: line)
    }

    private func same(_ problem: String?, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(problem, expected, file: file, line: line)
    }

    private var photo: LicencePhoto { LicencePhoto(hash: sha, path: "/Shoots/Shoot/Finals/\(key)") }

    /// What the photo panel builds (PhotoLicensing.exclusivity), from the library's customer list.
    private func licensed(_ library: Library) -> Exclusivity.Licensed {
        let entries = library.customers(in: .unassigned)
        let set = { (keep: (CustomerEntry) -> Bool) in Set(entries.filter(keep).map(\.customer)) }
        var licensed = Exclusivity.Licensed(licences: library.licences.licences(for: photo),
                                            names: Dictionary(uniqueKeysWithValues: entries.map { ($0.customer, $0.name) }),
                                            agencies: set { $0.category == .exclusiveAgency }, freeSites: set { $0.category == .freeSite })
        licensed.rfExcludesFreeSites = set(\.rfExcludesFreeSites)
        return licensed
    }

    private func context(_ library: Library, _ shoot: Photoshoot?) -> Exclusivity.Photo {
        Exclusivity.Photo(channels: shoot.flatMap { library.channels(of: $0)[key] } ?? [], licensed: licensed(library), list: list)
    }

    private func licence(_ customer: LicenceCustomer, _ type: String, end: String = "") -> Licence {
        var licence = Licence(customer: customer)
        licence.type = type
        licence.endDate = end
        return licence
    }

    private func save(_ licence: Licence, _ library: Library, _ shoot: Photoshoot? = nil) async -> String? {
        await library.changeLicences(.save(licence, photo: photo), exclusivity: context(library, shoot), now: now)
    }

    private func add(_ channel: String, _ library: Library, _ shoot: Photoshoot, at day: Date? = nil) async -> String? {
        do {
            try await library.setChannels(.add(channel: channel), for: key, in: shoot, list: list, licensed: licensed(library), now: day ?? now).value
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: The seed

    func testAgenciaIsSeededOnceAsAPlainAgencyWithTheRule() async throws {
        let library = library()
        await library.reloadLicences()
        await library.seedExclusiveAgencies()
        let seeded = try XCTUnwrap(library.licences.buyer("agencia"))
        XCTAssertEqual([seeded.name, seeded.source], ["Agencia", "Agency"])
        XCTAssertEqual(seeded.category, .agency)
        XCTAssertFalse(seeded.exclusiveAgency)
        XCTAssertTrue(seeded.rfExcludesFreeSites)
        let json = (JSONFile.read(LicenceFile.url(in: settings))?["buyers"] as? [String: Any])?["agencia"] as? [String: Any]
        XCTAssertEqual(json?["rfExcludesFreeSites"] as? Bool, true)
        XCTAssertNil(json?["exclusiveAgency"])
        XCTAssertEqual(library.customers(in: .unassigned).first { $0.name == "Agencia" }?.rfExcludesFreeSites, true)

        // Removed by hand: never added again.
        ok(await library.changeLicences(.removeBuyer(id: "agencia")))
        await library.seedExclusiveAgencies()
        XCTAssertNil(library.licences.buyer("agencia"))
        XCTAssertEqual(JSONFile.read(LicenceFile.url(in: settings))?[LicenceFile.seededKey] as? [String], ["Testagency", "Agencia"])

        // A customer of that name already there is left alone, never given the rule.
        let other = root.appending(path: "Other", directoryHint: .isDirectory)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        try LicenceFile.apply(.saveBuyer(LicenceFile.Buyer(id: "mine", name: "AGENCIA")), in: other)
        try LicenceFile.apply(.seedAgency(Library.seededAgencies[1]), in: other)
        let read = LicenceFile.read(in: other)
        XCTAssertEqual(read.buyers.map(\.id), ["mine"])
        XCTAssertFalse(read.buyers[0].rfExcludesFreeSites)
    }

    func testRoyaltyFreeAndRightsManagedAreSuggestedTypes() {
        XCTAssertTrue(LicenceWords.types.contains("Royalty-free"))
        XCTAssertTrue(LicenceWords.types.contains("Rights-managed"))
        for type in ["Royalty-free", "royalty free", "RF"] { XCTAssertTrue(licence(agencia, type).isRoyaltyFree, type) }
        for type in ["Rights-managed", "Editorial", ""] { XCTAssertFalse(licence(agencia, type).isRoyaltyFree, type) }
    }

    // MARK: Royalty-free to Agencia, after a free release

    func testRoyaltyFreeToAgenciaIsBlockedByAFreeSiteLicence() async throws {
        let library = await customers()
        ok(await save(licence(pexelsSite, "Free/CC License"), library))
        same(await save(licence(agencia, "Royalty-free"), library), releasedFree)
        XCTAssertEqual(library.licences.licences(for: photo).map(\.customer), [pexelsSite])
    }

    func testRoyaltyFreeToAgenciaIsBlockedByAReleasedFreeChannelRecord() async throws {
        let library = await customers()
        let shoot = try makeShoot([["channel": "pexels", "status": "listed"]])
        await library.reloadPicks(of: shoot)
        same(await save(licence(agencia, "Royalty-free"), library, shoot), releasedFree)
        // A record on a channel that does not release free is no reason.
        let shop = try makeShoot([["channel": "marketplace", "status": "listed"]], name: "Shop")
        await library.reloadPicks(of: shop)
        ok(await save(licence(agencia, "Royalty-free"), library, shop))
    }

    // MARK: The reverse: a free release after royalty-free to Agencia

    func testAFreeReleaseIsBlockedWhileAgenciaHasItRoyaltyFree() async throws {
        let library = await customers()
        let shoot = try makeShoot()
        await library.reloadPicks(of: shoot)
        ok(await save(licence(agencia, "Royalty-free"), library, shoot))

        same(await add("pexels", library, shoot), placed)
        XCTAssertEqual(library.channels(of: shoot)[key] ?? [], [])
        same(await save(licence(pexelsSite, "Free/CC License"), library, shoot), placed)
        // A channel that does not release free, and another licence, are untouched.
        ok(await add("marketplace", library, shoot))
        ok(await save(licence(stock, "Editorial"), library, shoot))
        // No "Exclusive:" line: Agencia holds nothing.
        XCTAssertNil(Exclusivity.holder(of: context(library, shoot), now: now))
    }

    // MARK: What the rule leaves alone

    func testRightsManagedToAgenciaIsAllowedBesideFreeReleases() async throws {
        let library = await customers()
        let shoot = try makeShoot([["channel": "pexels", "status": "listed"]])
        await library.reloadPicks(of: shoot)
        ok(await save(licence(pexelsSite, "Free/CC License"), library, shoot))
        ok(await save(licence(agencia, "Rights-managed"), library, shoot))
        // And the other way round: a rights-managed licence blocks no free release.
        XCTAssertNil(Exclusivity.blocker(for: .channel("pexels"), in: context(library, nil), now: now))
    }

    func testRoyaltyFreeToAnAgencyWithoutTheRuleIsAllowed() async throws {
        let library = await customers()
        let shoot = try makeShoot([["channel": "pexels", "status": "listed"]])
        await library.reloadPicks(of: shoot)
        ok(await save(licence(pexelsSite, "Free/CC License"), library, shoot))
        ok(await save(licence(stock, "Royalty-free"), library, shoot))
        // The same Agencia with the rule switched off on its Edit sheet.
        var plain = try XCTUnwrap(library.licences.buyer("agencia"))
        plain.rfExcludesFreeSites = false
        ok(await library.changeLicences(.saveBuyer(plain)))
        XCTAssertNil((JSONFile.read(LicenceFile.url(in: settings))?["buyers"] as? [String: Any]).flatMap { $0["agencia"] as? [String: Any] }?["rfExcludesFreeSites"])
        ok(await save(licence(agencia, "Royalty-free"), library, shoot))
    }

    func testARoyaltyFreeLicencePastItsEndDateStopsBlocking() async throws {
        let library = await customers()
        let shoot = try makeShoot()
        await library.reloadPicks(of: shoot)
        // Ends on the day itself: still blocks that day.
        ok(await save(licence(agencia, "Royalty-free", end: "2026-12-02"), library, shoot))
        same(await add("pexels", library, shoot), placed)
        // Its end date passed: Pexels may have it.
        let later = try XCTUnwrap(Calendar(identifier: .gregorian).date(byAdding: .day, value: 1, to: now))
        XCTAssertNil(Exclusivity.blocker(for: .channel("pexels"), in: context(library, shoot), now: later))
        ok(await add("pexels", library, shoot, at: later))
        XCTAssertEqual((library.channels(of: shoot)[key] ?? []).compactMap(\.channel), ["pexels"])
    }

    // MARK: Kept on clients, made folders and old files

    func testTheRuleIsKeptOnClientsAndFollowsABuyerGivenAFolder() async throws {
        var images = Client(id: "agencia-images", name: "Agencia Images")
        images.category = .agency
        images.rfExcludesFreeSites = true
        XCTAssertEqual(ClientStore.merged(images, into: ["zzOther": 1])[CustomerCategory.rfExcludesFreeSitesKey] as? Bool, true)
        images.rfExcludesFreeSites = false
        XCTAssertNil(ClientStore.merged(images, into: [CustomerCategory.rfExcludesFreeSitesKey: true])[CustomerCategory.rfExcludesFreeSitesKey])
        let fixture = root.appending(path: "Clients/agencia-images", directoryHint: .isDirectory)
        try fm.createDirectory(at: fixture, withIntermediateDirectories: true)
        try fm.copyItem(at: fixtures.appending(path: "alpha-ag1/client.json"), to: ClientStore.recordURL(in: fixture))
        XCTAssertEqual(ClientStore.read(folder: fixture)?.rfExcludesFreeSites, true)

        // Make Folder on the seeded Agencia: the client it becomes keeps the rule.
        let library = library()
        await library.reloadLicences()
        await library.seedExclusiveAgencies()
        let made = root.appending(path: "Made", directoryHint: .isDirectory)
        try fm.createDirectory(at: made, withIntermediateDirectories: true)
        let client = try library.makeFolder(for: try XCTUnwrap(library.licences.buyer("agencia")), persona: "fixture", in: made)
        XCTAssertTrue(client.rfExcludesFreeSites)
        XCTAssertEqual(ClientStore.read(folder: try XCTUnwrap(client.folder))?.rfExcludesFreeSites, true)
    }

    func testOldFilesReadUnchangedWithNoRule() throws {
        try fm.createDirectory(at: settings, withIntermediateDirectories: true)
        try fm.copyItem(at: fixtures.appending(path: "alpha-cu1/licences.json"), to: LicenceFile.url(in: settings))
        let before = try Data(contentsOf: LicenceFile.url(in: settings))
        let contents = LicenceFile.read(in: settings)
        XCTAssertTrue(contents.writable)
        XCTAssertFalse(contents.buyers.contains { $0.rfExcludesFreeSites })
        XCTAssertEqual(try Data(contentsOf: LicenceFile.url(in: settings)), before, "reading writes nothing")
        // A buyer saved again gains no key.
        let agency = try XCTUnwrap(contents.buyer("stock-agency"))
        try LicenceFile.apply(.saveBuyer(agency), in: settings)
        let json = (JSONFile.read(LicenceFile.url(in: settings))?["buyers"] as? [String: Any])?["stock-agency"] as? [String: Any]
        XCTAssertNil(json?[CustomerCategory.rfExcludesFreeSitesKey])
        for fixture in ["alpha46/client.json", "alpha-ex1/client.json", "alpha-cu1/client.json"] {
            let folder = root.appending(path: fixture.replacingOccurrences(of: "/", with: "-"), directoryHint: .isDirectory)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try fm.copyItem(at: fixtures.appending(path: fixture), to: ClientStore.recordURL(in: folder))
            let client = try XCTUnwrap(ClientStore.read(folder: folder), fixture)
            XCTAssertFalse(client.rfExcludesFreeSites, fixture)
            XCTAssertNil(ClientStore.merged(client, into: JSONFile.read(ClientStore.recordURL(in: folder)) ?? [:])[CustomerCategory.rfExcludesFreeSitesKey], fixture)
        }

        // The AG1 file: the rule read back, and the royalty-free licence holding nothing exclusively.
        let ag1 = LicenceFile.read(in: fixtures.appending(path: "alpha-ag1"))
        XCTAssertEqual(ag1.buyer("agencia")?.rfExcludesFreeSites, true)
        XCTAssertEqual(ag1.buyer("agencia")?.category, .agency)
        XCTAssertEqual(ag1.licences(for: photo).map(\.isRoyaltyFree), [true, false])
    }
}
