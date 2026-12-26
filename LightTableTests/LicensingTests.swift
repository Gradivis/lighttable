//
//  LicensingTests.swift
//  LightTableTests
//
//  LIC1a: the central licences.json beside personas.json. Temporary folders only.
//

import XCTest

final class LicensingTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/compat", directoryHint: .isDirectory)
    private let sha = "9f2c4e1a0b7d3c5e8f6a1b2c3d4e5f60718293a4b5c6d7e8f9a0b1c2d3e4f5a6"
    private let client = LicenceCustomer(kind: LicenceCustomer.client, id: "acme-studio")

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableLicensingTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private var file: URL { LicenceFile.url(in: root) }

    private func json() throws -> [String: Any] { try XCTUnwrap(JSONFile.read(file)) }

    private func write(_ object: [String: Any]) throws {
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]).write(to: file)
    }

    private func photo(_ name: String, hash: String? = nil) -> LicencePhoto {
        LicencePhoto(hash: hash, path: "/Shoots/Rooftops/Finals/\(name)")
    }

    // MARK: Round trip

    func testAMissingFileReadsAsNoLicencesAndTheFirstSaveWritesOnlyItsOwnKeys() throws {
        XCTAssertEqual(LicenceFile.read(in: root), LicenceFile.Contents())
        var licence = Licence(customer: client)
        licence.type = "Commercial"
        licence.startDate = "2026-12-01"
        licence.endDate = "2027-11-30"
        licence.territory = "Europe"
        licence.exclusivity = Licence.exclusive
        licence.fee = "450 EUR"
        licence.invoice = "INV-1"
        licence.paidStatus = "paid"
        licence.paidDate = "2026-12-03"
        licence.published = [Licence.Published(channel: "Instagram", url: "https://example.com/1", date: "2026-12-04")]
        licence.release = "documents/release.pdf"
        licence.note = "Web only"
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(try LicenceFile.apply(.save(licence, photo: photo("IMG_1.jpg", hash: sha)), in: root, now: now))

        let read = LicenceFile.read(in: root)
        XCTAssertTrue(read.writable)
        XCTAssertNil(read.problem)
        let back = try XCTUnwrap(read.photos[sha]?.licences.first)
        var expected = licence
        expected.created = now
        XCTAssertEqual(back, expected)
        XCTAssertEqual(read.photos[sha]?.paths, ["/Shoots/Rooftops/Finals/IMG_1.jpg"])
        let top = try json()
        XCTAssertEqual(Set(top.keys), ["version", "photos"])
        XCTAssertEqual(top["version"] as? Int, 1)
        XCTAssertFalse(fm.fileExists(atPath: JSONFile.backupURL(file, version: 1).path), "a new file is not a migration")
    }

    func testEmptyFieldsAreNotWrittenAndAnEditStampsUpdatedOnlyWhenSomethingChanged() throws {
        let licence = Licence(customer: client)
        let at = photo("IMG_1.jpg", hash: sha)
        try LicenceFile.apply(.save(licence, photo: at), in: root, now: Date(timeIntervalSince1970: 1_800_000_000))
        let entry = try XCTUnwrap(((try json()["photos"] as? [String: Any])?[sha] as? [String: Any])?["licences"] as? [[String: Any]]).first!
        XCTAssertEqual(Set(entry.keys), ["id", "customer", "created"])

        let saved = try XCTUnwrap(LicenceFile.read(in: root).photos[sha]?.licences.first)
        try LicenceFile.apply(.save(saved, photo: at), in: root, now: Date(timeIntervalSince1970: 1_900_000_000))
        XCTAssertNil(LicenceFile.read(in: root).photos[sha]?.licences.first?.updated, "saved unchanged: not updated")
        var edited = saved
        edited.type = "Editorial"
        try LicenceFile.apply(.save(edited, photo: at), in: root, now: Date(timeIntervalSince1970: 1_900_000_000))
        let after = try XCTUnwrap(LicenceFile.read(in: root).photos[sha]?.licences.first)
        XCTAssertEqual(after.type, "Editorial")
        XCTAssertEqual(after.updated, Date(timeIntervalSince1970: 1_900_000_000))
        XCTAssertEqual(after.created, Date(timeIntervalSince1970: 1_800_000_000))
    }

    func testAPhotoHoldsSeveralLicencesForSeveralCustomers() throws {
        let buyer = LicenceFile.Buyer(name: "Shop buyer", source: "Shop")
        try LicenceFile.apply(.saveBuyer(buyer), in: root)
        let at = photo("IMG_1.jpg", hash: sha)
        var first = Licence(customer: client)
        first.type = "Commercial"
        var second = Licence(customer: client)
        second.type = "Print"
        var third = Licence(customer: LicenceCustomer(kind: LicenceCustomer.buyer, id: buyer.id))
        third.type = "Print"
        for licence in [first, second, third] { try LicenceFile.apply(.save(licence, photo: at), in: root) }
        try LicenceFile.apply(.save(Licence(customer: client), photo: photo("IMG_2.jpg", hash: "other")), in: root)

        let read = LicenceFile.read(in: root)
        let list = read.licences(for: at)
        XCTAssertEqual(list.map(\.id), [first.id, second.id, third.id])
        XCTAssertEqual(Set(list.map(\.customer)).count, 2)
        XCTAssertEqual(read.licences(for: photo("IMG_2.jpg", hash: "other")).count, 1)
        XCTAssertEqual(LicenceWords.customerName(third.customer, clients: [], buyers: read.buyers), "Shop buyer")
        XCTAssertEqual(LicenceWords.customerName(client, clients: [Client(id: "acme-studio", name: "Acme Studio")], buyers: []), "Acme Studio")

        try LicenceFile.apply(.remove(licenceID: second.id, photo: at), in: root)
        XCTAssertEqual(LicenceFile.read(in: root).licences(for: at).map(\.id), [first.id, third.id])
        XCTAssertFalse(try LicenceFile.apply(.remove(licenceID: "no-such-licence", photo: at), in: root), "nothing to remove writes nothing")
    }

    // MARK: Unknown keys, newer, corrupt

    func testKeysThisVersionDoesNotKnowSurviveAnEditAtEveryLevel() throws {
        let id = "l-1"
        try write(["version": 1, "later": ["top": true],
                   "buyers": ["b-1": ["name": "Buyer", "loyalty": 3]],
                   "photos": [sha: ["paths": ["/Shoots/Rooftops/Finals/IMG_1.jpg"], "stars": 5,
                                     "licences": [["id": id, "customer": ["kind": "client", "id": "acme-studio", "tier": "gold"],
                                                   "paid": ["status": "unpaid", "method": "transfer"], "release": ["link": "r", "signed": true],
                                                   "publishedWhere": [["channel": "Site", "views": 10], ["id": "p", "channel": "IG", "reach": 4]],
                                                   "royalties": ["rate": 0.1], "created": "2026-12-01T09:00:00Z"],
                                                  ["id": "l-2", "customer": ["kind": "client", "id": "x"], "future": 1]]]]])
        var licence = try XCTUnwrap(LicenceFile.read(in: root).photos[sha]?.licences.first { $0.id == id })
        licence.type = "Commercial"
        licence.paidStatus = "paid"
        licence.published[0].url = "https://example.com"
        try LicenceFile.apply(.save(licence, photo: photo("IMG_1.jpg", hash: sha)), in: root)

        let top = try json()
        XCTAssertEqual((top["later"] as? [String: Any])?["top"] as? Bool, true)
        XCTAssertEqual(((top["buyers"] as? [String: Any])?["b-1"] as? [String: Any])?["loyalty"] as? Int, 3)
        let record = try XCTUnwrap((top["photos"] as? [String: Any])?[sha] as? [String: Any])
        XCTAssertEqual(record["stars"] as? Int, 5)
        let licences = try XCTUnwrap(record["licences"] as? [[String: Any]])
        XCTAssertEqual(licences[1]["future"] as? Int, 1, "the other licence untouched")
        let l = licences[0]
        XCTAssertEqual((l["customer"] as? [String: Any])?["tier"] as? String, "gold")
        XCTAssertEqual((l["paid"] as? [String: Any])?["method"] as? String, "transfer")
        XCTAssertEqual((l["paid"] as? [String: Any])?["status"] as? String, "paid")
        XCTAssertEqual((l["release"] as? [String: Any])?["signed"] as? Bool, true)
        XCTAssertEqual(((l["royalties"] as? [String: Any])?["rate"] as? Double), 0.1)
        let places = try XCTUnwrap(l["publishedWhere"] as? [[String: Any]])
        XCTAssertEqual(places[0]["views"] as? Int, 10)
        XCTAssertEqual(places[0]["url"] as? String, "https://example.com")
        XCTAssertNil(places[0]["id"], "an entry read without an id is written back without one")
        XCTAssertEqual(places[1]["reach"] as? Int, 4)
        XCTAssertEqual(l["created"] as? String, "2026-12-01T09:00:00Z")
    }

    func testANewerFileIsShownAndNeverWritten() throws {
        try fm.copyItem(at: fixtures.appending(path: "newer/licences.json"), to: file)
        let before = try Data(contentsOf: file)
        let read = LicenceFile.read(in: root)
        XCTAssertFalse(read.writable)
        XCTAssertEqual(read.problem, LicenceWords.newer)
        XCTAssertEqual(read.licences(for: photo("IMG_1.jpg", hash: sha)).map(\.type), ["Stock"], "what it can read is shown")
        XCTAssertThrowsError(try LicenceFile.apply(.save(Licence(customer: client), photo: photo("IMG_1.jpg", hash: sha)), in: root))
        XCTAssertThrowsError(try LicenceFile.apply(.saveBuyer(LicenceFile.Buyer(name: "B")), in: root))
        XCTAssertFalse(read.seenChanges(photo("IMG_9.jpg", hash: sha)), "a read-only file notes no path")
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), [LicenceFile.fileName])
    }

    func testAnUnreadableFileIsNeverOverwritten() throws {
        try Data("{ not json".utf8).write(to: file)
        let before = try Data(contentsOf: file)
        let read = LicenceFile.read(in: root)
        XCTAssertFalse(read.writable)
        XCTAssertEqual(read.problem, LicenceWords.unreadable)
        XCTAssertThrowsError(try LicenceFile.apply(.save(Licence(customer: client), photo: photo("IMG_1.jpg", hash: sha)), in: root))
        XCTAssertEqual(try Data(contentsOf: file), before)

        try write(["version": 1, "photos": ["a list?"]])
        let other = try Data(contentsOf: file)
        XCTAssertFalse(LicenceFile.read(in: root).writable)
        XCTAssertThrowsError(try LicenceFile.apply(.save(Licence(customer: client), photo: photo("IMG_1.jpg", hash: sha)), in: root))
        XCTAssertEqual(try Data(contentsOf: file), other, "another tool's photos are never replaced")
    }

    // MARK: Identity

    func testAHashKeyedRecordSurvivesTheFileBeingRenamed() throws {
        var licence = Licence(customer: client)
        licence.type = "Commercial"
        try LicenceFile.apply(.save(licence, photo: photo("IMG_1.jpg", hash: sha)), in: root)
        let renamed = photo("rooftop-01.jpg", hash: sha)
        var read = LicenceFile.read(in: root)
        XCTAssertEqual(read.licences(for: renamed).map(\.id), [licence.id])
        XCTAssertTrue(read.seenChanges(renamed))
        try LicenceFile.apply(.seen(renamed), in: root)
        read = LicenceFile.read(in: root)
        XCTAssertEqual(read.photos[sha]?.paths, ["/Shoots/Rooftops/Finals/rooftop-01.jpg", "/Shoots/Rooftops/Finals/IMG_1.jpg"])
        XCTAssertFalse(read.seenChanges(renamed))
        let before = try Data(contentsOf: file)
        XCTAssertFalse(try LicenceFile.apply(.seen(renamed), in: root), "seen again: nothing written")
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testAProvisionalRecordMovesUnderTheHashOnceItIsKnown() throws {
        let provisional = photo("IMG_1.jpg")
        let early = Licence(customer: client)
        try LicenceFile.apply(.save(early, photo: provisional), in: root)
        XCTAssertNotNil(LicenceFile.read(in: root).photos["path:/Shoots/Rooftops/Finals/IMG_1.jpg"])

        // Shown under its hash before the move is written, then moved.
        let known = photo("IMG_1.jpg", hash: sha)
        var read = LicenceFile.read(in: root)
        XCTAssertEqual(read.licences(for: known).map(\.id), [early.id])
        XCTAssertTrue(read.seenChanges(known))
        try LicenceFile.apply(.seen(known), in: root)
        read = LicenceFile.read(in: root)
        XCTAssertNil(read.photos[known.provisionalKey])
        XCTAssertEqual(read.photos[sha]?.licences.map(\.id), [early.id])
        XCTAssertEqual(read.photos[sha]?.paths, [known.path])

        // A save under the hash also moves one, without doubling a licence both already hold.
        try LicenceFile.apply(.save(early, photo: provisional), in: root)
        let later = Licence(customer: client)
        try LicenceFile.apply(.save(later, photo: known), in: root)
        read = LicenceFile.read(in: root)
        XCTAssertNil(read.photos[known.provisionalKey])
        XCTAssertEqual(read.photos[sha]?.licences.map(\.id), [early.id, later.id])
    }

    func testTheHashComesFromOriginalsJsonAndIsNeverMadeHere() throws {
        let shoot = root.appending(path: "Rooftops", directoryHint: .isDirectory)
        let workingCopy = shoot.appending(path: "Originals", directoryHint: .isDirectory)
        try fm.createDirectory(at: workingCopy, withIntermediateDirectories: true)
        let raw = workingCopy.appending(path: "2026-06-25/IMG_0001.CR2")
        try JSONSerialization.data(withJSONObject: ["version": 1, "originals": ["2026-06-25/IMG_0001.CR2": ["sha256": sha, "size": 1]]])
            .write(to: shoot.appending(path: OriginalsIndex.fileName))
        // The files are there (as they are when shown), with bytes whose hash is not the recorded one.
        try fm.createDirectory(at: raw.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("raw".utf8).write(to: raw)
        let final = shoot.appending(path: "Finals/IMG_0001.jpg")
        try fm.createDirectory(at: final.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("final".utf8).write(to: final)

        let fromFinal = LicencePhoto.identify(final, original: raw, workingCopy: workingCopy, shootFolder: shoot)
        XCTAssertEqual(fromFinal.hash, sha)
        XCTAssertEqual(fromFinal.path, Library.pathKey(final))
        XCTAssertEqual(LicencePhoto.identify(raw, original: raw, workingCopy: workingCopy, shootFolder: shoot).hash, sha)
        let unmatched = LicencePhoto.identify(final, original: nil, workingCopy: workingCopy, shootFolder: shoot)
        XCTAssertNil(unmatched.hash)
        XCTAssertEqual(unmatched.key, "path:" + Library.pathKey(final))
        let unrecorded = workingCopy.appending(path: "2026-06-25/IMG_0002.CR2")
        XCTAssertNil(LicencePhoto.identify(final, original: unrecorded, workingCopy: workingCopy, shootFolder: shoot).hash)
    }

    // MARK: Buyers

    func testABuyerIsAddedAndRemovedButNeverWhileALicenceNamesIt() throws {
        var buyer = LicenceFile.Buyer(name: "Shop buyer", email: "b@example.com", source: "Shop")
        try LicenceFile.apply(.saveBuyer(buyer), in: root)
        var read = LicenceFile.read(in: root)
        XCTAssertEqual(read.buyers.map(\.name), ["Shop buyer"])
        XCTAssertEqual(read.buyer(buyer.id)?.source, "Shop")
        buyer.notes = "Two prints"
        try LicenceFile.apply(.saveBuyer(buyer), in: root)
        XCTAssertEqual(LicenceFile.read(in: root).buyer(buyer.id)?.notes, "Two prints")

        let licence = Licence(customer: LicenceCustomer(kind: LicenceCustomer.buyer, id: buyer.id))
        try LicenceFile.apply(.save(licence, photo: photo("IMG_1.jpg", hash: sha)), in: root)
        XCTAssertEqual(LicenceFile.read(in: root).uses(ofBuyer: buyer.id), 1)
        XCTAssertThrowsError(try LicenceFile.apply(.removeBuyer(id: buyer.id), in: root)) { XCTAssertTrue($0 is LicenceFile.BuyerInUse) }
        XCTAssertNotNil(LicenceFile.read(in: root).buyer(buyer.id))

        try LicenceFile.apply(.remove(licenceID: licence.id, photo: photo("IMG_1.jpg", hash: sha)), in: root)
        try LicenceFile.apply(.removeBuyer(id: buyer.id), in: root)
        read = LicenceFile.read(in: root)
        XCTAssertTrue(read.buyers.isEmpty)
        XCTAssertNil(read.photos[sha], "a record left with nothing but its paths goes")
    }

    // MARK: Compatibility

    func testAFileWithoutAVersionIsKeptAsVersionOneBeforeItsFirstWrite() throws {
        try write(["photos": [sha: ["licences": [["id": "l-1", "customer": ["kind": "client", "id": "acme-studio"]]]]]])
        let before = try Data(contentsOf: file)
        XCTAssertEqual(LicenceFile.read(in: root).licences(for: photo("IMG_1.jpg", hash: sha)).map(\.id), ["l-1"])
        try LicenceFile.apply(.save(Licence(customer: client), photo: photo("IMG_1.jpg", hash: sha)), in: root)
        XCTAssertEqual(try Data(contentsOf: JSONFile.backupURL(file, version: 1)), before)
        XCTAssertEqual(try json()["version"] as? Int, 1)
        XCTAssertEqual(LicenceFile.read(in: root).photos[sha]?.licences.count, 2)
    }

    func testTheAlpha121FixtureReadsWithItsMeaning() throws {
        try fm.copyItem(at: fixtures.appending(path: "alpha121/licences.json"), to: file)
        let read = LicenceFile.read(in: root)
        XCTAssertTrue(read.writable)
        let rooftop = LicencePhoto(hash: sha, path: "/Users/someone/Photography/Finals/Rooftops/Finals/IMG_0001.jpg")
        let list = read.licences(for: rooftop)
        XCTAssertEqual(list.map(\.type), ["Commercial", "Print"])
        XCTAssertTrue(list[0].isPaid)
        XCTAssertEqual(list[0].published.map(\.channel), ["Instagram", "Their website"])
        XCTAssertEqual(list[0].published[1].id, "index:1")
        XCTAssertFalse(list[1].isPaid)
        XCTAssertEqual(read.buyers.first?.source, "Shop")
        XCTAssertEqual(read.licences(for: LicencePhoto(path: "/Users/someone/Photography/Finals/Rooftops/Finals/collage.jpg")).map(\.type), ["Editorial"])
        XCTAssertFalse(read.seenChanges(rooftop), "its first path is already this one")
    }
}
