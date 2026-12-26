//
//  CollagesEnsureTests.swift
//  LightTableTests
//
//  The Collages folder is made when an existing photoshoot opens (Collages.ensure), under hard guards: beside a real
//  Finals subfolder only, never over anything, never for a relinked, unreachable or record-less photoshoot, never where
//  Finals is the photoshoot's own folder. Nothing is deleted; the temporary folders are left for the job-end cleanup.
//

import XCTest

final class CollagesEnsureTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableCollagesTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func oldShoot(finalsIsTheFolder: Bool = false, finalsPath: String? = nil) throws -> (URL, PhotoshootRecord) {
        let shoot = root.appending(path: "Studio/Old Shoot", directoryHint: .isDirectory)
        let finals = finalsIsTheFolder ? shoot : shoot.appending(path: "Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
        try Data([1]).write(to: finals.appending(path: "IMG_0001.jpg"))
        let record = PhotoshootRecord(id: "old", name: "Old Shoot", kind: .portfolio, persona: "fx", client: nil, created: .now,
                                      finalsPath: finalsPath ?? finals.path, photoDumpPath: root.appending(path: "Bench/Old Shoot").path,
                                      backups: [], galleries: [])
        try record.write(in: shoot)
        return (shoot, record)
    }

    private func names(_ folder: URL) throws -> [String] { try fm.contentsOfDirectory(atPath: folder.path).sorted() }
    private func collages(_ shoot: URL) -> URL { shoot.appending(path: "Collages") }

    func testAnExistingPhotoshootGainsAnEmptyCollagesFolderOnceAndNothingElseChanges() throws {
        let (shoot, record) = try oldShoot()
        let before = try names(shoot)
        let stamp = try fm.attributesOfItem(atPath: shoot.appending(path: "photoshoot.json").path)[.modificationDate] as? Date
        XCTAssertTrue(Collages.ensure(in: shoot, record: record))
        XCTAssertEqual(try names(collages(shoot)), [])
        XCTAssertEqual(try names(shoot), (before + ["Collages"]).sorted())
        XCTAssertEqual(try fm.attributesOfItem(atPath: shoot.appending(path: "photoshoot.json").path)[.modificationDate] as? Date, stamp)
        try Data([1]).write(to: collages(shoot).appending(path: "Pair.jpg"))
        XCTAssertFalse(Collages.ensure(in: shoot, record: record), "once there, nothing is done")
        XCTAssertEqual(try names(collages(shoot)), ["Pair.jpg"])
    }

    func testNothingIsMadeOverAFileOrALinkCalledCollages() throws {
        let (shoot, record) = try oldShoot()
        try Data("notes".utf8).write(to: collages(shoot))
        XCTAssertFalse(Collages.ensure(in: shoot, record: record))
        XCTAssertEqual(try Data(contentsOf: collages(shoot)), Data("notes".utf8))
    }

    func testNothingIsMadeOverALinkEvenToAFolder() throws {
        let (shoot, record) = try oldShoot()
        let elsewhere = root.appending(path: "Elsewhere/Collages")
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: collages(shoot), withDestinationURL: elsewhere)
        XCTAssertFalse(Collages.ensure(in: shoot, record: record))
        XCTAssertEqual(try names(elsewhere), [])
    }

    func testAPhotoshootWhoseFinalsIsItsOwnFolderGetsNothing() throws {
        let (shoot, record) = try oldShoot(finalsIsTheFolder: true)
        XCTAssertFalse(Collages.ensure(in: shoot, record: record))
        XCTAssertFalse(fm.fileExists(atPath: collages(shoot).path))
    }

    func testOriginalsReadFromThePhotoshootFolderGetNothing() throws {
        let (shoot, record) = try oldShoot()
        var here = record
        here.photoDumpPath = shoot.path
        XCTAssertFalse(Collages.ensure(in: shoot, record: here))
        XCTAssertFalse(fm.fileExists(atPath: collages(shoot).path))
    }

    func testAnEmptyFinalsPathOrAFinalsOutsideTheFolderOrMissingGetsNothing() throws {
        let (shoot, record) = try oldShoot()
        var empty = record
        empty.finalsPath = ""
        XCTAssertFalse(Collages.ensure(in: shoot, record: empty))
        var outside = record
        outside.finalsPath = root.appending(path: "Elsewhere").path
        try fm.createDirectory(atPath: outside.finalsPath, withIntermediateDirectories: true)
        XCTAssertFalse(Collages.ensure(in: shoot, record: outside))
        var missing = record
        missing.finalsPath = shoot.appending(path: "Gone").path
        XCTAssertFalse(Collages.ensure(in: shoot, record: missing), "a Finals that can't be found")
        var sibling = record
        sibling.finalsPath = shoot.path + "-Other/Finals"
        XCTAssertFalse(Collages.ensure(in: shoot, record: sibling), "a folder whose name merely starts the same")
        XCTAssertFalse(fm.fileExists(atPath: collages(shoot).path))
    }

    func testARelinkedPhotoshootGetsNothing() throws {
        let (shoot, record) = try oldShoot()
        var relinked = record
        relinked.previousOriginals = [PhotoshootRecord.PreviousOriginals(path: "/Volumes/Old/Shoot", until: .now)]
        XCTAssertTrue(relinked.originalsRelinked)
        XCTAssertFalse(Collages.ensure(in: shoot, record: relinked))
        XCTAssertFalse(fm.fileExists(atPath: collages(shoot).path))
    }

    func testNoRecordOrAnUnreachableFolderGetsNothingAndNothingAboveIsMade() throws {
        let (_, record) = try oldShoot()
        let bare = root.appending(path: "Studio/No Record")
        try fm.createDirectory(at: bare.appending(path: "Finals"), withIntermediateDirectories: true)
        var bareRecord = record
        bareRecord.finalsPath = bare.appending(path: "Finals").path
        XCTAssertFalse(Collages.ensure(in: bare, record: bareRecord), "only a folder with its photoshoot.json")
        XCTAssertEqual(try names(bare), ["Finals"])
        let offline = root.appending(path: "Offline Drive/Shoot")
        var offlineRecord = record
        offlineRecord.finalsPath = offline.appending(path: "Finals").path
        XCTAssertFalse(Collages.ensure(in: offline, record: offlineRecord))
        XCTAssertFalse(fm.fileExists(atPath: root.appending(path: "Offline Drive").path))
    }
}
