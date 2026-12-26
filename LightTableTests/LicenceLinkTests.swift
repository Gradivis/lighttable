//
//  LicenceLinkTests.swift
//  LightTableTests
//
//  LNK1 to LNK6: the files of one photo share its licences. A fixture photoshoot under
//  a unique temporary folder: a RAF with its camera JPG, a second RAF, two same-named RAFs in two day folders, and finals
//  in V1 Finals (one recorded against the JPG), V2 Finals (a re-export and a crop), Stock (a PNG, a composite, an
//  ambiguous name). licences.json in a temporary settings folder. Nothing is deleted.
//

import XCTest

final class LicenceLinkTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var shootFolder: URL { root.appending(path: "Shoot") }
    private var bench: URL { root.appending(path: "Bench") }
    private var settings: URL { root.appending(path: "Settings") }
    private var v1: URL { shootFolder.appending(path: FinalsVersions.v1) }
    private var v2: URL { shootFolder.appending(path: FinalsVersions.v2) }
    private var stock: URL { shootFolder.appending(path: "Stock") }
    private var links: LicenceLink.Shoot { LicenceLink.Shoot(folder: shootFolder, workingCopy: bench, finalsFolders: [v2, v1]) }

    private var raf: URL { bench.appending(path: "DSCF0001.RAF") }
    private var jpg: URL { bench.appending(path: "DSCF0001.JPG") }
    private var v1Final: URL { v1.appending(path: "DSCF0001.jpg") }
    private var v2Final: URL { v2.appending(path: "Shoot-DSCF0001_V2.tif") }
    private var crop: URL { v2.appending(path: "DSCF0001-crop.png") }
    private var stockPNG: URL { stock.appending(path: "Stock-DSCF0001.png") }
    private var composite: URL { stock.appending(path: "Composite.png") }
    private var ambiguous: URL { stock.appending(path: "IMG_5.png") }
    private var other: URL { v1.appending(path: "DSCF0002.jpg") }

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableLicenceLink/\(UUID().uuidString)", directoryHint: .isDirectory)
        for folder in [bench.appending(path: "2026-12-01"), bench.appending(path: "2026-12-02"), v1, v2, stock, settings] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let keys = ["DSCF0001.RAF", "DSCF0001.JPG", "DSCF0002.RAF", "2026-12-01/IMG_5.RAF", "2026-12-02/IMG_5.RAF"]
        for key in keys { try Data([1]).write(to: bench.appending(path: key)) }
        try OriginalsIndex.add(keys.map { OriginalEntry(path: $0, size: 1, modified: .now, sha256: hash($0), ingested: .now, source: "card") },
                               in: shootFolder, photoshoot: "lnk")
        for file in [v1Final, v2Final, crop, stockPNG, composite, ambiguous, other] { try Data([2, 3, 4]).write(to: file) }
        // V1's final was recorded against the camera JPEG: still the RAF's group.
        let record = FinalRecord(original: "DSCF0001.JPG", originalStamp: FileStamp(size: 1, modified: 1), sidecar: nil, sidecarStamp: nil,
                                 edits: .none, exported: .now, engine: "lightcraft-cli", finalStamp: FileStamp(size: 3, modified: 1), source: .lightTable)
        try FinalsRecord.write(["DSCF0001.jpg": record], in: shootFolder, finals: v1, photoshoot: "lnk")
    }

    private func hash(_ key: String) -> String { "h-" + key.replacingOccurrences(of: "/", with: "-") }
    private func group(_ file: URL) -> LicenceLink.Group { LicenceLink.group(file, in: links) }
    private func buyer(_ id: String) -> LicenceCustomer { LicenceCustomer(kind: LicenceCustomer.buyer, id: id) }

    // MARK: LNK1

    func testEveryFileOfOnePhotoResolvesToTheRAFsHashWithItsMembers() {
        let members = [raf, jpg, v1Final, v2Final, crop, stockPNG]
        for file in members {
            let g = group(file)
            XCTAssertEqual(g.state, .linked, file.lastPathComponent)
            XCTAssertEqual(g.photo.hash, hash("DSCF0001.RAF"), file.lastPathComponent)
            XCTAssertEqual(g.photo.path, Library.pathKey(file))
            XCTAssertEqual(g.originalKey, "DSCF0001.RAF")
            XCTAssertEqual(Set(g.members.map(Library.pathKey)), Set(members.map(Library.pathKey)), file.lastPathComponent)
            XCTAssertTrue(g.photo.alsoKeys.contains(hash("DSCF0001.JPG")), "the camera JPEG's own hash is read with it")
            XCTAssertTrue(g.photo.alsoKeys.contains(LicencePhoto.provisionalPrefix + Library.pathKey(stockPNG)) || file == stockPNG)
        }
        XCTAssertEqual(group(raf).members.prefix(2).map(\.lastPathComponent), ["DSCF0001.JPG", "DSCF0001.RAF"], "originals first")
        XCTAssertEqual(group(other).photo.hash, hash("DSCF0002.RAF"))
        XCTAssertEqual(group(other).members.count, 2)
    }

    func testAFinalWithNoOriginalIsUnlinkedAndOneWithTwoIsAmbiguous() {
        let lone = group(composite)
        XCTAssertEqual(lone.state, .unlinked)
        XCTAssertNil(lone.photo.hash)
        XCTAssertEqual(lone.photo.key, LicencePhoto.provisionalPrefix + Library.pathKey(composite), "keyed by the final itself")
        XCTAssertEqual(lone.members, [composite])
        XCTAssertEqual(lone.reason, LicenceLinkWords.noOriginal)
        let two = group(ambiguous)
        XCTAssertEqual(two.state, .ambiguous)
        XCTAssertNil(two.photo.hash)
        XCTAssertTrue(two.reason?.contains("2026-12-01/IMG_5.RAF, 2026-12-02/IMG_5.RAF") == true, two.reason ?? "")
    }

    func testALicenceSavedFromAnyMemberIsListedFromEveryMember() throws {
        let members = [raf, jpg, v1Final, v2Final, crop, stockPNG]
        for (n, from) in members.enumerated() {
            try LicenceFile.apply(.save(Licence(id: "l\(n)", customer: buyer("b"), type: "Editorial"), photo: group(from).photo), in: settings)
        }
        let contents = LicenceFile.read(in: settings)
        XCTAssertEqual(Array(contents.photos.keys), [hash("DSCF0001.RAF")], "all under the anchor")
        for file in members {
            XCTAssertEqual(Set(contents.licences(for: group(file).photo).map(\.id)), Set((0..<members.count).map { "l\($0)" }), file.lastPathComponent)
        }
        XCTAssertTrue(contents.licences(for: group(other).photo).isEmpty, "another photo's group is apart")
    }

    func testTheDeliveryLogFindsAFinalInStockByItsGroup() {
        let shoots = [Library.DeliveryShoot(folder: shootFolder, originals: bench, finals: v2, v1Finals: v1)]
        let found = Library.deliveredPhotos([stockPNG, v1Final, composite, jpg], shoots: shoots)
        XCTAssertEqual(found.map(\.hash), [hash("DSCF0001.RAF"), hash("DSCF0001.RAF"), nil, hash("DSCF0001.RAF")])
        XCTAssertEqual(found[2].key, LicencePhoto.provisionalPrefix + Library.pathKey(composite))
    }

    // MARK: LNK2

    /// What an older build wrote while the camera JPEG was shown: a licence under the JPEG's own hash.
    private func legacyOnTheJPG(_ licence: Licence) throws {
        try LicenceFile.apply(.save(licence, photo: LicencePhoto(hash: hash("DSCF0001.JPG"), path: Library.pathKey(jpg))), in: settings)
    }

    private func exclusivity(_ file: URL, agencies: Set<LicenceCustomer> = [], channels: [ChannelRecord] = []) -> Exclusivity.Photo {
        let contents = LicenceFile.read(in: settings)
        return Exclusivity.Photo(channels: channels, licensed: Exclusivity.Licensed(licences: contents.licences(for: group(file).photo), agencies: agencies))
    }

    func testExclusiveAgencyOnAV1FinalBlocksTheRAFTheJPGAndAV2Final() throws {
        let agency = buyer("testagency")
        try LicenceFile.apply(.save(Licence(id: "ex", customer: agency, type: "Editorial"), photo: group(v1Final).photo), in: settings)
        let other = Licence(customer: buyer("someone"), type: "Editorial")
        for file in [raf, jpg, v2Final, crop, stockPNG] {
            XCTAssertNotNil(Exclusivity.blocker(for: .licence(other), in: exclusivity(file, agencies: [agency])), file.lastPathComponent)
        }
        XCTAssertNil(Exclusivity.blocker(for: .licence(other), in: exclusivity(self.other, agencies: [agency])), "another photo is free")
    }

    func testAnExclusiveLicenceUnderTheJPGsOwnHashIsReadAndBlocksFromEveryMember() throws {
        try legacyOnTheJPG(Licence(id: "old", customer: buyer("a"), type: "Editorial", exclusivity: Licence.exclusive))
        let other = Licence(customer: buyer("b"), type: "Editorial")
        for file in [raf, v1Final, v2Final, stockPNG] {
            XCTAssertEqual(LicenceFile.read(in: settings).licences(for: group(file).photo).map(\.id), ["old"], file.lastPathComponent)
            XCTAssertNotNil(Exclusivity.blocker(for: .licence(other), in: exclusivity(file)), file.lastPathComponent)
        }
    }

    func testAPexelsChannelRecordOnOneFinalBlocksExclusiveOnTheOriginal() {
        let records = ["Shoot-DSCF0001_V2.tif": [ChannelRecord(channel: "pexels")]]
        let channels = LicenceLink.channels(of: group(raf).photo, records: records, finalsFolder: v2)
        XCTAssertEqual(channels.compactMap(\.channel), ["pexels"])
        XCTAssertEqual(LicenceLink.channels(of: group(jpg).photo, records: records, finalsFolder: v2).count, 1)
        XCTAssertTrue(LicenceLink.channels(of: group(other).photo, records: records, finalsFolder: v2).isEmpty)
        let exclusive = Licence(customer: buyer("b"), type: "Editorial", exclusivity: Licence.exclusive)
        let reason = Exclusivity.blocker(for: .licence(exclusive), in: exclusivity(raf, channels: channels))
        XCTAssertTrue(reason?.contains("pexels") == true, reason ?? "")
    }

    func testTheInWriteRecheckReadsTheWholeGroup() throws {
        try legacyOnTheJPG(Licence(id: "old", customer: buyer("a"), type: "Editorial"))
        let before = try Data(contentsOf: LicenceFile.url(in: settings))
        var seen: [String] = []
        XCTAssertThrowsError(try LicenceFile.apply(.save(Licence(customer: buyer("b")), photo: group(v2Final).photo), in: settings) { held in
            seen = held.map(\.id)
            return held.isEmpty ? nil : "held"
        })
        XCTAssertEqual(seen, ["old"])
        XCTAssertEqual(try Data(contentsOf: LicenceFile.url(in: settings)), before, "nothing written")
    }

    func testALicenceUnderAnOlderKeyIsEditedWhereItIsAndRemovedFromAnyMember() throws {
        try legacyOnTheJPG(Licence(id: "old", customer: buyer("a"), type: "Editorial"))
        var edited = try XCTUnwrap(LicenceFile.read(in: settings).licences(for: group(raf).photo).first)
        edited.note = "edited from the RAF"
        try LicenceFile.apply(.save(edited, photo: group(raf).photo), in: settings)
        let contents = LicenceFile.read(in: settings)
        XCTAssertEqual(Array(contents.photos.keys), [hash("DSCF0001.JPG")], "changed where it is, never copied")
        XCTAssertEqual(contents.photos[hash("DSCF0001.JPG")]?.licences.map(\.note), ["edited from the RAF"])
        XCTAssertTrue(try LicenceFile.apply(.remove(licenceID: "old", photo: group(v2Final).photo), in: settings))
        XCTAssertTrue(LicenceFile.read(in: settings).licences(for: group(jpg).photo).isEmpty)
    }

    func testEditionsAreReadOverTheSameKeys() {
        var contents = EditionFile.Contents()
        contents.editions[hash("DSCF0001.JPG")] = EditionFile.Edition(prints: [EditionPrint(id: "p1", number: 1)])
        contents.editions[hash("DSCF0001.RAF")] = EditionFile.Edition(prints: [EditionPrint(id: "p2", number: 2)])
        XCTAssertEqual(contents.prints(for: group(stockPNG).photo).map(\.id), ["p2", "p1"])
        XCTAssertTrue(contents.prints(for: group(other).photo).isEmpty)
    }

    // MARK: LNK3

    func testGrantedOnIsRecordedOnceWithTheFinalsHashAndAShootRelativePath() throws {
        let links = self.links
        let granted = try XCTUnwrap(GrantedOn.of(v1Final, photoshoot: "lnk", in: links, hash: true))
        XCTAssertEqual(granted, GrantedOn(photoshoot: "lnk", side: GrantedOn.final, path: "V1 Finals/DSCF0001.jpg", round: "V1", size: 3,
                                          sha256: RecordStore.sha256(Data([2, 3, 4]))))
        XCTAssertEqual(GrantedOn.of(v2Final, photoshoot: "lnk", in: links, hash: false)?.round, "V2")
        XCTAssertNil(GrantedOn.of(stockPNG, photoshoot: "lnk", in: links, hash: false)?.round)
        XCTAssertEqual(GrantedOn.of(stockPNG, photoshoot: "lnk", in: links, hash: false)?.path, "Stock/Stock-DSCF0001.png")
        let original = try XCTUnwrap(GrantedOn.of(raf, photoshoot: "lnk", in: links, hash: true))
        XCTAssertEqual(original.side, GrantedOn.original)
        XCTAssertEqual(original.path, "DSCF0001.RAF", "an original by its originals.json key")
        XCTAssertNil(original.sha256, "an original is never hashed here")

        let photo = group(v1Final).photo
        try LicenceFile.apply(.save(Licence(id: "g", customer: buyer("b"), grantedOn: granted), photo: photo), in: settings)
        var read = try XCTUnwrap(LicenceFile.read(in: settings).licences(for: photo).first)
        XCTAssertEqual(read.grantedOn, granted)
        // Never changed after: a later save naming another file keeps the first.
        read.grantedOn = GrantedOn(photoshoot: "lnk", side: GrantedOn.final, path: "Stock/Stock-DSCF0001.png")
        read.note = "later"
        try LicenceFile.apply(.save(read, photo: photo), in: settings)
        XCTAssertEqual(LicenceFile.read(in: settings).licences(for: photo).first?.grantedOn, granted)
    }

    /// An older build reads `grantedOn` as an unknown key: saving the licence (its own fields only) keeps it, inner keys too.
    func testAnOlderBuildKeepsGrantedOn() throws {
        let base: [String: Any] = ["id": "g", "customer": ["kind": "buyer", "id": "b"], "created": "2026-12-09T10:00:00Z",
                                   "grantedOn": ["photoshoot": "lnk", "side": "final", "path": "Stock/x.png", "size": 3, "sha256": "abc", "later": true]]
        var older = try XCTUnwrap(LicenceFile.licence(base))
        XCTAssertEqual(older.grantedOn?.sha256, "abc")
        older.grantedOn = nil
        older.note = "edited by an older build"
        let written = LicenceFile.json(older, over: base)
        XCTAssertEqual(written["grantedOn"] as? NSDictionary, base["grantedOn"] as? NSDictionary)
        XCTAssertEqual(written["note"] as? String, "edited by an older build")
        // And a licence without it is written as before LNK3.
        XCTAssertNil(LicenceFile.json(Licence(id: "n", customer: buyer("b")), over: [:])["grantedOn"])
    }

    func testTheV1RenameCarriesGrantedOnPathsAndPathKeys() throws {
        let unlinked = v1.appending(path: "Collage.jpg")
        try Data([9]).write(to: unlinked)
        try LicenceFile.apply(.save(Licence(id: "g", customer: buyer("b"), grantedOn: GrantedOn(photoshoot: "lnk", side: GrantedOn.final, path: "V1 Finals/DSCF0001.jpg", round: "V1")),
                                    photo: group(v1Final).photo), in: settings)
        try LicenceFile.apply(.save(Licence(id: "other", customer: buyer("b"), grantedOn: GrantedOn(photoshoot: "elsewhere", side: GrantedOn.final, path: "V1 Finals/DSCF0001.jpg")),
                                    photo: group(other).photo), in: settings)
        try LicenceFile.apply(.save(Licence(id: "u", customer: buyer("b")), photo: group(unlinked).photo), in: settings)
        let plan = FinalsV1Rename.Plan(shootFolder: shootFolder, v1: v1, photoshoot: "lnk", settings: settings)
        let notes = FinalsV1Rename.rekey(["DSCF0001.jpg": "Shoot-DSCF0001_V1.jpg", "Collage.jpg": "Shoot-Collage_V1.jpg"], plan: plan)
        XCTAssertEqual(notes, [])
        let contents = LicenceFile.read(in: settings)
        let anchor = try XCTUnwrap(contents.photos[hash("DSCF0001.RAF")])
        XCTAssertEqual(anchor.licences.first?.grantedOn?.path, "V1 Finals/Shoot-DSCF0001_V1.jpg")
        XCTAssertEqual(anchor.paths.first, Library.pathKey(v1.appending(path: "Shoot-DSCF0001_V1.jpg")))
        XCTAssertEqual(contents.photos[hash("DSCF0002.RAF")]?.licences.first?.grantedOn?.path, "V1 Finals/DSCF0001.jpg", "another photoshoot's is left")
        XCTAssertNil(contents.photos[LicencePhoto.provisionalPrefix + Library.pathKey(unlinked)])
        XCTAssertEqual(contents.photos[LicencePhoto.provisionalPrefix + Library.pathKey(v1.appending(path: "Shoot-Collage_V1.jpg"))]?.licences.map(\.id), ["u"])
    }

    // MARK: LNK4 (the views are not in the test bundle: their words, the model they read and their wiring)

    func testTheCoversLineAndTheGrantedOnLine() {
        XCTAssertEqual(LicenceLinkWords.covers(group(v2Final)), "Covers DSCF0001.JPG, DSCF0001.RAF and 4 finals")
        XCTAssertNil(LicenceLinkWords.covers(group(composite)), "one file covers nothing else")
        XCTAssertEqual(LicenceLinkWords.coversHelp(group(other), shoot: links).components(separatedBy: "\n"), ["DSCF0002.RAF", "V1 Finals/DSCF0002.jpg"])
        let on = GrantedOn(photoshoot: "lnk", side: GrantedOn.final, path: "Stock/Stock-DSCF0001.png", size: 3)
        XCTAssertEqual(LicenceLinkWords.grantedOn(on, now: .same), "on Stock/Stock-DSCF0001.png")
        XCTAssertEqual(LicenceLinkWords.grantedOn(on, now: .reexported), "on Stock/Stock-DSCF0001.png (re-exported since)")
        XCTAssertEqual(LicenceLinkWords.grantedOn(on, now: .renamed), "on Stock/Stock-DSCF0001.png (renamed)")
    }

    func testTheGrantedOnFileIsLookedAtBySizeOnly() throws {
        let links = LicenceLinks(shoot: self.links, photoshoot: "lnk")
        func licence(_ id: String, _ granted: GrantedOn) -> Licence { Licence(id: id, customer: buyer("b"), grantedOn: granted) }
        let now = links.now([
            licence("same", GrantedOn(photoshoot: "lnk", side: GrantedOn.final, path: "Stock/Stock-DSCF0001.png", size: 3, sha256: "not-checked-on-view")),
            licence("again", GrantedOn(photoshoot: "lnk", side: GrantedOn.final, path: "V1 Finals/DSCF0001.jpg", size: 99)),
            licence("gone", GrantedOn(photoshoot: "lnk", side: GrantedOn.final, path: "Stock/Old-name.png", size: 3)),
            licence("raw", GrantedOn(photoshoot: "lnk", side: GrantedOn.original, path: "DSCF0001.RAF", size: 1)),
            licence("elsewhere", GrantedOn(photoshoot: "another", side: GrantedOn.final, path: "Stock/x.png")),
        ])
        XCTAssertEqual(now, ["same": .same, "again": .reexported, "gone": .renamed, "raw": .same])
        XCTAssertEqual(links.group(stockPNG).photo.hash, hash("DSCF0001.RAF"))
    }

    func testThePhotoshootInfoColumnShowsTheLicensingSectionForOriginalsAndFinals() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let view = try String(contentsOf: repo.appending(path: "LightTable/Views/PhotoshootView.swift"), encoding: .utf8)
        let info = try XCTUnwrap(view.range(of: "private var info: some View {"))
        let body = String(view[info.lowerBound...].prefix(6000))
        let section = try XCTUnwrap(body.range(of: "LicensingSection(licensing: licensing, url: url"))
        let marks = try XCTUnwrap(body.range(of: "labelStyle(.titleAndIcon)"))
        let webshop = try XCTUnwrap(body.range(of: "FinalsLicensingPanel("))
        XCTAssertTrue(marks.upperBound < section.lowerBound && section.upperBound < webshop.lowerBound, "under the marks, above the webshop panel")
        XCTAssertFalse(body[marks.upperBound..<section.lowerBound].contains("if finals"), "on both sides")
        XCTAssertTrue(view.contains("licensing.links = links"))
        let editor = try String(contentsOf: repo.appending(path: "LightTable/Views/LicensingSection.swift"), encoding: .utf8)
        XCTAssertTrue(editor.contains("links.grantedOn(url)"), "a new licence is stamped with grantedOn")
    }

    // MARK: LNK6

    func testLinkToOriginalMovesTheFinalsLicencesUnderTheOriginalAndTheFinalReadsAsIt() throws {
        try LicenceFile.apply(.save(Licence(id: "u", customer: buyer("a")), photo: group(composite).photo), in: settings)
        try LicenceFile.apply(.save(Licence(id: "r", customer: buyer("b")), photo: group(raf).photo), in: settings)
        XCTAssertTrue(try LicenceFile.apply(.link(group(composite).photo, to: group(raf).photo), in: settings))
        let contents = LicenceFile.read(in: settings)
        XCTAssertEqual(Array(contents.photos.keys), [hash("DSCF0001.RAF")], "the final's record moved, merged by id")
        XCTAssertEqual(contents.linkedKeys, [Library.pathKey(composite): hash("DSCF0001.RAF")])
        let linked = contents.linked(group(composite).photo)
        XCTAssertEqual(linked.hash, hash("DSCF0001.RAF"))
        XCTAssertEqual(Set(contents.licences(for: linked).map(\.id)), ["u", "r"])
        XCTAssertEqual(Set(contents.licences(for: group(v2Final).photo).map(\.id)), ["u", "r"], "every member reads it")
        XCTAssertEqual(contents.linked(group(stockPNG).photo), group(stockPNG).photo, "a linked photo is as it was")
        XCTAssertFalse(try LicenceFile.apply(.link(group(composite).photo, to: group(raf).photo), in: settings), "once only")
    }

    func testLinkIsRefusedInsideTheWriteAndWritesNothing() throws {
        try LicenceFile.apply(.save(Licence(id: "u", customer: buyer("a")), photo: group(composite).photo), in: settings)
        try LicenceFile.apply(.save(Licence(id: "r", customer: buyer("b")), photo: group(raf).photo), in: settings)
        let before = try Data(contentsOf: LicenceFile.url(in: settings))
        var held: [String] = []
        XCTAssertThrowsError(try LicenceFile.apply(.link(group(composite).photo, to: group(raf).photo), in: settings) { list in
            held = list.map(\.id)
            return "no"
        })
        XCTAssertEqual(held, ["r"])
        XCTAssertEqual(try Data(contentsOf: LicenceFile.url(in: settings)), before)
    }
}
