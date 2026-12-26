//
//  ArtemisLicenceToolsTests.swift
//  LightTableTests
//
//  MCP-LICENCE (list_buyers, list_licences, ensure_buyer, grant_licence), from Artemis's side of the bridge. Fake
//  photoshoot, originals.json rows and finals under a unique temporary folder; licences.json beside a temporary
//  personas.json. Nothing is deleted.
//

import XCTest

@MainActor
final class ArtemisLicenceToolsTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        // The tools read the channel list from the shared store (in memory under the tests), empty until the user adds one.
        SalesChannel.save(SalesChannel.examples)
        addTeardownBlock { PreferencesStore.shared.set(nil, forKey: SalesChannel.preferencesKey) }
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableArtemisLicence/\(UUID().uuidString)", directoryHint: .isDirectory)
        for folder in [root.appending(path: "Photography/Fixture Studio"), root.appending(path: "Bench")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    // MARK: Set-up

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(root.appending(path: "Photography/Fixture Studio"))
        p.photoDumpFolder = FolderRef(root.appending(path: "Bench"))
        // The ensure_buyer fix: a Clients folder, for a client of a buyer's name.
        try? fm.createDirectory(at: root.appending(path: "Clients"), withIntermediateDirectories: true)
        p.clientsFolder = FolderRef(root.appending(path: "Clients"))
        registry.update(p)
        return Library(persist: false, showDemo: false, personas: registry, places: StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)")))
    }

    /// "Hills - North" with originals.json rows for DSCF0766, 0768 and 0771, two DSCF0000 in two day folders, and its
    /// finals in Stock (0766 plain, 0768 with _V1, 0771, 0000, 0100 whose original has no row, 0777 with no original).
    private func north(_ library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Hills - North", kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        let rows = ["DSCF0766.RAF", "DSCF0768.RAF", "DSCF0771.RAF", "2026-12-01/DSCF0000.RAF", "2026-12-02/DSCF0000.RAF"].map { path in
            OriginalEntry(path: path, size: 10, modified: .now, sha256: "hash-" + path.replacingOccurrences(of: "/", with: "-"), ingested: .now, source: "card")
        }
        try OriginalsIndex.add(rows, in: shoot.folder, photoshoot: record.id)
        let bench = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        try fm.createDirectory(at: bench, withIntermediateDirectories: true)
        try Data([1]).write(to: bench.appending(path: "DSCF0100.JPG"))
        let stock = shoot.folder.appending(path: "Stock")
        try fm.createDirectory(at: stock, withIntermediateDirectories: true)
        for name in ["Hills---North-DSCF0766.png", "Hills---North-DSCF0768_V1.png", "Hills---North-DSCF0771.png", "Hills---North-DSCF0000.png",
                     "Hills---North-DSCF0100.png", "Hills---North-DSCF0777.png"] {
            try Data([2]).write(to: stock.appending(path: name))
        }
        return shoot
    }

    private func registry(_ library: Library) throws -> ToolRegistry {
        try ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: ArtemisSwitches.Values())).makeRegistry()
    }

    private func run(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async throws -> ToolResult { try await registry.tools[name]!.run(a) }

    private func ok(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async throws -> JSON {
        guard case let .ok(out) = try await run(registry, name, a) else { XCTFail("\(name) asked"); return .null }
        return out
    }

    private func asks(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async throws -> String {
        guard case let .needsConfirmation(pending) = try await run(registry, name, a) else { XCTFail("\(name) ran without asking"); return "" }
        return pending.summary
    }

    private func refused(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async -> String? {
        do { _ = try await run(registry, name, a); return nil } catch let error as ToolError { return error.message } catch { return "\(error)" }
    }

    private func file(_ library: Library) -> URL { LicenceFile.url(in: library.personas.folder) }

    private func licences(_ library: Library) -> [Licence] { LicenceFile.read(in: library.personas.folder).photos.values.flatMap(\.licences) }

    private func addBuyer(_ library: Library, _ name: String, _ category: CustomerCategory) throws -> String {
        let buyer = LicenceFile.Buyer(name: name, category: category)
        try LicenceFile.apply(.saveBuyer(buyer), in: library.personas.folder)
        return buyer.id
    }

    private func grant(_ shoot: Photoshoot, _ items: [String], buyer: String = "pexels", published: String? = nil) -> [String: JSON] {
        var a: [String: JSON] = ["photoshoot": .string(ArtemisTools.id(of: shoot)), "items": .array(items.map(JSON.string)), "buyer": .string(buyer),
                                 "kind": "Free/CC License", "date": "2026-12-09"]
        if let published { a["published_at"] = .string(published) }
        return a
    }

    // MARK: The catalogue

    func testCataloguedAsTwoReadsAndTwoWritesThatAsk() throws {
        let tools = try registry(library()).tools
        for name in ["list_buyers", "list_licences"] { XCTAssertEqual(tools[name]?.mayNeedConfirmation, false, name) }
        for name in ["ensure_buyer", "grant_licence"] { XCTAssertEqual(tools[name]?.mayNeedConfirmation, true, name) }
        XCTAssertEqual(Set(ArtemisTools.licenceToolNames), ["list_buyers", "list_licences", "ensure_buyer", "grant_licence"])
    }

    // MARK: ensure_buyer and list_buyers

    func testEnsureBuyerAsksThenAddsAndThenReturnsTheExistingOneUntouched() async throws {
        let library = library()
        let registry = try registry(library)
        let summary = try await asks(registry, "ensure_buyer", ["name": "Pexels", "category": "free-site"])
        XCTAssertTrue(summary.contains("Pexels") && summary.contains("Free site"), summary)
        XCTAssertFalse(fm.fileExists(atPath: file(library).path), "nothing written before Do It")
        do { let problem = await library.confirmArtemisRequest(); XCTAssertNil(problem, problem ?? "") }
        let listed = try await ok(registry, "list_buyers", [:])
        let buyers = listed["buyers"]?.arrayValue ?? []
        XCTAssertEqual(buyers.count, 1)
        XCTAssertEqual(buyers.first?["name"]?.stringValue, "Pexels")
        XCTAssertEqual(buyers.first?["category"]?.stringValue, "free-site")
        XCTAssertNotNil(buyers.first?["id"]?.stringValue)
        let before = try Data(contentsOf: file(library))
        let again = try await ok(registry, "ensure_buyer", ["name": "pexels", "category": "agency"])
        XCTAssertEqual(again["created"], false)
        XCTAssertEqual(again["category"]?.stringValue, "free-site", "an existing buyer is never edited")
        XCTAssertEqual(try Data(contentsOf: file(library)), before)
    }

    // MARK: grant_licence

    func testGrantResolvesFinalsToOriginalsAndReportsTheRestNothingWrittenBeforeDoIt() async throws {
        let library = library()
        let shoot = try north(library)
        _ = try addBuyer(library, "Pexels", .freeSite)
        let registry = try registry(library)
        let before = try Data(contentsOf: file(library))
        let items = ["Hills---North-DSCF0766", "Hills---North-DSCF0768_V1.png", shoot.folder.appending(path: "Stock/Hills---North-DSCF0771.png").path,
                     "Hills---North-DSCF0000", "Hills---North-DSCF0100", "Hills---North-DSCF0777", "Nowhere-DSCF1234"]
        let summary = try await asks(registry, "grant_licence", grant(shoot, items))
        XCTAssertTrue(summary.contains("New (3)"), summary)
        XCTAssertTrue(summary.contains("DSCF0766.RAF") && summary.contains("DSCF0768.RAF") && summary.contains("DSCF0771.RAF"), summary)
        XCTAssertTrue(summary.contains("Left out (4)"), summary)
        XCTAssertTrue(summary.contains("Hills---North-DSCF0000: More than one original matches"), summary)
        XCTAssertTrue(summary.contains("Hills---North-DSCF0100: Its original DSCF0100.JPG has no content hash"), summary)
        XCTAssertTrue(summary.contains("Hills---North-DSCF0777: No original"), summary)
        XCTAssertTrue(summary.contains("Nowhere-DSCF1234: No final of that name"), summary)
        // ASK-UX-a: a question, the shared facts once, one photo per line, hashes only under Details.
        let question = try XCTUnwrap(library.artemisRequest?.ask)
        XCTAssertEqual(question.title, "Record 3 Pexels licences?")
        XCTAssertEqual(question.facts.map(\.label), ["Buyer", "Licence", "Date", "Published", "Photoshoot"])
        XCTAssertEqual(question.sections.first?.lines, ["DSCF0766", "DSCF0768", "DSCF0771"])
        XCTAssertEqual(question.footer, LicenceGrant.footer)
        ArtemisAskTests.assertNoHashOutsideDetails(question)
        XCTAssertEqual(try Data(contentsOf: file(library)), before, "nothing written before Do It")

        do { let problem = await library.confirmArtemisRequest(); XCTAssertNil(problem, problem ?? "") }
        let written = licences(library)
        XCTAssertEqual(written.count, 3)
        XCTAssertTrue(written.allSatisfy { $0.type == "Free/CC License" && $0.startDate == "2026-12-09" && $0.published.isEmpty })
        let contents = LicenceFile.read(in: library.personas.folder)
        XCTAssertEqual(Set(contents.photos.keys), ["hash-DSCF0766.RAF", "hash-DSCF0768.RAF", "hash-DSCF0771.RAF"], "keyed by the original's hash")
        XCTAssertEqual(contents.photos["hash-DSCF0766.RAF"]?.paths.first, Library.pathKey(shoot.folder.appending(path: "Stock/Hills---North-DSCF0766.png")))

        // Once done, asking again changes nothing and answers at once, per item.
        let again = try await ok(registry, "grant_licence", grant(shoot, ["Hills---North-DSCF0766", "Hills---North-DSCF0777"]))
        XCTAssertEqual(again["written"], false)
        let rows = again["items"]?.arrayValue ?? []
        XCTAssertEqual(rows.first?["action"]?.stringValue, "unchanged")
        XCTAssertEqual(rows.first?["original"]?["name"]?.stringValue, "DSCF0766.RAF")
        XCTAssertEqual(rows.first?["original"]?["hash_prefix"]?.stringValue, "hash-DSC")
        XCTAssertNotNil(rows.last?["refused"]?.stringValue)
    }

    /// LICENCE-FIX: finals carrying the Finder hidden flag (UF_HIDDEN, set by some exports) are still finals; only
    /// dot-named files stay out of the listing.
    func testGrantFindsFinalsWithTheFinderHiddenFlag() async throws {
        let library = library()
        let shoot = try north(library)
        _ = try addBuyer(library, "Pexels", .freeSite)
        let registry = try registry(library)
        for name in ["Hills---North-DSCF0766.png", "Hills---North-DSCF0771.png"] {
            var url = shoot.folder.appending(path: "Stock/\(name)")
            var values = URLResourceValues()
            values.isHidden = true
            try url.setResourceValues(values)
            XCTAssertEqual(try url.resourceValues(forKeys: [.isHiddenKey]).isHidden, true, name)
        }
        try Data([2]).write(to: shoot.folder.appending(path: "Stock/.Hills---North-DSCF0768.png"))
        let summary = try await asks(registry, "grant_licence", grant(shoot, ["Hills---North-DSCF0766", "Hills---North-DSCF0771", ".Hills---North-DSCF0768.png"]))
        XCTAssertTrue(summary.contains("New (2)"), summary)
        XCTAssertTrue(summary.contains("DSCF0766.RAF") && summary.contains("DSCF0771.RAF"), summary)
        XCTAssertTrue(summary.contains(".Hills---North-DSCF0768.png: No final of that name"), summary)
    }

    func testRegrantSetsPublishedAtOnTheSameLicenceWithoutADuplicate() async throws {
        let library = library()
        let shoot = try north(library)
        _ = try addBuyer(library, "Pexels", .freeSite)
        let registry = try registry(library)
        _ = try await asks(registry, "grant_licence", grant(shoot, ["Hills---North-DSCF0766"]))
        do { let problem = await library.confirmArtemisRequest(); XCTAssertNil(problem, problem ?? "") }
        let first = try XCTUnwrap(licences(library).first)
        let summary = try await asks(registry, "grant_licence", grant(shoot, ["Hills---North-DSCF0766"], buyer: "PEXELS", published: "https://www.pexels.com/photo/123"))
        XCTAssertTrue(summary.contains("Updated (1)"), summary)
        do { let problem = await library.confirmArtemisRequest(); XCTAssertNil(problem, problem ?? "") }
        let after = licences(library)
        XCTAssertEqual(after.count, 1)
        XCTAssertEqual(after.first?.id, first.id)
        XCTAssertEqual(after.first?.published.map(\.url), ["https://www.pexels.com/photo/123"])
        let listed = try await ok(registry, "list_licences", ["photoshoot": "hills - north"])
        let row = try XCTUnwrap(listed["licences"]?.arrayValue?.first)
        XCTAssertEqual(row["published_at"]?.stringValue, "https://www.pexels.com/photo/123")
        XCTAssertEqual(row["kind"]?.stringValue, "Free/CC License")
        XCTAssertEqual(row["date"]?.stringValue, "2026-12-09")
        XCTAssertEqual(row["buyer"]?["name"]?.stringValue, "Pexels")
        XCTAssertEqual(row["photo"]?["original"]?.stringValue, "DSCF0766.RAF")
        XCTAssertEqual(row["photo"]?["original_hash"]?.stringValue, "hash-DSCF0766.RAF")
        XCTAssertEqual(row["photo"]?["file"]?.stringValue, "Hills---North-DSCF0766.png")
    }

    // MARK: LIC-RENEW: granting again once the licence has ended

    /// A licence of DSCF0766 that ended in 2021, with a link and terms of its own, as the photo panel saves one.
    private func ended(_ library: Library, _ buyer: String, _ type: String, exclusivity: String = "") async throws -> Licence {
        var licence = Licence(customer: LicenceCustomer(kind: LicenceCustomer.buyer, id: buyer), type: type, startDate: "2020-01-01")
        (licence.endDate, licence.exclusivity, licence.fee) = ("2021-01-01", exclusivity, "EUR 100")
        licence.published = [Licence.Published(channel: "Old", url: "https://old.example/1", date: "2020-01-01")]
        let problem = await library.changeLicences(.save(licence, photo: LicencePhoto(hash: "hash-DSCF0766.RAF", path: "/x/a.png")))
        XCTAssertNil(problem)
        return try XCTUnwrap(licences(library).first { $0.id == licence.id })
    }

    private func confirm(_ library: Library) async {
        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem, problem ?? "")
    }

    func testGrantingAgainAfterTheLicenceEndedRecordsANewOneAndKeepsTheOld() async throws {
        let library = library(), shoot = try north(library)
        let old = try await ended(library, try addBuyer(library, "Agency", .agency), "Rights-managed")
        let registry = try registry(library)
        var a = grant(shoot, ["Hills---North-DSCF0766"], buyer: "agency", published: "https://new.example/2")
        a["kind"] = "rights-managed"
        let summary = try await asks(registry, "grant_licence", a)
        XCTAssertTrue(summary.contains("ended 1 Jan 2021, kept as it is"), summary)
        XCTAssertEqual(licences(library), [old], "nothing written before Do It")
        await confirm(library)
        let after = licences(library)
        XCTAssertEqual(after.count, 2)
        XCTAssertEqual(after.first { $0.id == old.id }, old, "the ended licence is not touched")
        let new = try XCTUnwrap(after.first { $0.id != old.id })
        XCTAssertEqual([new.type, new.startDate, new.endDate, new.fee], ["Rights-managed", "2026-12-09", "", ""])
        XCTAssertEqual(new.published.map(\.url), ["https://new.example/2"])

        // The new one is now the licence granting again updates: never a third.
        let again = try await ok(registry, "grant_licence", a)
        XCTAssertEqual(again["items"]?.arrayValue?.first?["action"], "unchanged")
        a["published_at"] = "https://new.example/3"
        _ = try await asks(registry, "grant_licence", a)
        await confirm(library)
        XCTAssertEqual(licences(library).count, 2)
        XCTAssertEqual(licences(library).first { $0.id == new.id }?.published.map(\.url), ["https://new.example/2", "https://new.example/3"])
        XCTAssertEqual(licences(library).first { $0.id == old.id }, old)

        // list_licences gives both, the ended one first and said to be.
        let listed = try await ok(registry, "list_licences", ["photoshoot": "Hills - North", "buyer": "Agency"])
        let rows = listed["licences"]?.arrayValue ?? []
        XCTAssertEqual(rows.map { $0["licence_id"]?.stringValue }, [old.id, new.id])
        XCTAssertEqual(rows.map { $0["ended"] }, [true, false])
        XCTAssertEqual(rows.map { $0["end_date"] }, ["2021-01-01", ""])
        XCTAssertEqual(rows.map { $0["published_at"] }, ["https://old.example/1", "https://new.example/3"])
        let check = try await ok(registry, "check_licence", ["photoshoot": "Hills - North", "finals": ["Hills---North-DSCF0766"], "buyer": "Agency", "kind": "Rights-managed"])
        XCTAssertEqual(check["finals"]?.arrayValue?.first?["already_recorded"], true, "the live one counts, though an ended one comes first")
    }

    func testAnEndedLicenceIsOnlyChangedWhenAmendEndedIsSaid() async throws {
        let library = library(), shoot = try north(library)
        let old = try await ended(library, try addBuyer(library, "Agency", .agency), "Rights-managed")
        let registry = try registry(library)
        var a = grant(shoot, ["Hills---North-DSCF0766", "Hills---North-DSCF0771"], buyer: "Agency", published: "https://old.example/2")
        (a["kind"], a["amend_ended"]) = ("Rights-managed", true)
        let summary = try await asks(registry, "grant_licence", a)
        XCTAssertTrue(summary.contains("Updated (1)") && summary.contains("DSCF0766 (ended 1 Jan 2021)"), summary)
        XCTAssertTrue(summary.contains("Hills---North-DSCF0771: It has no ended Rights-managed licence to Agency to change."), summary)
        await confirm(library)
        let after = licences(library)
        XCTAssertEqual(after.map(\.id), [old.id], "no new licence, and none for the photo without an ended one")
        XCTAssertEqual(after.first?.published.map(\.url), ["https://old.example/1", "https://old.example/2"])
        XCTAssertEqual([after.first?.startDate, after.first?.endDate], ["2020-01-01", "2021-01-01"])
        a["amend_ended"] = "yes"
        let refusal = await refused(registry, "grant_licence", a)
        XCTAssertNotNil(refusal)
    }

    /// The photo panel's Add Licence and grant_licence come to the same two records, through changeLicences.
    func testThePhotoPanelAddsARenewalAsTheBridgeDoesAndExclusivityReadsBoth() async throws {
        let library = library(), shoot = try north(library)
        let agency = try addBuyer(library, "Agency X", .exclusiveAgency), other = try addBuyer(library, "Agency Y", .exclusiveAgency)
        let old = try await ended(library, agency, "Rights-managed")
        let photo = LicencePhoto(hash: "hash-DSCF0766.RAF", path: "/x/a.png")
        func context() -> Exclusivity.Photo {
            Exclusivity.Photo(licensed: Exclusivity.Licensed(licences: library.licences.licences(for: photo),
                                                            agencies: Set([agency, other].map { LicenceCustomer(kind: LicenceCustomer.buyer, id: $0) })))
        }
        XCTAssertNil(Exclusivity.holder(of: context()), "the ended licence holds nothing")
        let renewal = Licence(customer: old.customer, type: old.type, startDate: "2026-12-09")
        do { let problem = await library.changeLicences(.save(renewal, photo: photo), exclusivity: context()); XCTAssertNil(problem) }
        XCTAssertEqual(library.licences.licences(for: photo).map(\.id), [old.id, renewal.id])
        XCTAssertEqual(library.licences.licences(for: photo).first, old)
        XCTAssertNotNil(Exclusivity.holder(of: context()), "the renewal holds the photo again")
        let registry = try registry(library)
        var a = grant(shoot, ["Hills---North-DSCF0766"], buyer: "Agency Y")
        a["kind"] = "Rights-managed"
        let out = try await ok(registry, "grant_licence", a)
        XCTAssertTrue(out["items"]?.arrayValue?.first?["refused"]?.stringValue?.contains("held exclusively by Agency X") == true, "\(out)")
    }

    /// A renewal is checked as a new licence: someone else holding the photo since, or a channel record, refuses it.
    func testARenewalIsRefusedWhenThePhotoIsHeldOrOnAChannelSince() async throws {
        let library = library(), shoot = try north(library)
        let x = try addBuyer(library, "Agency X", .exclusiveAgency), y = try addBuyer(library, "Agency Y", .exclusiveAgency)
        let old = try await ended(library, x, "Rights-managed")
        let photo = LicencePhoto(hash: "hash-DSCF0766.RAF", path: "/x/a.png")
        let registry = try registry(library)
        var a = grant(shoot, ["Hills---North-DSCF0766"], buyer: "Agency X")
        a["kind"] = "Rights-managed"
        // On a channel, recorded on a final in the Finals folder.
        let finals = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
        try Data([2]).write(to: finals.appending(path: "Hills---North-DSCF0766.jpg"))
        await library.reloadPicks(of: shoot)
        try await library.setChannels(.add(channel: "marketplace"), for: "Hills---North-DSCF0766.jpg", in: shoot).value
        a["items"] = [.string(finals.appending(path: "Hills---North-DSCF0766.jpg").path)]
        let onChannel = try await ok(registry, "grant_licence", a)
        XCTAssertTrue(onChannel["items"]?.arrayValue?.first?["refused"]?.stringValue?.contains("already has a Marketplace record") == true, "\(onChannel)")
        // Held by another agency since.
        let live = Licence(customer: LicenceCustomer(kind: LicenceCustomer.buyer, id: y), type: "Rights-managed", startDate: "2022-01-01")
        do { let problem = await library.changeLicences(.save(live, photo: photo)); XCTAssertNil(problem) }
        let held = try await ok(registry, "grant_licence", a)
        XCTAssertTrue(held["items"]?.arrayValue?.first?["refused"]?.stringValue?.contains("held exclusively by Agency Y") == true, "\(held)")
        XCTAssertEqual(Set(licences(library).map(\.id)), [old.id, live.id])
    }

    func testALicenceRunsToTheEndOfItsEndDateAndTheLatestEndedIsTheOneRenewed() {
        let buyer = LicenceCustomer(kind: LicenceCustomer.buyer, id: "b")
        func licence(_ id: String, ends: String) -> Licence {
            var out = Licence(id: id, customer: buyer, type: "Print")
            out.endDate = ends
            return out
        }
        XCTAssertFalse(licence("a", ends: "2026-12-22").hasEnded(today: "2026-12-22"))
        XCTAssertTrue(licence("a", ends: "2026-12-21").hasEnded(today: "2026-12-22"))
        XCTAssertFalse(licence("a", ends: "").hasEnded(today: "2026-12-22"))
        XCTAssertFalse(licence("a", ends: "soon").hasEnded(today: "2026-12-22"))
        let held = [licence("1", ends: "2024-01-01"), licence("2", ends: "2025-01-01"), licence("3", ends: "2023-01-01"), licence("4", ends: "")]
        let both = Licence.standing(in: held, customer: buyer, type: "print", today: "2026-12-22")
        XCTAssertEqual([both.current?.id, both.ended.last?.id], ["4", "2"])
        XCTAssertNil(Licence.standing(in: held, customer: buyer, type: "Editorial", today: "2026-12-22").ended.last)
    }

    func testARenewalCarriesOverExclusivityAndTerritory() async throws { try await renewsExclusive(saying: false) }

    func testTermsSaidInTheCallWinOverTheEndedLicences() async throws { try await renewsExclusive(saying: true) }

    private func renewsExclusive(saying said: Bool) async throws {
        let library = library(), shoot = try north(library)
        var old = try await ended(library, try addBuyer(library, "Studio", .buyer), "Print", exclusivity: Licence.exclusive)
        old.territory = "Portugal"
        do { let problem = await library.changeLicences(.save(old, photo: LicencePhoto(hash: "hash-DSCF0766.RAF", path: "/x/a.png"))); XCTAssertNil(problem) }
        let registry = try registry(library)
        let check = try await ok(registry, "check_licence", ["photoshoot": "Hills - North", "finals": ["Hills---North-DSCF0766"], "buyer": "Studio", "kind": "Print"])
        XCTAssertEqual(check["finals"]?.arrayValue?.first?["exclusive"], true, "checked as it would be recorded")
        var a = grant(shoot, ["Hills---North-DSCF0766"], buyer: "Studio")
        a["kind"] = "Print"
        if said { (a["exclusivity"], a["territory"]) = ("non-exclusive", "Spain") }
        let summary = try await asks(registry, "grant_licence", a)
        XCTAssertEqual(summary.contains("Carried over: exclusive, Portugal"), !said, summary)
        XCTAssertEqual(summary.contains("Print, non-exclusive, Spain"), said, summary)
        await confirm(library)
        let new = try XCTUnwrap(licences(library).first { $0.id != old.id })
        XCTAssertEqual([new.exclusivity, new.territory, new.fee, new.endDate], said ? ["non-exclusive", "Spain", "", ""] : ["exclusive", "Portugal", "", ""])

        // Terms already said are never changed by granting again.
        (a["exclusivity"], a["territory"]) = (said ? "exclusive" : "non-exclusive", nil)
        let out = try await ok(registry, "grant_licence", a)
        XCTAssertTrue(out["items"]?.arrayValue?.first?["refused"]?.stringValue?.contains("already has the exclusivity") == true, "\(out)")
    }

    func testAnOldGrantRunAgainIsNeverARenewal() async throws {
        let library = library(), shoot = try north(library)
        let old = try await ended(library, try addBuyer(library, "Agency", .agency), "Rights-managed")
        let registry = try registry(library)
        var a = grant(shoot, ["Hills---North-DSCF0766"], buyer: "Agency", published: "https://old.example/1")
        a["kind"] = "Rights-managed"
        func action(_ date: String, _ link: String?) async throws -> JSON {
            (a["date"], a["published_at"]) = (.string(date), link.map(JSON.string))
            return try await ok(registry, "grant_licence", a)["items"]?.arrayValue?.first ?? .null
        }
        for _ in 0..<2 {
            // The same again once a renewal runs beside it: that one is not given the old link either.
            for (date, link) in [("2020-01-01", "https://old.example/1"), ("2021-01-01", nil)] as [(String, String?)] {
                let row = try await action(date, link)
                XCTAssertEqual(row["action"], "unchanged", "\(date): \(row)")
            }
            for (date, link) in [("2020-01-01", "https://old.example/9"), ("2019-01-01", nil)] as [(String, String?)] {
                let row = try await action(date, link)
                XCTAssertTrue(row["refused"]?.stringValue?.contains("ended 1 Jan 2021") == true, "\(date): \(row)")
            }
            XCTAssertEqual(licences(library).filter { $0.id == old.id }, [old])
            guard licences(library).count == 1 else { break }
            (a["date"], a["published_at"]) = ("2021-01-02", nil)
            _ = try await asks(registry, "grant_licence", a)
            await confirm(library)
            XCTAssertEqual(licences(library).count, 2, "the day after it ended is a renewal")
        }
        XCTAssertEqual(licences(library).count, 2)
        XCTAssertEqual(licences(library).first { $0.id != old.id }?.published, [])
    }

    /// A buyer given a folder is the client it became: its licences are found under either.
    func testABuyerTurnedClientIsOnePartyForStandingAndRenewal() {
        let buyer = LicenceCustomer(kind: LicenceCustomer.buyer, id: "b"), client = LicenceCustomer(kind: LicenceCustomer.client, id: "c")
        let aliases = [buyer: client]
        let live = Licence(id: "live", customer: buyer, type: "Print", startDate: "2026-01-01")
        XCTAssertEqual(Licence.standing(in: [live], customer: client, type: "Print", today: "2026-12-22", aliases: aliases).current?.id, "live")
        XCTAssertNil(Licence.standing(in: [live], customer: client, type: "Print", today: "2026-12-22").current)

        // Add Licence in the photo panel: what a new licence renews, and what it takes.
        var old = live
        (old.endDate, old.exclusivity, old.territory, old.fee) = ("2026-06-01", Licence.exclusive, "Portugal", "EUR 5")
        var new = Licence(customer: client, type: "print", startDate: "2026-12-01")
        func renewed(_ held: [Licence]) -> Licence? { new.renewed(in: held, today: "2026-12-22", aliases: aliases) }
        XCTAssertEqual(renewed([old]), old)
        let carried = new.carrying(from: old)
        XCTAssertEqual([carried.exclusivity, carried.territory, carried.fee, carried.endDate], [Licence.exclusive, "Portugal", "", ""])
        XCTAssertEqual(LicenceWords.renews(old, as: new), "Renews the licence that ended 2026-06-01. Carried over unless set below: exclusive, Portugal.")
        new.exclusivity = Licence.nonExclusive
        XCTAssertEqual(new.carrying(from: old).exclusivity, Licence.nonExclusive)
        XCTAssertNil(renewed([old, Licence(customer: client, type: "Print", startDate: "2026-07-01")]), "one of its kind runs")
        new.startDate = "2026-05-01"
        XCTAssertNil(renewed([old]), "it starts before the other ended")
    }

    /// Through the bridge: the buyer's licence is live, then a client is made from the buyer.
    func testGrantingToAClientMadeFromABuyerUpdatesTheBuyersLicence() async throws {
        let library = library(), shoot = try north(library)
        let buyer = try addBuyer(library, "Agency", .agency)
        let registry = try registry(library)
        _ = try await asks(registry, "grant_licence", grant(shoot, ["Hills---North-DSCF0766"], buyer: "Agency"))
        await confirm(library)
        var client = Client(id: "agency-client", name: "Agency")
        client.fromBuyer = buyer
        _ = try library.createClient(client, persona: "fx-studio", in: root.appending(path: "Clients"))
        XCTAssertEqual(CustomerEntry.aliases(clients: library.allClients).keys.map(\.id), [buyer])
        let out = try await ok(registry, "grant_licence", grant(shoot, ["Hills---North-DSCF0766"], buyer: "Agency"))
        XCTAssertEqual(out["buyer"]?["kind"], "client")
        XCTAssertEqual(out["items"]?.arrayValue?.first?["action"], "unchanged")
        XCTAssertEqual(licences(library).count, 1)
    }

    func testListLicencesPerBuyer() async throws {
        let library = library()
        let shoot = try north(library)
        _ = try addBuyer(library, "Pexels", .freeSite)
        _ = try addBuyer(library, "Marketplace", .buyer)
        let registry = try registry(library)
        _ = try await asks(registry, "grant_licence", grant(shoot, ["Hills---North-DSCF0766", "Hills---North-DSCF0771"]))
        do { let problem = await library.confirmArtemisRequest(); XCTAssertNil(problem, problem ?? "") }
        let pexels = try await ok(registry, "list_licences", ["buyer": "pexels"])
        XCTAssertEqual(pexels["count"], 2)
        let marketplace = try await ok(registry, "list_licences", ["buyer": "Marketplace"])
        XCTAssertEqual(marketplace["count"], 0)
        let unknown = await refused(registry, "list_licences", ["buyer": "Nobody"])
        XCTAssertNotNil(unknown)
    }

    func testUnknownBuyerIsRefusedUnlessCreateIsSaidThenItIsAddedInTheSameDoIt() async throws {
        let library = library()
        let shoot = try north(library)
        let registry = try registry(library)
        let refusal = await refused(registry, "grant_licence", grant(shoot, ["Hills---North-DSCF0766"], buyer: "Pexels"))
        XCTAssertTrue(refusal?.contains("No buyer") == true, refusal ?? "")
        XCTAssertFalse(fm.fileExists(atPath: file(library).path))
        var a = grant(shoot, ["Hills---North-DSCF0766"], buyer: "Pexels")
        a["create_buyer_if_missing"] = "free-site"
        let summary = try await asks(registry, "grant_licence", a)
        XCTAssertTrue(summary.contains("Buyer: Pexels (free site, added first)"), summary)
        XCTAssertFalse(fm.fileExists(atPath: file(library).path), "nothing written before Do It")
        do { let problem = await library.confirmArtemisRequest(); XCTAssertNil(problem, problem ?? "") }
        let contents = LicenceFile.read(in: library.personas.folder)
        let buyer = try XCTUnwrap(contents.buyers.first)
        XCTAssertEqual(buyer.category, .freeSite)
        XCTAssertEqual(licences(library).first?.customer, LicenceCustomer(kind: LicenceCustomer.buyer, id: buyer.id))
    }

    func testDoItRefusesWhenSomethingChangedSinceTheQuestion() async throws {
        let library = library()
        let shoot = try north(library)
        let id = try addBuyer(library, "Pexels", .freeSite)
        let registry = try registry(library)
        _ = try await asks(registry, "grant_licence", grant(shoot, ["Hills---North-DSCF0766"]))
        // The same licence recorded by hand in the meantime.
        try LicenceFile.apply(.save(Licence(customer: LicenceCustomer(kind: LicenceCustomer.buyer, id: id), type: "Free/CC License", startDate: "2026-12-09"),
                                    photo: LicencePhoto(hash: "hash-DSCF0766.RAF", path: "/x")), in: library.personas.folder)
        let before = try Data(contentsOf: file(library))
        let problem = await library.confirmArtemisRequest()
        XCTAssertTrue(problem?.contains("changed since") == true, problem ?? "")
        XCTAssertEqual(try Data(contentsOf: file(library)), before)
    }

    /// LNK1: the exact Pexels call (2026-12-09) still resolves to the same six RAF hashes, now through LicenceLink, with
    /// each RAF's camera JPG beside it in the RAW Workbench (the JPGs have hashes of their own, never used).
    static let pexelsSix = ["0766", "0768", "0771", "0773", "0790", "0792"].map { "Hills---North-DSCF\($0)" }

    func testThePexelsPayloadResolvesToTheSameSixRAFHashes() async throws {
        let library = library()
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Hills - North", kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        let bench = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        try fm.createDirectory(at: bench, withIntermediateDirectories: true)
        let stock = shoot.folder.appending(path: "Stock")
        try fm.createDirectory(at: stock, withIntermediateDirectories: true)
        var rows: [OriginalEntry] = []
        for name in Self.pexelsSix {
            let stem = String(name.dropFirst("Hills---North-".count))
            for ext in ["RAF", "JPG"] {
                try Data([1]).write(to: bench.appending(path: "\(stem).\(ext)"))
                rows.append(OriginalEntry(path: "\(stem).\(ext)", size: 10, modified: .now, sha256: "hash-\(stem).\(ext)", ingested: .now, source: "card"))
            }
            try Data([2]).write(to: stock.appending(path: name + ".png"))
        }
        try OriginalsIndex.add(rows, in: shoot.folder, photoshoot: record.id)
        _ = try addBuyer(library, "Pexels", .freeSite)
        let registry = try registry(library)
        let summary = try await asks(registry, "grant_licence", ["photoshoot": "Hills - North", "items": .array(Self.pexelsSix.map(JSON.string)),
                                                                 "buyer": "Pexels", "kind": "Free/CC License"])
        XCTAssertTrue(summary.contains("New (6)"), summary)
        do { let problem = await library.confirmArtemisRequest(); XCTAssertNil(problem, problem ?? "") }
        let contents = LicenceFile.read(in: library.personas.folder)
        XCTAssertEqual(Set(contents.photos.keys), Set(Self.pexelsSix.map { "hash-\($0.dropFirst("Hills---North-".count)).RAF" }))
        XCTAssertTrue(contents.photos.values.allSatisfy { $0.licences.count == 1 && $0.licences[0].type == "Free/CC License" })
        // LNK3: each records the final it was granted on, hashed once on Do It.
        for name in Self.pexelsSix {
            let key = "hash-\(name.dropFirst("Hills---North-".count)).RAF"
            let granted = try XCTUnwrap(contents.photos[key]?.licences.first?.grantedOn, name)
            XCTAssertEqual(granted, GrantedOn(photoshoot: record.id, side: GrantedOn.final, path: "Stock/\(name).png", size: 1, sha256: RecordStore.sha256(Data([2]))))
        }
    }

    /// LNK3 (decision 4): a licence granted before LNK3 gains grantedOn when the same grant is run again; nothing else changes.
    func testRerunningAnEarlierGrantAddsGrantedOn() async throws {
        let library = library()
        let shoot = try north(library)
        let id = try addBuyer(library, "Pexels", .freeSite)
        try LicenceFile.apply(.save(Licence(id: "pre", customer: LicenceCustomer(kind: LicenceCustomer.buyer, id: id), type: "Free/CC License", startDate: "2026-12-09"),
                                    photo: LicencePhoto(hash: "hash-DSCF0766.RAF", path: "/old/place.png")), in: library.personas.folder)
        let registry = try registry(library)
        let summary = try await asks(registry, "grant_licence", grant(shoot, ["Hills---North-DSCF0766"]))
        XCTAssertTrue(summary.contains("Updated (1)"), summary)
        do { let problem = await library.confirmArtemisRequest(); XCTAssertNil(problem, problem ?? "") }
        let after = licences(library)
        XCTAssertEqual(after.map(\.id), ["pre"])
        XCTAssertEqual(after.first?.grantedOn?.path, "Stock/Hills---North-DSCF0766.png")
        XCTAssertEqual(after.first?.grantedOn?.sha256, RecordStore.sha256(Data([2])))
        let again = try await ok(registry, "grant_licence", grant(shoot, ["Hills---North-DSCF0766"]))
        XCTAssertEqual(again["items"]?.arrayValue?.first?["action"]?.stringValue, "unchanged")
    }

    // MARK: LNK5

    func testItemsMayBeOriginalsAndResultsNameTheGroupAndTheGrantedOnFile() async throws {
        let library = library()
        let shoot = try north(library)
        _ = try addBuyer(library, "Pexels", .freeSite)
        let registry = try registry(library)
        let summary = try await asks(registry, "grant_licence", grant(shoot, ["DSCF0771", "Hills---North-DSCF0766"]))
        XCTAssertTrue(summary.contains("New (2)") && summary.contains("DSCF0771 from DSCF0771.RAF"), summary)
        do { let problem = await library.confirmArtemisRequest(); XCTAssertNil(problem, problem ?? "") }
        XCTAssertEqual(Set(LicenceFile.read(in: library.personas.folder).photos.keys), ["hash-DSCF0771.RAF", "hash-DSCF0766.RAF"])
        let original = try XCTUnwrap(licences(library).first { $0.grantedOn?.side == GrantedOn.original })
        XCTAssertEqual(original.grantedOn?.path, "DSCF0771.RAF")
        XCTAssertNil(original.grantedOn?.sha256, "an original is never hashed")

        let again = try await ok(registry, "grant_licence", grant(shoot, ["Hills---North-DSCF0766"]))
        let row = try XCTUnwrap(again["items"]?.arrayValue?.first)
        XCTAssertEqual(row["action"]?.stringValue, "unchanged")
        XCTAssertEqual(row["group"]?["state"]?.stringValue, "linked")
        XCTAssertEqual(row["group"]?["files"]?.arrayValue?.compactMap(\.stringValue), ["DSCF0766.RAF", "Stock/Hills---North-DSCF0766.png"])
        XCTAssertEqual(row["granted_on"]?["path"]?.stringValue, "Stock/Hills---North-DSCF0766.png")
        let listed = try await ok(registry, "list_licences", ["photoshoot": .string(ArtemisTools.id(of: shoot))])
        let rows = listed["licences"]?.arrayValue ?? []
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.allSatisfy { $0["linked"] == true && $0["granted_on"]?["photoshoot"]?.stringValue == shoot.record.id })
        XCTAssertEqual(rows.first { $0["photo"]?["original"]?.stringValue == "DSCF0766.RAF" }?["group"]?.arrayValue?.count, 2)
    }

    func testUnlinkedFinalsAreRefusedUnlessAllowedThenKeyedByTheFinal() async throws {
        let library = library()
        let shoot = try north(library)
        _ = try addBuyer(library, "Pexels", .freeSite)
        let registry = try registry(library)
        let first = try await asks(registry, "grant_licence", grant(shoot, ["Hills---North-DSCF0766", "Hills---North-DSCF0777"]))
        XCTAssertTrue(first.contains("Hills---North-DSCF0777: No original"), first)
        _ = await library.confirmArtemisRequest()
        var a = grant(shoot, ["Hills---North-DSCF0777", "Hills---North-DSCF0000"])
        a["allow_unlinked"] = true
        let summary = try await asks(registry, "grant_licence", a)
        XCTAssertTrue(summary.contains("New (2)") && summary.contains("Hills---North-DSCF0777 (Unlinked final, keyed by the final itself)"), summary)
        do { let problem = await library.confirmArtemisRequest(); XCTAssertNil(problem, problem ?? "") }
        let keys = Set(LicenceFile.read(in: library.personas.folder).photos.keys)
        for name in ["Hills---North-DSCF0777.png", "Hills---North-DSCF0000.png"] {
            XCTAssertTrue(keys.contains(LicencePhoto.provisionalPrefix + Library.pathKey(shoot.folder.appending(path: "Stock/\(name)"))), name)
        }
        let listed = try await ok(registry, "list_licences", ["photoshoot": .string(ArtemisTools.id(of: shoot))])
        let unlinked = (listed["licences"]?.arrayValue ?? []).filter { $0["linked"] == false }
        XCTAssertEqual(unlinked.count, 2)
        XCTAssertTrue(unlinked.allSatisfy { $0["granted_on"]?["sha256"]?.stringValue == RecordStore.sha256(Data([2])) })
        var bad = a
        bad["allow_unlinked"] = "yes"
        do { let refusal = await refused(registry, "grant_licence", bad); XCTAssertNotNil(refusal) }
    }

    /// The ensure_buyer fix (2026-12-09): a client named Pexels is found, never shadowed by a new buyer of that name.
    func testAClientOfThatNameIsFoundAndLicencesNameTheClient() async throws {
        let library = library()
        let shoot = try north(library)
        let client = try library.createClient(Client(id: "pexels", name: "Pexels"), persona: "fx-studio", in: root.appending(path: "Clients"))
        let registry = try registry(library)
        let found = try await ok(registry, "ensure_buyer", ["name": "PEXELS", "category": "free-site"])
        XCTAssertEqual(found["kind"]?.stringValue, "client")
        XCTAssertEqual(found["id"]?.stringValue, client.id)
        XCTAssertEqual(found["created"], false)
        XCTAssertFalse(fm.fileExists(atPath: file(library).path), "no buyer added")
        let summary = try await asks(registry, "grant_licence", grant(shoot, ["Hills---North-DSCF0766"], buyer: "pexels"))
        XCTAssertFalse(summary.contains("added first"), summary)
        do { let problem = await library.confirmArtemisRequest(); XCTAssertNil(problem, problem ?? "") }
        XCTAssertEqual(licences(library).map(\.customer), [LicenceCustomer(kind: LicenceCustomer.client, id: client.id)])
        XCTAssertTrue(LicenceFile.read(in: library.personas.folder).buyers.isEmpty)
        let listed = try await ok(registry, "list_licences", ["buyer": "Pexels"])
        XCTAssertEqual(listed["count"], 1)
        // A client is matched before a buyer of the same name.
        _ = try addBuyer(library, "Pexels", .freeSite)
        let again = try await ok(registry, "ensure_buyer", ["name": "Pexels", "category": "free-site"])
        XCTAssertEqual(again["kind"]?.stringValue, "client")
    }

    // MARK: LNK6

    func testAFinalLinkedByHandIsGrantedAsItsOriginalWithoutAllowUnlinked() async throws {
        let library = library()
        let shoot = try north(library)
        _ = try addBuyer(library, "Pexels", .freeSite)
        let composite = LicencePhoto(path: Library.pathKey(shoot.folder.appending(path: "Stock/Hills---North-DSCF0777.png")))
        try LicenceFile.apply(.link(composite, to: LicencePhoto(hash: "hash-DSCF0768.RAF", path: "/x")), in: library.personas.folder)
        let registry = try registry(library)
        let summary = try await asks(registry, "grant_licence", grant(shoot, ["Hills---North-DSCF0777"]))
        XCTAssertTrue(summary.contains("Photo: DSCF0768") && summary.contains("Hills---North-DSCF0777 from DSCF0768.RAF"), summary)
        do { let problem = await library.confirmArtemisRequest(); XCTAssertNil(problem, problem ?? "") }
        let contents = LicenceFile.read(in: library.personas.folder)
        XCTAssertEqual(contents.photos["hash-DSCF0768.RAF"]?.licences.first?.grantedOn?.path, "Stock/Hills---North-DSCF0777.png")
    }

    func testLinkingIsCheckedForExclusivityInMemoryAndInTheWrite() async throws {
        let library = library()
        let shoot = try north(library)
        let agency = try addBuyer(library, "Testagency", .exclusiveAgency)
        let other = try addBuyer(library, "Marketplace", .buyer)
        let composite = LicencePhoto(path: Library.pathKey(shoot.folder.appending(path: "Stock/Hills---North-DSCF0777.png")))
        let original = LicencePhoto(hash: "hash-DSCF0766.RAF", path: "/x")
        try LicenceFile.apply(.save(Licence(customer: LicenceCustomer(kind: LicenceCustomer.buyer, id: agency)), photo: original), in: library.personas.folder)
        try LicenceFile.apply(.save(Licence(customer: LicenceCustomer(kind: LicenceCustomer.buyer, id: other)), photo: composite), in: library.personas.folder)
        await library.reloadLicences()
        let before = try Data(contentsOf: file(library))
        let context = Exclusivity.Photo(licensed: Exclusivity.Licensed(agencies: [LicenceCustomer(kind: LicenceCustomer.buyer, id: agency)]))
        let problem = await library.changeLicences(.link(composite, to: original), exclusivity: context)
        XCTAssertNotNil(problem)
        XCTAssertEqual(try Data(contentsOf: file(library)), before)
    }

    // MARK: ASK-UX-c

    /// A backfill: items as objects with their own date and link, two buyers (one added in the same Do It) and two
    /// licence kinds, all in one question and one Do It; the shared facts once, one photo per line.
    func testABatchAcrossBuyersAndKindsIsOneQuestionAndOneDoIt() async throws {
        let library = library()
        let shoot = try north(library)
        _ = try addBuyer(library, "Pexels", .freeSite)
        let registry = try registry(library)
        let id = ArtemisTools.id(of: shoot)
        let a: [String: JSON] = ["buyer": "Pexels", "kind": "Free/CC License", "items": [
            ["item": "Hills---North-DSCF0766", "photoshoot": .string(id), "published_at": "https://www.pexels.com/photo/10000023/", "date": "2026-11-25"],
            ["item": "Hills---North-DSCF0771", "photoshoot": "Hills - North", "published_at": "https://www.pexels.com/photo/10000024/", "date": "2026-11-25"],
            ["item": "Hills---North-DSCF0768_V1", "photoshoot": .string(id), "buyer": "Marketplace", "kind": "rights-managed",
             "create_buyer_if_missing": "buyer", "date": "2026-11-25"]]]
        let summary = try await asks(registry, "grant_licence", a)
        let question = try XCTUnwrap(library.artemisRequest?.ask)
        XCTAssertEqual(question.title, "Record 3 licences for 2 buyers?")
        XCTAssertEqual(question.facts.map(\.label), ["Date", "Photoshoot"], "only what every photo shares")
        XCTAssertEqual(question.facts.first?.value, "25 Nov 2026")
        XCTAssertEqual(question.sections.map(\.heading), ["Pexels (free site): 2 licences", "Marketplace (buyer, added first): 1 licence"])
        XCTAssertEqual(question.sections[0].facts.map(\.label), ["Licence"])
        XCTAssertEqual(question.sections[0].lines, ["DSCF0766 · pexels.com/photo/10000023", "DSCF0771 · pexels.com/photo/10000024"])
        XCTAssertEqual(question.sections[1].lines, ["DSCF0768"])
        XCTAssertEqual(question.sections[1].facts.map(\.value), ["Rights-managed", "no link yet"])
        XCTAssertTrue(question.details.contains("https://www.pexels.com/photo/10000023/"), "the full link only under Details")
        var shown = question
        shown.details = []
        XCTAssertFalse(shown.plain.contains("hash-"), "hashes only under Details (the Pexels ids are digits, so not the hex check)")
        XCTAssertTrue(summary.contains("Record 3 licences for 2 buyers?"), summary)
        XCTAssertEqual(LicenceFile.read(in: library.personas.folder).buyers.count, 1, "nothing written before Do It")

        do { let problem = await library.confirmArtemisRequest(); XCTAssertNil(problem, problem ?? "") }
        let contents = LicenceFile.read(in: library.personas.folder)
        XCTAssertEqual(contents.buyers.map(\.name).sorted(), ["Marketplace", "Pexels"], "the new buyer added once")
        XCTAssertEqual(contents.photos["hash-DSCF0766.RAF"]?.licences.first?.published.map(\.url), ["https://www.pexels.com/photo/10000023/"])
        XCTAssertEqual(contents.photos["hash-DSCF0771.RAF"]?.licences.first?.startDate, "2026-11-25")
        XCTAssertEqual(contents.photos["hash-DSCF0768.RAF"]?.licences.first?.type, "Rights-managed")
        XCTAssertEqual(licences(library).count, 3)

        // Asked again, nothing changes: answered at once, one answer per group.
        var again = a
        again["items"] = .array((a["items"]?.arrayValue ?? []).map { item in
            guard var object = item.objectValue else { return item }
            object.removeValue(forKey: "create_buyer_if_missing")
            return .object(object)
        })
        let answer = try await ok(registry, "grant_licence", again)
        XCTAssertEqual(answer["written"], false)
        XCTAssertEqual(answer["groups"]?.arrayValue?.count, 3)
        XCTAssertTrue((answer["groups"]?.arrayValue ?? []).allSatisfy { $0["items"]?.arrayValue?.first?["action"]?.stringValue == "unchanged" })
    }

    func testTheSamePhotoTwiceForTheSameBuyerAndKindIsLeftOutTheSecondTime() async throws {
        let library = library()
        let shoot = try north(library)
        _ = try addBuyer(library, "Pexels", .freeSite)
        let registry = try registry(library)
        var a = grant(shoot, [])
        a["items"] = ["Hills---North-DSCF0766", ["item": "DSCF0766", "date": "2026-11-01"], "Hills---North-DSCF0771"]
        let summary = try await asks(registry, "grant_licence", a)
        XCTAssertTrue(summary.contains("Record 2 Pexels licences?"), summary)
        XCTAssertTrue(summary.contains("DSCF0766: The same photo, buyer and licence as Hills---North-DSCF0766, earlier in this batch."), summary)
        do { let problem = await library.confirmArtemisRequest(); XCTAssertNil(problem, problem ?? "") }
        XCTAssertEqual(licences(library).map(\.startDate), ["2026-12-09", "2026-12-09"])
    }

    func testBatchItemRefusals() async throws {
        let library = library()
        let shoot = try north(library)
        _ = try addBuyer(library, "Pexels", .freeSite)
        let registry = try registry(library)
        var a = grant(shoot, [])
        a["items"] = [["item": "Hills---North-DSCF0766", "colour": "red"]]
        do { let refusal = await refused(registry, "grant_licence", a); XCTAssertNotNil(refusal) }
        a["items"] = [["photoshoot": "Hills - North"]]
        do { let refusal = await refused(registry, "grant_licence", a); XCTAssertNotNil(refusal) }
        a["items"] = [["item": "Hills---North-DSCF0766", "date": "25 Nov"]]
        do { let refusal = await refused(registry, "grant_licence", a); XCTAssertTrue(refusal?.contains("Hills---North-DSCF0766") == true, refusal ?? "") }
        var noShoot = a
        noShoot.removeValue(forKey: "photoshoot")
        noShoot["items"] = ["Hills---North-DSCF0766"]
        do { let refusal = await refused(registry, "grant_licence", noShoot); XCTAssertTrue(refusal?.contains("photoshoot") == true, refusal ?? "") }
        XCTAssertNil(library.artemisRequest)
    }

    func testRefusals() async throws {
        let library = library()
        let shoot = try north(library)
        _ = try addBuyer(library, "Pexels", .freeSite)
        let registry = try registry(library)
        var bad = grant(shoot, ["Hills---North-DSCF0766"])
        bad["date"] = "09/12/2026"
        do { let refusal = await refused(registry, "grant_licence", bad); XCTAssertNotNil(refusal) }
        do { let refusal = await refused(registry, "grant_licence", grant(shoot, [])); XCTAssertNotNil(refusal) }
        var other = grant(shoot, ["Hills---North-DSCF0766"])
        other["photoshoot"] = "No Such Shoot"
        do { let refusal = await refused(registry, "grant_licence", other); XCTAssertNotNil(refusal) }
        do { let refusal = await refused(registry, "ensure_buyer", ["name": "X", "category": "client"]); XCTAssertNotNil(refusal) }
        do { let refusal = await refused(registry, "list_licences", [:]); XCTAssertNotNil(refusal) }
    }

    // MARK: MULTI-c delta review: licence rows of one Do It (n) run one after another

    /// [ensure_buyer Pexels, grant to Pexels with create_buyer_if_missing]: one buyer, not two.
    func testEnsureBuyerThenAGrantToItInOneDoItAddOneBuyer() async throws {
        let library = library()
        let shoot = try north(library)
        let registry = try registry(library)
        _ = try await asks(registry, "ensure_buyer", ["name": "Pexels", "category": "free-site"])
        var a = grant(shoot, ["Hills---North-DSCF0766"], buyer: "Pexels")
        a["create_buyer_if_missing"] = "free-site"
        _ = try await asks(registry, "grant_licence", a)
        let ids = library.artemisWaiting.map(\.id)
        XCTAssertEqual(ids.count, 2)
        let problems = await library.approveArtemisRequests(ids)
        XCTAssertEqual(problems, [])
        XCTAssertEqual(LicenceFile.read(in: library.personas.folder).buyers.map(\.name), ["Pexels"])
        XCTAssertEqual(licences(library).count, 1)
    }

    /// Two grants to the same new buyer: the second is worked out after the first added it, so one buyer.
    func testTwoGrantsToOneNewBuyerInOneDoItAddOneBuyer() async throws {
        let library = library()
        let shoot = try north(library)
        let registry = try registry(library)
        for item in ["Hills---North-DSCF0766", "Hills---North-DSCF0771"] {
            var a = grant(shoot, [item], buyer: "Pexels")
            a["create_buyer_if_missing"] = "free-site"
            _ = try await asks(registry, "grant_licence", a)
        }
        let ids = library.artemisWaiting.map(\.id)
        XCTAssertEqual(ids.count, 2)
        let problems = await library.approveArtemisRequests(ids)
        XCTAssertEqual(problems, [])
        XCTAssertEqual(LicenceFile.read(in: library.personas.folder).buyers.map(\.name), ["Pexels"])
        XCTAssertEqual(licences(library).count, 2)
    }
}
