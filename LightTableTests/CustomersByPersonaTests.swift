//
//  CustomersByPersonaTests.swift
//  LightTableTests
//
//  207-C: customers from every persona by default, and a customer reassigned to another persona. Temporary folders only.
//

import XCTest

final class CustomersByPersonaTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTable207C-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private var settings: URL { root.appending(path: "Settings", directoryHint: .isDirectory) }

    private func writeLicences(_ object: [String: Any]) throws {
        try fm.createDirectory(at: settings, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]).write(to: LicenceFile.url(in: settings))
    }

    private func raw() -> [String: Any] { JSONFile.read(LicenceFile.url(in: settings)) ?? [:] }
    private func rawBuyer(_ id: String) -> [String: Any]? { (raw()["buyers"] as? [String: Any])?[id] as? [String: Any] }

    private func entry(_ kind: String, _ id: String, _ name: String) -> CustomerEntry {
        CustomerEntry(customer: LicenceCustomer(kind: kind, id: id), name: name, category: kind == LicenceCustomer.client ? .client : .buyer)
    }

    // MARK: Persona filter and reassignment

    func testAnAllPersonasFilterListsEveryCustomerOnceAndAnExplicitOneNarrows() {
        let il = PersonaScope.persona("il"), dinidh = PersonaScope.persona("dinidh")
        let list = CustomerListing.merge([(il, [entry("client", "sona", "Sona")]), (dinidh, [entry("buyer", "buyer-a", "Agencia"), entry("buyer", "buyer-b", "Testagency")])]) {
            $0.id == "buyer-b" ? dinidh : nil
        }
        XCTAssertEqual(CustomerListing.filter(list, persona: nil, category: nil, search: "").count, 3)
        XCTAssertEqual(Set(CustomerListing.filter(list, persona: il, category: nil, search: "").map(\.id.id)), ["sona", "buyer-a"],
                       "a reassigned buyer leaves the other persona, one with none stays under every persona")
        XCTAssertEqual(Set(CustomerListing.filter(list, persona: dinidh, category: nil, search: "").map(\.id.id)), ["buyer-a", "buyer-b"])
    }

    func testReassigningABuyerKeepsEveryOtherKeyAndNoPersonaTakesTheKeyOff() throws {
        try writeLicences(["version": 1, "future": ["a": 1], "buyers": [
            "b1": ["name": "One", "laterKey": ["x": 1], "siteProfiles": [["gallery": "LICENSING", "profile": "demo", "later": "kept"]]] as [String: Any],
            "b2": ["name": "Two", "persona": "il", "odd": true] as [String: Any],
        ]])
        var buyer = try XCTUnwrap(LicenceFile.read(in: settings).buyer("b1"))
        XCTAssertNil(buyer.persona)
        buyer.persona = "dinidh"
        XCTAssertTrue(try LicenceFile.apply(.saveBuyer(buyer), in: settings))

        XCTAssertEqual(LicenceFile.read(in: settings).buyer("b1")?.persona, "dinidh")
        let one = try XCTUnwrap(rawBuyer("b1"))
        XCTAssertEqual(one["persona"] as? String, "dinidh")
        XCTAssertEqual((one["laterKey"] as? [String: Any])?["x"] as? Int, 1)
        XCTAssertEqual(((one["siteProfiles"] as? [[String: Any]])?.first)?["later"] as? String, "kept")
        XCTAssertNotNil(raw()["future"], "a root key written by another tool survives")
        XCTAssertEqual(rawBuyer("b2")?["persona"] as? String, "il", "another customer is not touched")

        buyer.persona = nil
        XCTAssertTrue(try LicenceFile.apply(.saveBuyer(buyer), in: settings))
        XCTAssertNil(rawBuyer("b1")?["persona"])
        XCTAssertNotNil(rawBuyer("b1")?["laterKey"])
    }

    // MARK: 209-P: moving a client's folder to another persona

    func testMovingAClientFolderMovesItWholeAndNeverTouchesWhatIsInside() throws {
        let il = root.appending(path: "IL Clients"), dinidh = root.appending(path: "Dinidh Clients")
        let folder = il.appending(path: "Anna", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder.appending(path: "Docs"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dinidh, withIntermediateDirectories: true)
        try Data("{\"name\":\"Anna\",\"unknown\":1}".utf8).write(to: folder.appending(path: "client.json"))
        try Data("contract".utf8).write(to: folder.appending(path: "Docs/contract.pdf"))
        let before = try Data(contentsOf: folder.appending(path: "client.json"))

        let plan = ClientMove.plan(folder: folder, into: dinidh)
        let move = try XCTUnwrap(plan.move)
        XCTAssertNil(plan.refusal)
        XCTAssertEqual(move.from, folder)
        XCTAssertEqual(move.to.lastPathComponent, "Anna")
        XCTAssertTrue(move.question.contains(folder.path) && move.question.contains(move.to.path), "the sheet names the exact move")
        XCTAssertTrue(fm.fileExists(atPath: folder.path), "planning moves nothing")

        XCTAssertNil(move.perform())
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
        XCTAssertEqual(try Data(contentsOf: move.to.appending(path: "client.json")), before, "client.json untouched, unknown keys included")
        XCTAssertEqual(try String(contentsOf: move.to.appending(path: "Docs/contract.pdf"), encoding: .utf8), "contract")
    }

    func testMovingIsRefusedForATakenNameAWrongFolderOrNoClientsFolderAndNothingIsOverwritten() throws {
        let il = root.appending(path: "IL Clients"), dinidh = root.appending(path: "Dinidh Clients")
        let folder = il.appending(path: "Anna", directoryHint: .isDirectory), taken = dinidh.appending(path: "Anna", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.createDirectory(at: taken, withIntermediateDirectories: true)
        try Data("theirs".utf8).write(to: taken.appending(path: "keep.txt"))

        let clash = ClientMove.plan(folder: folder, into: dinidh)
        XCTAssertNil(clash.move)
        XCTAssertTrue(try XCTUnwrap(clash.refusal).contains("already has a folder called \"Anna\""))
        XCTAssertNotNil(ClientMove.plan(folder: folder, into: nil).refusal)
        XCTAssertNotNil(ClientMove.plan(folder: folder, into: il).refusal, "already in that Clients folder")
        XCTAssertNotNil(ClientMove.plan(folder: il.appending(path: "Nobody"), into: dinidh).refusal)
        XCTAssertNotNil(ClientMove.plan(folder: folder, into: root.appending(path: "Missing")).refusal)

        let forced = ClientMove(from: folder, to: taken)
        XCTAssertNotNil(forced.perform(), "a name taken after planning still fails")
        XCTAssertEqual(try String(contentsOf: taken.appending(path: "keep.txt"), encoding: .utf8), "theirs")
        XCTAssertTrue(fm.fileExists(atPath: folder.path))
    }
}
