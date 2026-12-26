//
//  EditionsEDN1aTests.swift
//  LightTableTests
//
//  EDN1a: the edition register, editions.json beside licences.json. One edition of 7 public
//  prints plus AP 1 to 3 per image (by the original's hash), shared by every channel and version; numbers go to the next
//  free one across all channels; a returned print keeps its number on its record and that number goes back on sale; a
//  photo without Limited edition ticked records nothing. Temporary folders only; the real settings are never opened.
//

import XCTest

final class EditionsEDN1aTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/compat", directoryHint: .isDirectory)
    private let sha = "9f2c4e1a0b7d3c5e8f6a1b2c3d4e5f60718293a4b5c6d7e8f9a0b1c2d3e4f5a6"
    private let buyer = LicenceCustomer(kind: LicenceCustomer.buyer, id: "b-1")
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableEditionsTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private var file: URL { EditionFile.url(in: root) }

    private func json() throws -> [String: Any] { try XCTUnwrap(JSONFile.read(file)) }

    private func write(_ object: [String: Any]) throws {
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]).write(to: file)
    }

    private func photo(_ name: String, shoot: String = "Rooftops", hash: String? = nil) -> LicencePhoto {
        LicencePhoto(hash: hash, path: "/Shoots/\(shoot)/Finals/\(name)")
    }

    private var image: LicencePhoto { photo("IMG_1.jpg", hash: sha) }

    private func sale(_ channel: String, number: Int? = nil, kind: String = EditionPrint.publicKind, state: String = EditionPrint.sold) -> EditionPrint {
        var print = EditionPrint(kind: kind, number: number, state: state)
        print.channel = channel
        return print
    }

    @discardableResult
    private func record(_ print: EditionPrint, _ photo: LicencePhoto? = nil, limited: Bool = true) throws -> Bool {
        try EditionFile.apply(.record(print, photo: photo ?? image, limited: limited), in: root, now: now)
    }

    private func refused(_ change: EditionFile.Change, _ reason: String, file: StaticString = #filePath, line: UInt = #line) {
        let before = try? Data(contentsOf: self.file)
        XCTAssertThrowsError(try EditionFile.apply(change, in: root, now: now), file: file, line: line) { error in
            XCTAssertEqual((error as? WebshopRefused)?.reason, reason, file: file, line: line)
        }
        XCTAssertEqual(try? Data(contentsOf: self.file), before, "nothing written", file: file, line: line)
    }

    private func prints(_ photo: LicencePhoto? = nil) -> [EditionPrint] { EditionFile.read(in: root).prints(for: photo ?? image) }

    // MARK: Round trip

    func testAMissingFileReadsAsNoEditionsAndTheFirstSaleWritesOnlyItsOwnKeys() throws {
        XCTAssertEqual(EditionFile.read(in: root), EditionFile.Contents())
        var print = sale("marketplace")
        print.date = "2026-12-10"
        print.customer = buyer
        print.price = "650 EUR"
        print.order = "MK-1001"
        print.printSize = "47 x 71 cm"
        print.note = "Signed COA sent"
        XCTAssertTrue(try record(print))

        let read = EditionFile.read(in: root)
        XCTAssertTrue(read.writable)
        XCTAssertNil(read.problem)
        var expected = print
        expected.number = 1
        expected.created = now
        XCTAssertEqual(read.editions[sha]?.prints, [expected], "numbered with the next free number")
        XCTAssertEqual(read.editions[sha]?.paths, [image.path])
        let top = try json()
        XCTAssertEqual(Set(top.keys), ["version", "editions"])
        XCTAssertEqual(top["version"] as? Int, 1)
        let written = try XCTUnwrap(((top["editions"] as? [String: Any])?[sha] as? [String: Any])?["prints"] as? [[String: Any]]).first
        XCTAssertEqual(Set(try XCTUnwrap(written).keys),
                       ["id", "kind", "number", "state", "channel", "date", "customer", "price", "order", "printSize", "note", "created"],
                       "no version or updated written for version 1")
        XCTAssertFalse(fm.fileExists(atPath: JSONFile.backupURL(file, version: 1).path), "a new file is not a migration")
    }

    func testTheFixtureReadsWithItsMeaningAndKeepsUnknownKeysAtEveryLevel() throws {
        try fm.copyItem(at: fixtures.appending(path: "alpha-edn1a/editions.json"), to: file)
        var object = try json()
        var editions = try XCTUnwrap(object["editions"] as? [String: Any])
        let hash = "7d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0f1a2b3c4d5e6f7a8b9c0d1e"
        var edition = try XCTUnwrap(editions[hash] as? [String: Any])
        var list = try XCTUnwrap(edition["prints"] as? [[String: Any]])
        list[0]["frame"] = ["moulding": "oak"]
        var customer = try XCTUnwrap(list[0]["customer"] as? [String: Any])
        customer["since"] = "2025"
        list[0]["customer"] = customer
        var version = try XCTUnwrap(list[1]["version"] as? [String: Any])
        version["engine"] = "0.22"
        list[1]["version"] = version
        edition["prints"] = list
        edition["title"] = "Rooftops at dusk"
        editions[hash] = edition
        object["editions"] = editions
        object["registerNote"] = "kept"
        try write(object)

        let known = LicencePhoto(hash: hash, path: "/Users/someone/Photoshoots/Rooftops/Finals/5DM03933.jpg")
        let read = EditionFile.read(in: root)
        XCTAssertTrue(read.writable)
        let shown = read.prints(for: known)
        XCTAssertEqual(shown.map { EditionRules.label($0) }, ["1/7", "2/7", "AP 1"])
        XCTAssertEqual(shown.map(\.state), ["sold", "returned", "held"])
        XCTAssertEqual(shown[0].customer, buyer)
        XCTAssertEqual(shown[0].order, "MK-1001")
        XCTAssertEqual(shown[1].versionName, "Agencia")
        XCTAssertEqual(EditionRules.nextFree(EditionPrint.publicKind, in: shown), 2, "the returned 2 is back on sale")
        XCTAssertEqual(read.prints(for: LicencePhoto(path: "/Users/someone/Photoshoots/Neon/Finals/neon-04.jpg")).map(\.state), ["reserved"])

        var edited = shown[0]
        edited.note = "COA and invoice sent"
        try EditionFile.apply(.update(edited, photo: known, limited: true), in: root, now: now)
        let after = try json()
        XCTAssertEqual(after["registerNote"] as? String, "kept")
        let e = try XCTUnwrap((after["editions"] as? [String: Any])?[hash] as? [String: Any])
        XCTAssertEqual(e["title"] as? String, "Rooftops at dusk")
        let p = try XCTUnwrap(e["prints"] as? [[String: Any]])
        XCTAssertEqual(p[0]["note"] as? String, "COA and invoice sent")
        XCTAssertEqual((p[0]["frame"] as? [String: Any])?["moulding"] as? String, "oak")
        XCTAssertEqual((p[0]["customer"] as? [String: Any])?["since"] as? String, "2025")
        XCTAssertEqual(p[0]["created"] as? String, "2026-12-04T10:00:00Z")
        XCTAssertEqual(p[0]["updated"] as? String, LicenceFile.dates.string(from: now))
        XCTAssertEqual((p[1]["version"] as? [String: Any])?["engine"] as? String, "0.22")
        XCTAssertEqual(p[1]["updated"] as? String, "2026-12-20T10:00:00Z", "an untouched print keeps its stamp")
    }

    func testANewerFileIsShownAndNeverWritten() throws {
        try fm.copyItem(at: fixtures.appending(path: "newer/editions.json"), to: file)
        let before = try Data(contentsOf: file)
        let read = EditionFile.read(in: root)
        XCTAssertFalse(read.writable)
        XCTAssertEqual(read.problem, EditionWords.newer)
        XCTAssertEqual(read.prints(for: image).map(\.number), [1], "what it can read is shown")
        XCTAssertThrowsError(try record(sale("marketplace")))
        XCTAssertThrowsError(try EditionFile.apply(.seen(photo("other.jpg", hash: sha)), in: root))
        XCTAssertFalse(read.seenChanges(photo("other.jpg", hash: sha)), "a read-only file notes no path")
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), [EditionFile.fileName])
    }

    func testAnUnreadableOrOtherShapedFileIsNeverOverwritten() throws {
        try Data("{ not json".utf8).write(to: file)
        let before = try Data(contentsOf: file)
        let read = EditionFile.read(in: root)
        XCTAssertFalse(read.writable)
        XCTAssertEqual(read.problem, EditionWords.unreadable)
        XCTAssertThrowsError(try record(sale("marketplace")))
        XCTAssertEqual(try Data(contentsOf: file), before)

        try write(["version": 1, "editions": ["a list?"]])
        let other = try Data(contentsOf: file)
        XCTAssertEqual(EditionFile.read(in: root).problem, EditionWords.otherShape)
        XCTAssertThrowsError(try record(sale("marketplace")))
        XCTAssertEqual(try Data(contentsOf: file), other, "another tool's editions are never replaced")

        try write(["version": 1, "editions": [sha: ["prints": "not a list"]]])
        let shaped = try Data(contentsOf: file)
        XCTAssertThrowsError(try record(sale("marketplace")))
        XCTAssertEqual(try Data(contentsOf: file), shaped)
    }

    func testAFileWithoutAVersionIsKeptAsVersionOneBeforeItsFirstWrite() throws {
        try write(["editions": [sha: ["prints": [["id": "p-1", "kind": "public", "number": 1, "state": "sold"]]]]])
        let before = try Data(contentsOf: file)
        XCTAssertEqual(prints().map(\.id), ["p-1"])
        try record(sale("own-shop"))
        XCTAssertEqual(try Data(contentsOf: JSONFile.backupURL(file, version: 1)), before)
        XCTAssertEqual(try json()["version"] as? Int, 1)
        XCTAssertEqual(prints().map(\.number), [1, 2])
    }

    // MARK: Cap rules

    func testNumbersGoToTheNextFreeNumberAcrossAllChannels() throws {
        for channel in ["marketplace", "own-shop", "marketplace", "direct-sale"] { try record(sale(channel)) }
        XCTAssertEqual(prints().map(\.number), [1, 2, 3, 4])
        XCTAssertEqual(prints().map(\.channel), ["marketplace", "own-shop", "marketplace", "direct-sale"])
        XCTAssertEqual(EditionRules.nextFree(EditionPrint.publicKind, in: prints()), 5)
        try record(sale("own-shop", number: 7))
        XCTAssertEqual(EditionRules.nextFree(EditionPrint.publicKind, in: prints()), 5, "the lowest number free, not the highest plus one")
        try record(sale("marketplace"))
        XCTAssertEqual(prints().last?.number, 5)
    }

    func testTheEighthPublicPrintIsRefusedAndTheSeventhSaysSoldOut() throws {
        for _ in 1...6 { try record(sale("marketplace")) }
        XCTAssertFalse(EditionRules.isSoldOut(prints()))
        try record(sale("own-shop", state: EditionPrint.reserved))
        XCTAssertTrue(EditionRules.isSoldOut(prints()), "a reserved print holds its place")
        XCTAssertNil(EditionRules.nextFree(EditionPrint.publicKind, in: prints()))
        refused(.record(sale("marketplace"), photo: image, limited: true), EditionWords.full(EditionPrint.publicKind))
        XCTAssertEqual(EditionWords.full(EditionPrint.publicKind),
                       "The edition is sold out (7 of 7), so no more prints can be recorded. A returned print frees its number.")
        XCTAssertEqual(prints().count, 7)
    }

    func testArtistProofsAreAP1To3OutsideTheSeven() throws {
        for _ in 1...3 { try record(sale("", kind: EditionPrint.apKind, state: EditionPrint.held)) }
        XCTAssertEqual(prints().map { EditionRules.label($0) }, ["AP 1", "AP 2", "AP 3"])
        refused(.record(sale("", kind: EditionPrint.apKind, state: EditionPrint.held), photo: image, limited: true), EditionWords.full(EditionPrint.apKind))
        for _ in 1...7 { try record(sale("marketplace")) }
        XCTAssertEqual(prints().filter { $0.kind == EditionPrint.publicKind }.compactMap(\.number), Array(1...7), "the APs take none of the 7")
        XCTAssertEqual(EditionRules.editionSize, "Edition of 7 + 3 AP")
        XCTAssertEqual(EditionRules.listingTitle(number: 3), "Limited Edition 3 of 7")
    }

    func testANumberIsUsedOncePerEditionAndStaysInRange() throws {
        try record(sale("marketplace", number: 3))
        refused(.record(sale("own-shop", number: 3), photo: image, limited: true), EditionWords.taken("3/7"))
        refused(.record(sale("own-shop", number: 8), photo: image, limited: true), EditionWords.outOfRange(EditionPrint.publicKind))
        refused(.record(sale("own-shop", number: 0), photo: image, limited: true), EditionWords.outOfRange(EditionPrint.publicKind))
        refused(.record(sale("", number: 4, kind: EditionPrint.apKind), photo: image, limited: true), EditionWords.outOfRange(EditionPrint.apKind))
        try record(sale("", number: 3, kind: EditionPrint.apKind, state: EditionPrint.held))
        XCTAssertEqual(prints().map { EditionRules.label($0) }, ["3/7", "AP 3"], "AP 3 and 3/7 are different numbers")
        refused(.record(sale("own-shop", kind: "giclee-proof"), photo: image, limited: true), EditionWords.unknownKind)

        // Renumbering an existing print onto a taken number is refused too.
        try record(sale("own-shop"))
        var moved = try XCTUnwrap(prints().last)
        XCTAssertEqual(moved.number, 1)
        moved.number = 3
        refused(.update(moved, photo: image, limited: true), EditionWords.taken("3/7"))
    }

    func testAReturnedPrintKeepsItsNumberAndThatNumberGoesBackOnSale() throws {
        for _ in 1...7 { try record(sale("marketplace")) }
        var third = try XCTUnwrap(prints().first { $0.number == 3 })
        third.state = EditionPrint.returned
        try EditionFile.apply(.update(third, photo: image, limited: true), in: root, now: now)
        XCTAssertFalse(EditionRules.isSoldOut(prints()))
        XCTAssertEqual(EditionRules.nextFree(EditionPrint.publicKind, in: prints()), 3)

        try record(sale("own-shop"))
        let threes = prints().filter { $0.number == 3 }
        XCTAssertEqual(threes.map(\.state), [EditionPrint.returned, EditionPrint.sold], "the return stays on record with its number")
        XCTAssertEqual(threes.map(\.channel), ["marketplace", "own-shop"])
        XCTAssertTrue(EditionRules.isSoldOut(prints()))

        // The returned record can't take its number back while another print holds it.
        var back = try XCTUnwrap(threes.first)
        back.state = EditionPrint.sold
        refused(.update(back, photo: image, limited: true), EditionWords.taken("3/7"))

        var cancelled = try XCTUnwrap(prints().first { $0.number == 5 })
        cancelled.state = EditionPrint.cancelled
        try EditionFile.apply(.update(cancelled, photo: image, limited: true), in: root, now: now)
        XCTAssertEqual(EditionRules.nextFree(EditionPrint.publicKind, in: prints()), 5, "a cancelled sale frees its number the same way")
    }

    func testASaleOnAPhotoThatIsNotALimitedEditionIsRefused() throws {
        refused(.record(sale("marketplace"), photo: image, limited: false), EditionWords.notLimited)
        refused(.record(sale("", kind: EditionPrint.apKind, state: EditionPrint.held), photo: image, limited: false), EditionWords.notLimited)
        XCTAssertFalse(fm.fileExists(atPath: file.path), "no file made for a refused sale")

        // Recorded while limited; Limited edition ticked off later: the record can still be noted on or returned.
        try record(sale("marketplace"))
        var print = try XCTUnwrap(prints().first)
        print.note = "Shipped"
        try EditionFile.apply(.update(print, photo: image, limited: false), in: root, now: now)
        print = try XCTUnwrap(prints().first)
        print.state = EditionPrint.returned
        try EditionFile.apply(.update(print, photo: image, limited: false), in: root, now: now)
        print = try XCTUnwrap(prints().first)
        print.state = EditionPrint.sold
        refused(.update(print, photo: image, limited: false), EditionWords.notLimited)
    }

    func testAPrintOfAnotherToolsStateHoldsItsNumber() throws {
        try write(["version": 1, "editions": [sha: ["prints": [["id": "p-1", "kind": "public", "number": 1, "state": "on-loan"],
                                                              ["id": "p-2", "number": 2]]]]])
        let read = prints()
        XCTAssertEqual(read.map(\.state), ["on-loan", EditionPrint.sold], "a missing state reads as sold")
        XCTAssertEqual(read.map(\.kind), [EditionPrint.publicKind, EditionPrint.publicKind])
        XCTAssertEqual(EditionRules.nextFree(EditionPrint.publicKind, in: read), 3)
    }

    func testAnUnnumberedPrintCountsTowardsTheSevenWithoutTakingANumber() throws {
        try write(["version": 1, "editions": [sha: ["prints": (1...6).map { ["id": "u-\($0)", "kind": "public", "state": "sold", "channel": "own-shop"] }]]])
        XCTAssertEqual(EditionRules.nextFree(EditionPrint.publicKind, in: prints()), 1)
        try record(sale("marketplace"))
        XCTAssertEqual(prints().last?.number, 1)
        XCTAssertTrue(EditionRules.isSoldOut(prints()))
        XCTAssertEqual(EditionRules.label(prints()[0]), EditionWords.unnumbered)
    }

    func testRemovingAPrintRecordedByMistakeDropsAnEmptyRecord() throws {
        try record(sale("marketplace"))
        let print = try XCTUnwrap(prints().first)
        XCTAssertTrue(try EditionFile.apply(.remove(printID: print.id, photo: image), in: root))
        XCTAssertNil(EditionFile.read(in: root).editions[sha])
        let before = try Data(contentsOf: file)
        XCTAssertFalse(try EditionFile.apply(.remove(printID: print.id, photo: image), in: root), "gone already: nothing written")
        XCTAssertEqual(try Data(contentsOf: file), before)
        refused(.update(print, photo: image, limited: true), EditionWords.changed)
    }

    // MARK: Identity

    func testAProvisionalEditionMovesUnderTheHashOnceItIsKnown() throws {
        let provisional = photo("IMG_1.jpg")
        try record(sale("marketplace"), provisional)
        XCTAssertNotNil(EditionFile.read(in: root).editions["path:/Shoots/Rooftops/Finals/IMG_1.jpg"])

        var read = EditionFile.read(in: root)
        XCTAssertEqual(read.prints(for: image).map(\.number), [1], "shown under its hash before the move is written")
        XCTAssertTrue(read.seenChanges(image))
        try EditionFile.apply(.seen(image), in: root)
        read = EditionFile.read(in: root)
        XCTAssertNil(read.editions[image.provisionalKey])
        XCTAssertEqual(read.editions[sha]?.prints.map(\.number), [1])
        XCTAssertEqual(read.editions[sha]?.paths, [image.path])
        XCTAssertFalse(read.seenChanges(image))
        let before = try Data(contentsOf: file)
        XCTAssertFalse(try EditionFile.apply(.seen(image), in: root), "seen again: nothing written")
        XCTAssertEqual(try Data(contentsOf: file), before)

        // A sale under the hash also moves one, and numbers after the provisional prints. A sale recorded while the
        // image was only known by another path could not see this edition, so its number may clash: kept as recorded
        // (it may be on a certificate already) and warned about, never renumbered.
        try record(sale("own-shop"), photo("IMG_2.jpg"))
        XCTAssertEqual(EditionRules.warnings(prints()), [])
        let second = photo("IMG_2.jpg", hash: sha)
        XCTAssertEqual(EditionRules.warnings(EditionFile.read(in: root).prints(for: second)), [EditionWords.twice("1/7")])
        try record(sale("marketplace"), second)
        read = EditionFile.read(in: root)
        XCTAssertNil(read.editions[second.provisionalKey])
        XCTAssertEqual(read.editions[sha]?.prints.map(\.number), [1, 1, 2])
        XCTAssertEqual(read.editions[sha]?.paths, [second.path, image.path])
        XCTAssertEqual(EditionRules.warnings(read.prints(for: second)), [EditionWords.twice("1/7")])
    }

    func testAnEditionOverItsCapIsWarnedAboutNotChanged() throws {
        try write(["version": 1, "editions": [sha: ["prints": (1...8).map { ["id": "p-\($0)", "kind": "public", "state": "sold"] }
                                                    + (1...4).map { ["id": "a-\($0)", "kind": "ap", "state": "held"] }]]])
        XCTAssertEqual(EditionRules.warnings(prints()), [EditionWords.over(EditionPrint.publicKind, count: 8), EditionWords.over(EditionPrint.apKind, count: 4)])
        XCTAssertEqual(EditionWords.over(EditionPrint.publicKind, count: 8), "8 public prints are recorded, more than the edition's 7.")
    }

    func testTwoShootsWithOneHashShareOneEdition() throws {
        let first = photo("IMG_1.jpg", shoot: "Rooftops", hash: sha)
        let second = photo("rooftop-01.jpg", shoot: "Rooftops Again", hash: sha)
        for _ in 1...4 { try record(sale("marketplace"), first) }
        for _ in 1...3 { try record(sale("own-shop"), second) }
        let read = EditionFile.read(in: root)
        XCTAssertEqual(read.editions.count, 1)
        XCTAssertEqual(read.prints(for: first).map(\.number), Array(1...7))
        XCTAssertEqual(read.prints(for: second), read.prints(for: first))
        XCTAssertEqual(read.editions[sha]?.paths, [second.path, first.path])
        refused(.record(sale("direct-sale"), photo: first, limited: true), EditionWords.full(EditionPrint.publicKind))
        refused(.record(sale("direct-sale"), photo: second, limited: true), EditionWords.full(EditionPrint.publicKind))
    }

    func testAVersionIDIsOptionalAndEveryVersionSharesTheSeven() throws {
        var agencia = sale("marketplace")
        agencia.versionID = "5b8e2c1a-0000-4000-8000-00000000a1c0"
        agencia.versionName = "Agencia"
        try record(agencia)
        try record(sale("own-shop"))
        let read = prints()
        XCTAssertEqual(read.map(\.number), [1, 2], "one sequence for both versions")
        XCTAssertEqual(read.map(\.versionName), ["Agencia", ""])
        let list = try XCTUnwrap(((try json()["editions"] as? [String: Any])?[sha] as? [String: Any])?["prints"] as? [[String: Any]])
        XCTAssertEqual((list[0]["version"] as? [String: Any])?["id"] as? String, agencia.versionID)
        XCTAssertNil(list[1]["version"], "no version written when none is said")
    }

    // MARK: Pure rules

    func testTheRulesAloneWithoutAFile() {
        var prints = (1...6).map { EditionPrint(number: $0) }
        XCTAssertNil(EditionRules.refusal(for: EditionPrint(number: 7), replacing: nil, in: prints, limited: true))
        prints.append(EditionPrint(number: 7))
        XCTAssertEqual(EditionRules.refusal(for: EditionPrint(), replacing: nil, in: prints, limited: true), EditionWords.full(EditionPrint.publicKind))
        XCTAssertNil(EditionRules.refusal(for: EditionPrint(state: EditionPrint.returned), replacing: nil, in: prints, limited: false),
                     "a returned print takes no place, so it is never refused")
        var noted = prints[0]
        noted.note = "Framed"
        XCTAssertNil(EditionRules.refusal(for: noted, replacing: prints[0], in: prints, limited: false))
        XCTAssertEqual(EditionRules.cap(of: EditionPrint.publicKind), 7)
        XCTAssertEqual(EditionRules.cap(of: EditionPrint.apKind), 3)
        XCTAssertNil(EditionRules.cap(of: "other"))
        XCTAssertEqual(EditionRules.label(kind: EditionPrint.apKind, number: 2), "AP 2")
    }
}
