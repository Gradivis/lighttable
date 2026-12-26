//
//  CustomersCU2Tests.swift
//  LightTableTests
//
//  Slice CU2: every customer opens one page, with a read-only Licences section, and every
//  customer can have a folder. From the caller's side: the photos licensed to a client and to a buyer, no section when
//  there are none, the order of the page's sections, the Thumbnails/List preference, Make Folder for a buyer (one
//  customer afterwards, in the list, the licences and exclusivity), and old files read unchanged. Settings and client
//  folders in a temporary folder of the test's own; nothing is deleted, and the real Application Support is never opened.
//

import LightTableKit
import XCTest

@MainActor
final class CustomersCU2Tests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/compat", directoryHint: .isDirectory)
    private let shaOne = "9f2c4e1a0b7d3c5e8f6a1b2c3d4e5f60718293a4b5c6d7e8f9a0b1c2d3e4f5a6"
    private let shaTwo = "1a2b3c4d5e6f708192a3b4c5d6e7f8091a2b3c4d5e6f708192a3b4c5d6e7f809"
    /// 2026-12-02 12:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_796_212_800)

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableCU2-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        SaveNotice.shared.reset()
    }

    override func tearDown() { SaveNotice.shared.reset() }

    private var settings: URL { root.appending(path: "Settings", directoryHint: .isDirectory) }
    private var clientsFolder: URL { root.appending(path: "Clients", directoryHint: .isDirectory) }

    private func library() -> Library {
        Library(persist: false, showDemo: false, personas: PersonaRegistry(folder: settings, keys: KeyStore.memory().store),
                places: StoragePlaces(folder: settings))
    }

    private func buyer(_ id: String) -> LicenceCustomer { LicenceCustomer(kind: LicenceCustomer.buyer, id: id) }
    private func client(_ id: String) -> LicenceCustomer { LicenceCustomer(kind: LicenceCustomer.client, id: id) }

    private func licence(_ customer: LicenceCustomer, type: String = "", created: TimeInterval = 0) -> Licence {
        var licence = Licence(customer: customer, type: type)
        licence.created = now.addingTimeInterval(created)
        return licence
    }

    /// A persona "fixture" whose Clients folder exists.
    private func persona(in library: Library, id: String = "fixture") throws {
        try fm.createDirectory(at: clientsFolder.appending(path: id), withIntermediateDirectories: true)
        var record = library.personas.add(name: id, id: id)
        record.clientsFolder = FolderRef(clientsFolder.appending(path: id, directoryHint: .isDirectory))
        library.personas.update(record)
    }

    // MARK: Gathering

    func testLicencesAreGatheredForClientsAndBuyersAndNoneMeansNoSection() {
        var contents = LicenceFile.Contents()
        let annaClient = Client(id: "anna", name: "Anna")
        contents.photos = [
            shaOne: LicenceFile.Photo(paths: ["/Shoots/A/Finals/One.jpg", "/Old/One.jpg"],
                                      licences: [licence(client("anna"), type: "Editorial", created: 10), licence(buyer("stock"), type: "Print", created: 20)]),
            shaTwo: LicenceFile.Photo(paths: ["/Shoots/A/Finals/Two.jpg"], licences: [licence(buyer("stock"), type: "Advertising", created: 30)]),
            // A provisional record for a path the first photo's record has: the same photo.
            "path:/Shoots/A/Finals/One.jpg": LicenceFile.Photo(paths: [], licences: [licence(buyer("stock"), type: "Social media", created: 5)]),
            // A provisional record of its own: named by its path.
            "path:/Elsewhere/Three.jpg": LicenceFile.Photo(paths: [], licences: [licence(buyer("stock"), type: "Personal use", created: 1)]),
            "other": LicenceFile.Photo(paths: ["/Shoots/B/Four.jpg"], licences: [licence(buyer("someone-else"))]),
        ]

        let anna = contents.photos(licensedTo: annaClient.licenceCustomers)
        XCTAssertEqual(anna.map(\.key), [shaOne])
        XCTAssertEqual(anna.first?.licences.map(\.type), ["Editorial"])
        XCTAssertEqual(anna.first?.name, "One.jpg")

        let stock = contents.photos(licensedTo: [buyer("stock")])
        XCTAssertEqual(stock.map(\.name), ["Two.jpg", "One.jpg", "Three.jpg"], "newest licence first")
        XCTAssertEqual(stock[1].licences.map(\.type), ["Social media", "Print"], "the provisional record joins its photo, oldest first")
        XCTAssertEqual(stock[2].paths, ["/Elsewhere/Three.jpg"])

        // A file that can't be found has no URL (the page shows a placeholder with its name), never an error.
        XCTAssertNil(stock[2].file(exists: { _ in false }))
        XCTAssertEqual(stock[1].file(exists: { $0 == "/Old/One.jpg" })?.path, "/Old/One.jpg")

        XCTAssertEqual(contents.photos(licensedTo: [client("nobody")]), [])
        XCTAssertEqual(CustomerPageSection.order(isClient: true, hasFolder: true, hasLicences: false), [.clientPage, .documents, .galleries],
                       "a client with no licences looks as before, apart from Documents above Galleries")
    }

    func testTheSectionsComeInTheirOrder() {
        XCTAssertEqual(CustomerPageSection.order(isClient: true, hasFolder: true, hasLicences: true), [.clientPage, .licences, .documents, .galleries])
        XCTAssertEqual(CustomerPageSection.order(isClient: true, hasFolder: false, hasLicences: true), [.noFolder, .licences, .galleries])
        XCTAssertEqual(CustomerPageSection.order(isClient: true, hasFolder: false, hasLicences: false), [.noFolder, .galleries])
        XCTAssertEqual(CustomerPageSection.order(isClient: false, hasFolder: false, hasLicences: true), [.makeFolder, .licences])
        XCTAssertEqual(CustomerPageSection.order(isClient: false, hasFolder: false, hasLicences: false), [.makeFolder])
    }

    // MARK: The view preference

    func testThumbnailsOrListRoundTripsThroughTheUIMapAndAnUnknownValueStays() throws {
        let folder = root.appending(path: "Prefs", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: PreferencesStore.fileName)
        let ui = UISettings(store: PreferencesStore(folder: folder))
        XCTAssertEqual(ui.customerLicencesView, .visual, "Thumbnails until changed")
        ui.customerLicencesView = .list
        XCTAssertEqual(UISettings(store: PreferencesStore(folder: folder)).customerLicencesView, .list)
        XCTAssertEqual((JSONFile.read(file)?["ui"] as? [String: Any])?[UISettings.customerLicencesViewKey] as? String, "list")
        XCTAssertEqual(UISettings.customerLicencesViewKey, "customerLicencesView")

        let other = root.appending(path: "PrefsOld", directoryHint: .isDirectory)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        let old = other.appending(path: PreferencesStore.fileName)
        try Data(#"{"version":1,"ui":{"customerLicencesView":"mosaic","presetsViewMode":"list"}}"#.utf8).write(to: old)
        let read = UISettings(store: PreferencesStore(folder: other))
        XCTAssertEqual(read.customerLicencesView, .visual)
        XCTAssertEqual(read.presetsViewMode, .list, "a separate setting from the Presets box's")
        read.tileSize = 300
        XCTAssertEqual((JSONFile.read(old)?["ui"] as? [String: Any])?[UISettings.customerLicencesViewKey] as? String, "mosaic", "left as it was")
    }

    // MARK: Make Folder

    func testMakeFolderTurnsABuyerIntoOneCustomerWithAFolderAndItsLicencesStayItsOwn() async throws {
        let library = library()
        try persona(in: library)
        try persona(in: library, id: "other")
        await library.reloadLicences()
        var agency = LicenceFile.Buyer(id: "stock-agency", name: "Stock Agency", email: "desk@example.com", source: "Agency", notes: "Pays quarterly",
                                       category: .agency)
        agency.created = now
        let saved = await library.changeLicences(.saveBuyer(agency))
        XCTAssertNil(saved)
        let photo = LicencePhoto(hash: shaOne, path: "/Shoots/A/Finals/One.jpg")
        let licensed = await library.changeLicences(.save(licence(buyer("stock-agency"), type: "Editorial"), photo: photo))
        XCTAssertNil(licensed)
        let licencesBytes = try Data(contentsOf: LicenceFile.url(in: settings))

        // Never by itself: listed as a buyer with no folder until the button is used.
        XCTAssertEqual(library.customers(in: .persona("fixture")).map(\.customer), [buyer("stock-agency")])

        // What the page's Make Folder button does, in the persona being viewed.
        let made = try library.makeFolder(for: agency, persona: "fixture", in: clientsFolder.appending(path: "fixture", directoryHint: .isDirectory))
        let folder = try XCTUnwrap(made.folder)
        let json = try XCTUnwrap(JSONFile.read(ClientStore.recordURL(in: folder)))
        XCTAssertEqual(json["name"] as? String, "Stock Agency")
        XCTAssertEqual(json["email"] as? String, "desk@example.com")
        XCTAssertEqual(json["notes"] as? String, "Pays quarterly")
        XCTAssertEqual(json["category"] as? String, "agency")
        XCTAssertEqual(json["fromBuyer"] as? String, "stock-agency")
        XCTAssertEqual(json["persona"] as? String, "fixture")
        XCTAssertEqual(try Data(contentsOf: LicenceFile.url(in: settings)), licencesBytes, "no licence record is rewritten")

        // Once in the list, as the client, under its persona; not left behind as a buyer under another.
        let list = library.customers(in: .persona("fixture"))
        XCTAssertEqual(list.map(\.customer), [client(made.id)])
        XCTAssertEqual(list.map(\.category), [.agency])
        XCTAssertEqual(library.customers(in: .persona("other")), [CustomerEntry]())

        // Its page is the client's, with its licences, and the old id still opens it.
        let reread = try XCTUnwrap(library.client(made.id, in: .persona("fixture")))
        XCTAssertEqual(reread.fromBuyer, "stock-agency")
        XCTAssertEqual(library.client(fromBuyer: "stock-agency")?.id, made.id)
        let photos = library.licences.photos(licensedTo: reread.licenceCustomers)
        XCTAssertEqual(photos.map(\.key), [shaOne])
        XCTAssertEqual(CustomerPageSection.order(isClient: true, hasFolder: true, hasLicences: !photos.isEmpty),
                       [.clientPage, .licences, .documents, .galleries])

        // Editing the client keeps the link.
        var edited = reread
        edited.notes = "Pays monthly"
        library.update(edited, in: .persona("fixture"))
        XCTAssertEqual(JSONFile.read(ClientStore.recordURL(in: folder))?["fromBuyer"] as? String, "stock-agency")
    }

    func testExclusivityTreatsAnAdoptedBuyerAndItsClientAsOneParty() throws {
        var contents = LicenceFile.Contents()
        contents.buyers = [LicenceFile.Buyer(id: "testagency", name: "Testagency", category: .exclusiveAgency),
                           LicenceFile.Buyer(id: "magazine", name: "Magazine")]
        let photo = LicencePhoto(hash: shaOne, path: "/Shoots/A/Finals/One.jpg")
        let held = licence(buyer("testagency"), type: "Exclusive buyout")
        contents.photos = [shaOne: LicenceFile.Photo(paths: [photo.path], licences: [held])]
        var testagency = Client(id: "testagency-agency", name: "Testagency")
        testagency.category = .exclusiveAgency
        testagency.fromBuyer = "testagency"

        /// As the photo panel builds it (PhotoLicensing.exclusivity): agencies from the customer list, the aliases from
        /// the clients, a name for each customer.
        func context(_ clients: [Client]) -> Exclusivity.Photo {
            let entries = CustomerEntry.all(clients: clients, buyers: contents.buyers)
            let aliases = CustomerEntry.aliases(clients: clients)
            var names = Dictionary(uniqueKeysWithValues: entries.map { ($0.customer, $0.name) })
            for (from, to) in aliases { names[from] = names[to] }
            return Exclusivity.Photo(licensed: Exclusivity.Licensed(licences: contents.licences(for: photo), names: names,
                                                                    agencies: Set(entries.filter { $0.category == .exclusiveAgency }.map(\.customer)),
                                                                    aliases: aliases),
                                     list: SalesChannel.examples)
        }
        let renewal = licence(client("testagency-agency"), type: "Exclusive buyout")

        // Before the folder, the client is another party, so the buyer's licence refuses it.
        var before = Client(id: "testagency-agency", name: "Testagency")
        before.category = .exclusiveAgency
        XCTAssertNotNil(Exclusivity.blocker(for: .licence(renewal), in: context([before]), now: now))

        // After: one party. Its own renewal is not refused; anyone else still is, by its name.
        let after = context([testagency])
        XCTAssertNil(Exclusivity.blocker(for: .licence(renewal), in: after, now: now))
        XCTAssertEqual(Exclusivity.holder(of: after, now: now), "Testagency")
        let refused = Exclusivity.blocker(for: .licence(licence(buyer("magazine"))), in: after, now: now)
        XCTAssertEqual(refused, "This photo is held exclusively by Testagency, so it can't also be licensed to Magazine. Remove the Testagency licence first if that has ended.")
        // Even without its own name in the map, the buyer is named as its client.
        var unnamed = after
        unnamed.licensed.names[buyer("testagency")] = nil
        XCTAssertEqual(unnamed.licensed.name(buyer("testagency")), "Testagency")
        // The licence sheet's list shows it once, as the client.
        XCTAssertEqual(CustomerEntry.all(clients: [testagency], buyers: contents.buyers).map(\.customer), [buyer("magazine"), client("testagency-agency")])
    }

    // MARK: Old files

    func testOldFilesReadUnchangedAndAClientWithoutABuyerGetsNoKey() throws {
        for fixture in ["alpha46/client.json", "alpha-ex1/client.json", "alpha-cu1/client.json"] {
            let folder = root.appending(path: "clients/\(fixture.replacingOccurrences(of: "/", with: "-"))", directoryHint: .isDirectory)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = ClientStore.recordURL(in: folder)
            try fm.copyItem(at: fixtures.appending(path: fixture), to: url)
            let bytes = try Data(contentsOf: url)
            let read = try XCTUnwrap(ClientStore.read(folder: folder), fixture)
            XCTAssertNil(read.fromBuyer, fixture)
            XCTAssertEqual(try Data(contentsOf: url), bytes, fixture)
            XCTAssertNil(ClientStore.merged(read, into: JSONFile.read(url) ?? [:])["fromBuyer"], fixture)
        }
        let licences = root.appending(path: "lic", directoryHint: .isDirectory)
        try fm.createDirectory(at: licences, withIntermediateDirectories: true)
        let url = LicenceFile.url(in: licences)
        try fm.copyItem(at: fixtures.appending(path: "alpha-cu1/licences.json"), to: url)
        let bytes = try Data(contentsOf: url)
        let contents = LicenceFile.read(in: licences)
        for entry in contents.buyers { _ = contents.photos(licensedTo: [buyer(entry.id)]) }
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }
}
