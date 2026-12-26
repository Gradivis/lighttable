//
//  VersionFollowThroughTests.swift
//  LightTableTests
//
//  VC1d: a licence records the version it covers (id and name; none = version 1) and shows it
//  on its line and on the customer page; before and after counts another version as another "after"; Focus Points
//  draw through the shown version's document; the Develop menu's New Version has no key. Every file is in this run's
//  own temporary folder (LightTestRunRoot); nothing here reads the real library.
//

import LightTableKit
import XCTest

@MainActor
final class VersionFollowThroughTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableVC1d/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private var photo: LicencePhoto { LicencePhoto(hash: "0123abcd", path: "/shoot/photos/5DM03933.CR2") }
    private var store: VersionStore { VersionStore(url: folder.appending(path: VersionFile.fileName)) }
    private var settings: URL { folder.appending(path: "settings", directoryHint: .isDirectory) }
    private let customer = LicenceCustomer(kind: LicenceCustomer.client, id: "acme")

    /// Version 1 renamed "Marketplace" and a version 2 named "Agencia"; returns the version 2's id.
    private func twoVersions() throws -> String {
        let made = try store.duplicate(photo, of: VersionFile.mainID, mainEdit: VersionEdit(document: #"{"light":{"exposure":1}}"#))
        try store.rename(photo, VersionFile.mainID, to: "Marketplace")
        try store.rename(photo, made.id, to: "Agencia")
        return made.id
    }

    // MARK: 1. Licences carry the version

    func testANewLicenceRecordsTheShownVersionAndItsNameOnlyOnceTheImageHasVersions() throws {
        let blank = Licence(customer: customer)
        let alone = LicenceVersions(image: store.image(photo), shown: VersionFile.mainID)
        XCTAssertEqual(alone.stamp(blank), blank, "only version 1: nothing recorded, as before versions")
        XCTAssertNil(alone.name(of: blank), "and nothing shown on its line")

        let agencia = try twoVersions()
        let image = store.image(photo)
        let onTwo = LicenceVersions(image: image, shown: agencia).stamp(blank)
        XCTAssertEqual(onTwo.versionID, agencia)
        XCTAssertEqual(onTwo.versionName, "Agencia")
        let onOne = LicenceVersions(image: image, shown: VersionFile.mainID).stamp(blank)
        XCTAssertEqual(onOne.versionID, VersionFile.mainID)
        XCTAssertEqual(onOne.versionName, "Marketplace")
    }

    func testTheVersionIsWrittenAndReadBackAndAnOldLicenceReadsAndStaysAsVersionOne() throws {
        let agencia = try twoVersions()
        let old = Licence(customer: customer, type: "Editorial")
        try LicenceFile.apply(.save(old, photo: photo), in: settings)
        let stamped = LicenceVersions(image: store.image(photo), shown: agencia).stamp(Licence(customer: customer, type: "Commercial"))
        try LicenceFile.apply(.save(stamped, photo: photo), in: settings)

        let read = LicenceFile.read(in: settings).licences(for: photo)
        let first = try XCTUnwrap(read.first { $0.id == old.id })
        XCTAssertEqual(first.versionID, "")
        XCTAssertEqual(first.coveredVersion, VersionFile.mainID, "no version recorded = version 1")
        let second = try XCTUnwrap(read.first { $0.id == stamped.id })
        XCTAssertEqual(second.versionID, agencia)
        XCTAssertEqual(second.versionName, "Agencia")

        let json = try XCTUnwrap(JSONFile.read(LicenceFile.url(in: settings)))
        let list = try XCTUnwrap(((json["photos"] as? [String: Any])?[photo.key] as? [String: Any])?["licences"] as? [[String: Any]])
        XCTAssertNil(list.first { $0["id"] as? String == old.id }?["version"], "an old licence gains no key")
        XCTAssertEqual(list.first { $0["id"] as? String == stamped.id }?["version"] as? [String: String], ["id": agencia, "name": "Agencia"])

        // Saved again with other terms: still no version written for the old one.
        var edited = first
        edited.fee = "200"
        try LicenceFile.apply(.save(edited, photo: photo), in: settings)
        let again = try XCTUnwrap(JSONFile.read(LicenceFile.url(in: settings)))
        let listAgain = try XCTUnwrap(((again["photos"] as? [String: Any])?[photo.key] as? [String: Any])?["licences"] as? [[String: Any]])
        XCTAssertNil(listAgain.first { $0["id"] as? String == old.id }?["version"])
    }

    func testTheLicenceLineNamesTheVersionAsItIsCalledNow() throws {
        let agencia = try twoVersions()
        var licence = LicenceVersions(image: store.image(photo), shown: agencia).stamp(Licence(customer: customer))
        let old = Licence(customer: customer)
        XCTAssertEqual(LicenceVersions(image: store.image(photo), shown: agencia).name(of: licence), "Agencia")
        XCTAssertEqual(LicenceVersions(image: store.image(photo), shown: agencia).name(of: old), "Marketplace",
                       "an old licence covers version 1, named as it is now")

        try store.rename(photo, agencia, to: "Agencia crop")
        XCTAssertEqual(LicenceVersions(image: store.image(photo), shown: agencia).name(of: licence), "Agencia crop")
        try store.delete(photo, agencia)
        XCTAssertEqual(LicenceVersions(image: store.image(photo), shown: VersionFile.mainID).name(of: licence), "Agencia crop",
                       "a deleted version keeps its name")

        // A version the image no longer knows at all: the name recorded with the licence.
        licence.versionID = "gone"
        XCTAssertEqual(LicenceVersions(image: ImageVersions(key: photo.key), shown: VersionFile.mainID).name(of: licence), "Agencia")
        XCTAssertEqual(LicenceWords.version("Agencia"), "Agencia version")
    }

    func testTheCustomerPageShowsTheRecordedVersionAndNothingForAnOldLicence() throws {
        let agencia = try twoVersions()
        let stamped = LicenceVersions(image: store.image(photo), shown: agencia).stamp(Licence(customer: customer, type: "Commercial"))
        XCTAssertEqual(LicenceWords.recordedVersion(stamped), "Agencia version")
        XCTAssertEqual(LicenceWords.recordedVersion(Licence(customer: customer, type: "Editorial")), "")
    }

    func testTheVC1dFixtureReadsWithItsVersionAndARewriteKeepsIt() throws {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/compat", directoryHint: .isDirectory)
        try fm.createDirectory(at: settings, withIntermediateDirectories: true)
        try fm.copyItem(at: fixtures.appending(path: "alpha-vc1d/licences.json"), to: LicenceFile.url(in: settings))
        let sha = "7d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0f1a2b3c4d5e6f7a8b9c0d1e"
        let read = LicenceFile.read(in: settings).licences(for: LicencePhoto(hash: sha, path: "/x"))
        XCTAssertEqual(read.map(\.versionID), ["", "5b8e2c1a-0000-4000-8000-00000000a1c0"])
        XCTAssertEqual(read.map(\.coveredVersion).first, VersionFile.mainID)
        XCTAssertEqual(read.last?.versionName, "Agencia")

        var paid = try XCTUnwrap(read.last)
        paid.paidStatus = "paid"
        try LicenceFile.apply(.save(paid, photo: LicencePhoto(hash: sha, path: "/x")), in: settings)
        let after = LicenceFile.read(in: settings).licences(for: LicencePhoto(hash: sha, path: "/x"))
        XCTAssertEqual(after.last?.versionID, "5b8e2c1a-0000-4000-8000-00000000a1c0")
        XCTAssertEqual(after.last?.versionName, "Agencia")
        XCTAssertTrue(after.last?.isPaid == true)
    }

    // MARK: 2. Before and after: the version on screen is part of the "after"

    func testAnotherVersionOfTheSamePhotoTurnsTheOriginalOffEvenAtTheSameRevision() {
        var model = BeforeAfterModel()
        model.observe(photo: "a", revision: 0, version: VersionFile.mainID)
        model.toggle()
        XCTAssertTrue(model.showsOriginal)
        model.observe(photo: "a", revision: 0, version: VersionFile.mainID)
        XCTAssertTrue(model.showsOriginal, "nothing changed")
        model.observe(photo: "a", revision: 0, version: "v2")
        XCTAssertFalse(model.showsOriginal, "version 2 compares against its own edit")

        // The strip not read yet (nil) is not a change of version.
        model.observe(photo: "b", revision: nil, version: nil)
        model.toggle()
        model.observe(photo: "b", revision: nil, version: "v2")
        XCTAssertTrue(model.showsOriginal)
    }

    // MARK: 3. Focus Points through the shown version

    func testFocusPointsOnADevelopedVersionDrawThroughItsDocumentNotVersionOnes() {
        let developed = OriginalLoupeModel.Source.developed(URL(fileURLWithPath: "/tmp/a.jpg"))
        let one = #"{"crop":{"geometry":{"rect":{"x0":0.1,"y0":0,"x1":0.9,"y1":1}}}}"#
        let two = #"{"crop":{"geometry":{"rect":{"x0":0.3,"y0":0.2,"x1":0.7,"y1":0.8}}}}"#
        func frame(_ version: String?, sidecar: FocusPointsSidecar) -> FocusPointsFrame {
            FocusPointsDisplay.frame(look: .source, source: developed, sessionDocument: nil, sidecar: sidecar, overlaid: false, versionDocument: version)
        }
        XCTAssertEqual(frame(nil, sidecar: FocusPointsSidecar(settings: one)), .edited(one), "version 1: the sidecar's, as before")
        XCTAssertEqual(frame(two, sidecar: FocusPointsSidecar(settings: one)), .edited(two))
        XCTAssertEqual(frame(two, sidecar: FocusPointsSidecar(lightroomCrop: true)), .edited(two),
                       "a version's crop is its own, whatever Lightroom's on version 1")
        // The editing panel's render is already the session's, which is the version's.
        XCTAssertEqual(FocusPointsDisplay.frame(look: .engineRender, source: developed, sessionDocument: two,
                                                sidecar: FocusPointsSidecar(settings: one), overlaid: false, versionDocument: two), .edited(two))
    }

    // MARK: 4. New Version has no key

    func testNewVersionHasNoKey() {
        XCTAssertNil(NewVersionCommand.key, "The user wants no key for New Version; the Develop menu item reads this")
        XCTAssertFalse(VersionStripWords.newVersionHelp.contains("⌘"), "and the strip's + names none")
    }
}
