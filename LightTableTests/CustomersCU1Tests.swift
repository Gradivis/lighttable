//
//  CustomersCU1Tests.swift
//  LightTableTests
//
//  Slice CU1: one Customers list (clients and buyers) with a category on each: Client, Buyer,
//  Agency, Exclusive agency, Free site. From the caller's side: the files as older builds left them, the Customers
//  list (Library.customers), the buyer sheet's save (Library.changeLicences(.saveBuyer)), and a licence to a Free site
//  blocking every Exclusive agency for good. Settings and client folders in a temporary folder of the test's own; nothing
//  is deleted, and the real Application Support is never opened.
//

import XCTest

@MainActor
final class CustomersCU1Tests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/compat", directoryHint: .isDirectory)
    private let sha = "9f2c4e1a0b7d3c5e8f6a1b2c3d4e5f60718293a4b5c6d7e8f9a0b1c2d3e4f5a6"
    /// 2026-12-02 12:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_796_212_800)

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableCU1-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private var settings: URL { root.appending(path: "Settings", directoryHint: .isDirectory) }

    private func library() -> Library {
        Library(persist: false, showDemo: false, personas: PersonaRegistry(folder: settings, keys: KeyStore.memory().store),
                places: StoragePlaces(folder: settings))
    }

    private func placed(_ fixture: String, as name: String, in folder: URL) throws -> URL {
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name)
        try fm.copyItem(at: fixtures.appending(path: fixture), to: url)
        return url
    }

    private func categories(_ contents: LicenceFile.Contents) -> [String: CustomerCategory] {
        Dictionary(uniqueKeysWithValues: contents.buyers.map { ($0.id, $0.category) })
    }

    private func buyerJSON(_ id: String) -> [String: Any]? {
        (JSONFile.read(LicenceFile.url(in: settings))?["buyers"] as? [String: Any])?[id] as? [String: Any]
    }

    // MARK: Old files read with the defaults

    func testOldFilesReadWithTheirDefaultCategoriesAndReadingWritesNothing() throws {
        // LIC1a: no category, no flag: every buyer is a Buyer.
        let lic1a = try placed("alpha121/licences.json", as: LicenceFile.fileName, in: root.appending(path: "lic1a"))
        let before = try Data(contentsOf: lic1a)
        XCTAssertEqual(Set(LicenceFile.read(in: lic1a.deletingLastPathComponent()).buyers.map(\.category)), [.buyer])
        XCTAssertEqual(try Data(contentsOf: lic1a), before)

        // EX1: the flag reads as Exclusive agency; seeded Testagency shows as one.
        let ex1 = try placed("alpha-ex1/licences.json", as: LicenceFile.fileName, in: root.appending(path: "ex1"))
        let ex1Read = LicenceFile.read(in: ex1.deletingLastPathComponent())
        XCTAssertEqual(categories(ex1Read)["testagency"], .exclusiveAgency)
        XCTAssertEqual(Set(ex1Read.buyers.map(\.category)), [.exclusiveAgency])

        // CU1's own: each category as stored; an older build's switch-off believed; an unknown one reads as Buyer.
        let cu1 = try placed("alpha-cu1/licences.json", as: LicenceFile.fileName, in: root.appending(path: "cu1"))
        XCTAssertEqual(categories(LicenceFile.read(in: cu1.deletingLastPathComponent())),
                       ["pexels-site": .freeSite, "plain-buyer": .buyer, "stock-agency": .agency, "switched-off": .agency,
                        "later-kind": .buyer, "testagency": .exclusiveAgency])

        // client.json: alpha 46's has none (Client), EX1's flag (Exclusive agency), CU1's own (Agency).
        for (fixture, expected) in [("alpha46/client.json", CustomerCategory.client), ("alpha-ex1/client.json", .exclusiveAgency),
                                    ("alpha-cu1/client.json", .agency)] {
            let folder = root.appending(path: "clients/\(fixture.replacingOccurrences(of: "/", with: "-"))", directoryHint: .isDirectory)
            let url = try placed(fixture, as: ClientStore.fileName, in: folder)
            let bytes = try Data(contentsOf: url)
            XCTAssertEqual(ClientStore.read(folder: folder)?.category, expected, fixture)
            XCTAssertEqual(try Data(contentsOf: url), bytes, "\(fixture): reading writes nothing")
        }
    }

    // MARK: Round trips and the EX1 flag

    func testEveryCategoryRoundTripsOnBuyersAndClientsWithTheFlagKeptConsistent() throws {
        try fm.createDirectory(at: settings, withIntermediateDirectories: true)
        let clientsFolder = root.appending(path: "Clients", directoryHint: .isDirectory)
        for category in CustomerCategory.allCases {
            try LicenceFile.apply(.saveBuyer(LicenceFile.Buyer(id: "b-\(category.rawValue)", name: "Buyer \(category.label)", category: category)), in: settings)
            let json = try XCTUnwrap(buyerJSON("b-\(category.rawValue)"))
            XCTAssertEqual(json["exclusiveAgency"] as? Bool, category == .exclusiveAgency ? true : nil, category.label)
            XCTAssertEqual(json["category"] as? String, category == .buyer ? nil : category.rawValue, "\(category.label): the default is not written")

            var client = Client(id: "c-\(category.rawValue)", name: "Client \(category.label)")
            client.category = category
            let made = try ClientStore.create(client, in: clientsFolder)
            let folder = try XCTUnwrap(made.folder)
            XCTAssertEqual(ClientStore.read(folder: folder)?.category, category)
            let record = try XCTUnwrap(JSONFile.read(ClientStore.recordURL(in: folder)))
            XCTAssertEqual(record["exclusiveAgency"] as? Bool, category == .exclusiveAgency ? true : nil, category.label)
            XCTAssertEqual(record["category"] as? String, category == .client ? nil : category.rawValue)
        }
        XCTAssertEqual(categories(LicenceFile.read(in: settings)).count, CustomerCategory.allCases.count)
        for buyer in LicenceFile.read(in: settings).buyers {
            XCTAssertEqual(buyer.category.rawValue, String(buyer.id.dropFirst(2)))
        }

        // Out of Exclusive agency: the flag goes, so an EX1 build reads it as an ordinary customer too.
        var testagency = try XCTUnwrap(LicenceFile.read(in: settings).buyer("b-exclusive-agency"))
        testagency.category = .agency
        try LicenceFile.apply(.saveBuyer(testagency), in: settings)
        XCTAssertNil(buyerJSON("b-exclusive-agency")?["exclusiveAgency"])
        XCTAssertEqual(buyerJSON("b-exclusive-agency")?["category"] as? String, "agency")
    }

    func testAnUnknownCategoryIsKeptUntilChanged() throws {
        _ = try placed("alpha-cu1/licences.json", as: LicenceFile.fileName, in: settings)
        var later = try XCTUnwrap(LicenceFile.read(in: settings).buyer("later-kind"))
        later.notes = "Edited here"
        try LicenceFile.apply(.saveBuyer(later), in: settings)
        XCTAssertEqual(buyerJSON("later-kind")?["category"] as? String, "museum", "saved unchanged: another build's value stays")
        later.category = .freeSite
        try LicenceFile.apply(.saveBuyer(later), in: settings)
        XCTAssertEqual(buyerJSON("later-kind")?["category"] as? String, "free-site")
    }

    // MARK: The Customers list and the buyer sheet

    func testTheCustomersListHoldsClientsAndBuyersAndTheBuyerSheetSavesThroughTheStore() async throws {
        let library = library()
        await library.reloadLicences()
        await library.seedExclusiveAgencies()

        // Add Customer › Free site…, then the edit sheet: what BuyerEditor's Save hands the Customers page.
        let added = LicenceFile.Buyer(name: "Pexels", category: .freeSite)
        let addedProblem = await library.changeLicences(.saveBuyer(added))
        XCTAssertNil(addedProblem)
        var edited = try XCTUnwrap(library.licences.buyer(added.id))
        XCTAssertEqual(edited.category, .freeSite)
        edited.email = "contributors@example.com"
        edited.notes = "Released free"
        let editedProblem = await library.changeLicences(.saveBuyer(edited))
        XCTAssertNil(editedProblem)
        let saved = try XCTUnwrap(library.licences.buyer(added.id))
        XCTAssertEqual([saved.name, saved.email, saved.notes, saved.category.rawValue], ["Pexels", "contributors@example.com", "Released free", "free-site"])
        XCTAssertEqual(buyerJSON(added.id)?["category"] as? String, "free-site")

        // A client with a folder, in a persona's Clients folder.
        var studio = library.personas.add(name: "Fixture", id: "fixture")
        studio.clientsFolder = FolderRef(root.appending(path: "Clients", directoryHint: .isDirectory))
        library.personas.update(studio)
        var anna = Client(id: "anna-ferreira", name: "Anna Ferreira")
        anna.category = .client
        _ = try library.createClient(anna, persona: "fixture", in: root.appending(path: "Clients", directoryHint: .isDirectory))

        let list = library.customers(in: .persona("fixture"))
        XCTAssertEqual(list.map(\.name), ["Agencia", "Anna Ferreira", "Pexels", "Testagency"])
        XCTAssertEqual(list.map(\.customer.kind), [LicenceCustomer.buyer, LicenceCustomer.client, LicenceCustomer.buyer, LicenceCustomer.buyer])
        XCTAssertEqual(list.map(\.category), [.agency, .client, .freeSite, .exclusiveAgency])
    }

    // MARK: Free site

    private func context(_ library: Library, photo: LicencePhoto, now: Date) -> Exclusivity.Photo {
        let customers = library.customers(in: .unassigned)
        let set = { (category: CustomerCategory) in Set(customers.filter { $0.category == category }.map(\.customer)) }
        let names = Dictionary(uniqueKeysWithValues: customers.map { ($0.customer, $0.name) })
        return Exclusivity.Photo(licensed: Exclusivity.Licensed(licences: library.licences.licences(for: photo), names: names,
                                                                agencies: set(.exclusiveAgency), freeSites: set(.freeSite)),
                                 list: SalesChannel.examples)
    }

    func testAFreeSiteLicenceBlocksEveryExclusiveAgencyForGood() async throws {
        let library = library()
        await library.reloadLicences()
        await library.seedExclusiveAgencies()
        let pexels = LicenceFile.Buyer(id: "pexels-site", name: "Pexels", category: .freeSite)
        let stock = LicenceFile.Buyer(id: "stock", name: "Stock Agency", category: .agency)
        for buyer in [pexels, stock] {
            let problem = await library.changeLicences(.saveBuyer(buyer))
            XCTAssertNil(problem)
        }
        let photo = LicencePhoto(hash: sha, path: "/Shoots/Shoot/Finals/Shot One.JPG")
        func customer(_ id: String) -> LicenceCustomer { LicenceCustomer(kind: LicenceCustomer.buyer, id: id) }

        // Even marked exclusive with an end date long gone, the free licence never ends.
        var free = Licence(customer: customer("pexels-site"))
        free.endDate = "2001-01-01"
        free.exclusivity = Licence.exclusive
        let freeProblem = await library.changeLicences(.save(free, photo: photo), exclusivity: context(library, photo: photo, now: now), now: now)
        XCTAssertNil(freeProblem)

        let reason = "This photo is released free on Pexels, which never ends, so it can't be licensed exclusively to Testagency."
        let testagency = Licence(customer: customer("testagency"))
        let refused = await library.changeLicences(.save(testagency, photo: photo), exclusivity: context(library, photo: photo, now: now), now: now)
        XCTAssertEqual(refused, reason)
        let farFuture = Date(timeIntervalSince1970: 4_102_444_800) // 2100-01-01
        XCTAssertEqual(Exclusivity.blocker(for: .licence(testagency), in: context(library, photo: photo, now: farFuture), now: farFuture), reason)

        // Agency, Buyer and Client have no rule of their own.
        let stockProblem = await library.changeLicences(.save(Licence(customer: customer("stock")), photo: photo),
                                                        exclusivity: context(library, photo: photo, now: now), now: now)
        XCTAssertNil(stockProblem)
        XCTAssertEqual(library.licences.licences(for: photo).map(\.customer.id), ["pexels-site", "stock"])

        // Without the Free site category, the same lapsed exclusive licence no longer blocks.
        var plain = context(library, photo: photo, now: now)
        plain.licensed.freeSites = []
        plain.licensed.licences.removeAll { $0.customer.id == "stock" }
        XCTAssertNil(Exclusivity.blocker(for: .licence(testagency), in: plain, now: now))
    }
}
