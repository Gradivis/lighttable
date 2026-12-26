//
//  FinalsNameMatchTests.swift
//  LightTableTests
//
//  LT-FINALS-MATCH, from the caller: finals the Export sheet wrote into a photoshoot's Finals folder (no finals.json
//  row) named `<photoshoot>-<stem>.<ext>` and `<photoshoot>-<stem>-<version name>.<ext>` are matched to their RAW and
//  version, so set_final_metadata's apply_to_variants and export_finals_meta's variant_of pair them. Nothing is written
//  to finals.json by finding them.
//

import XCTest

@MainActor
final class FinalsNameMatchTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private var savedStore: RecordStore?

    override func setUpWithError() throws {
        savedStore = RecordStore.current
        RecordStore.current = nil
        // The real path, so listed files and recorded keys agree (/var is a link to /private/var).
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableFinalsNameMatch/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        RecordStore.current = savedStore
    }

    private struct Fixture {
        var shoot: URL
        var work: URL
        var finals: URL
        var record: PhotoshootRecord
        var bw: PhotoVersion
    }

    /// A photoshoot "Juniper" with one RAW in its RAW Workbench and a version 2+ named "BW" of it.
    private func juniper() throws -> Fixture {
        let shoot = root.appending(path: "Juniper", directoryHint: .isDirectory)
        let work = root.appending(path: "Bench/Juniper", directoryHint: .isDirectory)
        let finals = shoot.appending(path: "Finals", directoryHint: .isDirectory)
        for folder in [work, finals] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let json: [String: Any] = ["version": 1, "id": "photoshoot-juniper", "name": "Juniper", "finalsPath": finals.path, "photoDumpPath": work.path]
        try JSONSerialization.data(withJSONObject: json).write(to: shoot.appending(path: PhotoshootRecord.fileName))
        let raw = work.appending(path: "DSC01234.ARW")
        try Data("raw".utf8).write(to: raw)
        try Data("raw".utf8).write(to: work.appending(path: "DSC05678.ARW"))
        let store = try VersionStore.forPhotoshoot(shoot)
        let bw = try store.newFromOriginal(LicencePhoto.identify(raw, original: raw, workingCopy: work, shootFolder: shoot), document: #"{"a":1}"#, name: "BW")
        return Fixture(shoot: shoot, work: work, finals: finals, record: PhotoshootRecord(json: json), bw: bw)
    }

    private func final(_ name: String, in f: Fixture) throws {
        try Data("not a photo".utf8).write(to: f.finals.appending(path: name))
    }

    private func version(_ name: String, id: String) -> PhotoVersion {
        PhotoVersion(id: id, name: name, created: "2026-12-18T10:00:00Z", basedOn: nil, basedOnName: nil, edit: VersionEdit(document: "{}"))
    }

    // MARK: The pairing

    func testExportSheetFinalsWithThePhotoshootPrefixAreMatchedToTheirRawAndTheBWToItsVersion() throws {
        let f = try juniper()
        try final("Juniper-DSC01234.png", in: f)
        try final("Juniper-DSC01234-bw.png", in: f)
        try final("Juniper-DSC05678.png", in: f)

        let all = FinalMeta.finals(of: f.record, shoot: f.shoot)
        let byName = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })
        XCTAssertEqual(byName["Juniper-DSC01234.png"]?.original, "DSC01234.ARW")
        XCTAssertNil(byName["Juniper-DSC01234.png"]?.version, "the colour final is the main")
        XCTAssertEqual(byName["Juniper-DSC01234-bw.png"]?.original, "DSC01234.ARW")
        XCTAssertEqual(byName["Juniper-DSC01234-bw.png"]?.version, f.bw.id)
        XCTAssertEqual(byName["Juniper-DSC05678.png"]?.original, "DSC05678.ARW")

        let colour = try XCTUnwrap(byName["Juniper-DSC01234.png"])
        XCTAssertEqual(FinalMeta.partners(of: colour, in: all).map(\.name), ["Juniper-DSC01234-bw.png"], "apply_to_variants finds the BW")
        XCTAssertTrue(FinalMeta.partners(of: try XCTUnwrap(byName["Juniper-DSC05678.png"]), in: all).isEmpty, "another RAW is not a partner")
    }

    func testExportFinalsMetaGivesTheBWItsVariantOf() throws {
        let f = try juniper()
        try final("Juniper-DSC01234.png", in: f)
        try final("Juniper-DSC01234-bw.png", in: f)
        let all = FinalMeta.finals(of: f.record, shoot: f.shoot)
        let document = FinalMeta.document(photoshoot: "Juniper", finals: all, words: [:], raws: [:], stars: [:], generated: .now)
        let entries = try XCTUnwrap(document["finals"] as? [String: Any])
        XCTAssertEqual((entries["Juniper-DSC01234-bw.png"] as? [String: Any])?["variant_of"] as? String, "Juniper-DSC01234.png")
        XCTAssertTrue((entries["Juniper-DSC01234.png"] as? [String: Any])?["variant_of"] is NSNull)
    }

    func testFindingThePairingWritesNoFinalsJson() throws {
        let f = try juniper()
        try final("Juniper-DSC01234.png", in: f)
        try final("Juniper-DSC01234-bw.png", in: f)
        _ = FinalMeta.finals(of: f.record, shoot: f.shoot)
        XCTAssertFalse(fm.fileExists(atPath: FinalsRecord.url(in: f.shoot, finals: f.finals).path), "read only: no finals.json is made")
    }

    func testARecordedRowStillWinsOverTheName() throws {
        let f = try juniper()
        try final("Juniper-DSC01234-bw.png", in: f)
        let record = FinalRecord(original: "DSC05678.ARW", originalStamp: FileStamp(size: 3, modified: 1), sidecar: nil, sidecarStamp: nil, edits: .none,
                                 exported: .now, engine: "test", finalStamp: FileStamp(size: 11, modified: 1), source: .lightTable)
        try FinalsRecord.write(["Juniper-DSC01234-bw.png": record], in: f.shoot, finals: f.finals, photoshoot: "photoshoot-juniper")
        let found = try XCTUnwrap(FinalMeta.finals(of: f.record, shoot: f.shoot).first)
        XCTAssertEqual(found.original, "DSC05678.ARW")
        XCTAssertNil(found.version, "the row says main; the name is not read")
    }

    func testTheWatchersRecordedMatchingIsUsedWhenTheRawWorkbenchIsOffline() throws {
        let f = try juniper()
        try final("Juniper-DSC01234.png", in: f)
        try FinalsRecord.writeMatching(FinalsMatching(matched: ["Juniper-DSC01234.png": "DSC01234.ARW"]), in: f.shoot, finals: f.finals,
                                       photoshoot: "photoshoot-juniper")
        var offline = f.record
        offline.photoDumpPath = root.appending(path: "Unmounted/Juniper").path
        XCTAssertEqual(FinalMeta.finals(of: offline, shoot: f.shoot).first?.original, "DSC01234.ARW")
    }

    // MARK: The name rule

    func testTheVersionIsReadFromTheEndOfTheNameWhateverPrefixCameBefore() {
        let bw = version("BW", id: "v-bw"), warm = version("Warm Tone", id: "v-warm")
        XCTAssertEqual(FinalMeta.version(named: "Juniper-DSC01234-bw.png", original: "DSC01234.ARW", versions: [bw, warm]), "v-bw")
        XCTAssertEqual(FinalMeta.version(named: "Nova Nights DSC01234-warm-tone.jpg", original: "Day 1/DSC01234.ARW", versions: [bw, warm]), "v-warm")
        XCTAssertEqual(FinalMeta.version(named: "DSC01234-BW.jpg", original: "DSC01234.ARW", versions: [bw]), "v-bw", "any case")
        XCTAssertEqual(FinalMeta.version(named: "Juniper-DSC01234-bw-2.png", original: "DSC01234.ARW", versions: [bw]), "v-bw", "a numbered copy")
    }

    func testNoVersionForTheMainAnotherRawOrTwoVersionsOfOneName() {
        let bw = version("BW", id: "v-bw")
        XCTAssertNil(FinalMeta.version(named: "Juniper-DSC01234.png", original: "DSC01234.ARW", versions: [bw]))
        XCTAssertNil(FinalMeta.version(named: "Juniper-DSC01234-2.png", original: "DSC01234.ARW", versions: [bw]), "a second copy of the main")
        XCTAssertNil(FinalMeta.version(named: "Juniper-DSC05678-bw.png", original: "DSC01234.ARW", versions: [bw]))
        XCTAssertNil(FinalMeta.version(named: "Juniper-XDSC01234-bw.png", original: "DSC01234.ARW", versions: [bw]), "the RAW's name as a whole token only")
        XCTAssertNil(FinalMeta.version(named: "Juniper-DSC01234-bw.png", original: "DSC01234.ARW", versions: [bw, version("bw", id: "v-bw-2")]),
                     "two versions export to one name: none guessed")
    }
}
