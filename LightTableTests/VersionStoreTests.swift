//
//  VersionStoreTests.swift
//  LightTableTests
//
//  VC1a, from the caller: versions.json in the photoshoot's record folder. New Version
//  duplicates version 1 (the sidecar's edit, given by the caller) or a version 2+ (copied from the file), named
//  "Version N"; rename, soft delete (restorable, never erased), current; a save is a compare-and-swap on the revision;
//  keys this build does not know survive every write; a newer or unreadable file is read only and never written. Every
//  file is in this run's own temporary folder.
//

import LightTableKit
import XCTest

@MainActor
final class VersionStoreTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let photo = LicencePhoto(hash: "0123abcd", path: "/shoot/2026-11-21/5DM03933.CR2")
    private let main = VersionEdit(document: #"{"crop":{"angle":0},"light":{"exposure":1}}"#, neuralStrokes: "[]", superDenoise: #"{"on":false}"#)

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableVC1a/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private var store: VersionStore { VersionStore(url: folder.appending(path: VersionFile.fileName)) }
    private var url: URL { store.url }

    // MARK: Version 1 alone

    func testAnImageWithNoRecordHasOnlyVersionOneNamedMain() {
        let image = store.image(photo)
        XCTAssertEqual(image.ids, [VersionFile.mainID])
        XCTAssertEqual(image.currentID, VersionFile.mainID)
        XCTAssertEqual(image.name(of: VersionFile.mainID), "Main")
        XCTAssertFalse(image.hasVersions)
        XCTAssertFalse(fm.fileExists(atPath: url.path), "reading writes nothing")
    }

    // MARK: Create, duplicate, rename, delete, current

    func testNewVersionDuplicatesVersionOneNamedVersionTwoAndBecomesCurrent() throws {
        let made = try store.duplicate(photo, of: VersionFile.mainID, mainEdit: main, mainLastPreset: LastPreset(id: "p1", name: "Noir"), now: now)
        XCTAssertEqual(made.name, "Version 2")
        XCTAssertEqual(made.basedOn, VersionFile.mainID)
        XCTAssertEqual(made.basedOnName, "Main")
        XCTAssertEqual(made.edit, main)
        XCTAssertEqual(made.revision, 0)
        let image = store.image(photo)
        XCTAssertEqual(image.ids, [VersionFile.mainID, made.id])
        XCTAssertEqual(image.currentID, made.id)
        XCTAssertEqual(image.versions[made.id]?.lastPreset, LastPreset(id: "p1", name: "Noir"))
        XCTAssertEqual(image.paths, [photo.path])
        XCTAssertEqual(JSONFile.read(url)?["version"] as? Int, 1)
    }

    func testTwoOrMoreVersionsDuplicateEachOtherWithTheNextFreeNumber() throws {
        let second = try store.duplicate(photo, of: VersionFile.mainID, mainEdit: main, now: now)
        try store.save(photo, second.id, document: #"{"bw":true}"#, expected: 0, now: now)
        let third = try store.duplicate(photo, of: second.id, now: now)
        XCTAssertEqual(third.name, "Version 3")
        XCTAssertEqual(third.edit.document, #"{"bw":true}"#, "a version 2+ is copied from the file")
        XCTAssertEqual(third.basedOnName, "Version 2")
        let fourth = try store.newFromOriginal(photo, document: #"{"untouched":true}"#, name: "  Agencia ", now: now)
        XCTAssertEqual(fourth.name, "Agencia")
        XCTAssertNil(fourth.basedOn)
        XCTAssertEqual(store.image(photo).ids, [VersionFile.mainID, second.id, third.id, fourth.id])
        XCTAssertThrowsError(try store.duplicate(photo, of: VersionFile.mainID)) { XCTAssertEqual($0 as? VersionStore.Refusal, .missing) }
        XCTAssertThrowsError(try store.newFromOriginal(photo, document: "{}", name: "  ")) { XCTAssertEqual($0 as? VersionStore.Refusal, .emptyName) }
    }

    func testRenamingVersionOneChangesOnlyItsNameInTheRecord() throws {
        let made = try store.duplicate(photo, of: VersionFile.mainID, mainEdit: main, now: now)
        try store.rename(photo, VersionFile.mainID, to: "Marketplace")
        try store.rename(photo, made.id, to: "Agencia")
        let image = store.image(photo)
        XCTAssertEqual(image.mainName, "Marketplace")
        XCTAssertEqual(image.name(of: made.id), "Agencia")
        XCTAssertEqual(image.versions[made.id]?.revision, 0, "a rename is not an edit")
        XCTAssertThrowsError(try store.rename(photo, made.id, to: "")) { XCTAssertEqual($0 as? VersionStore.Refusal, .emptyName) }
    }

    func testDeleteIsSoftKeepsEveryKeyAndMakesVersionOneCurrentAndRestoreBringsItBack() throws {
        let made = try store.duplicate(photo, of: VersionFile.mainID, mainEdit: main, now: now)
        try addUnknownKey(to: made.id)
        try store.delete(photo, made.id, now: now)
        var image = store.image(photo)
        XCTAssertEqual(image.ids, [VersionFile.mainID])
        XCTAssertEqual(image.currentID, VersionFile.mainID)
        XCTAssertEqual(image.deleted[made.id]?.edit, main, "kept whole")
        XCTAssertEqual(image.deleted[made.id]?.deletedAt, now.ISO8601Format())
        XCTAssertEqual(deletedEntry(made.id)?["zzLater"] as? String, "kept", "unknown keys move with it")
        XCTAssertThrowsError(try store.delete(photo, VersionFile.mainID)) { XCTAssertEqual($0 as? VersionStore.Refusal, .mainIsTheSidecar) }
        XCTAssertThrowsError(try store.setCurrent(photo, made.id)) { XCTAssertEqual($0 as? VersionStore.Refusal, .missing) }

        try store.restore(photo, made.id)
        image = store.image(photo)
        XCTAssertEqual(image.ids, [VersionFile.mainID, made.id])
        XCTAssertNil(image.versions[made.id]?.deletedAt)
        XCTAssertTrue(image.deleted.isEmpty)
        try store.setCurrent(photo, made.id)
        XCTAssertEqual(store.image(photo).currentID, made.id)
    }

    // MARK: Compare-and-swap

    func testASaveIsAcceptedOnlyAtTheRevisionItLastSaw() throws {
        let made = try store.duplicate(photo, of: VersionFile.mainID, mainEdit: main, now: now)
        XCTAssertEqual(try store.save(photo, made.id, document: #"{"a":1}"#, expected: 0, now: now), 1)
        let before = try Data(contentsOf: url)
        XCTAssertThrowsError(try store.save(photo, made.id, document: #"{"a":2}"#, expected: 0, now: now)) {
            XCTAssertEqual($0 as? VersionStore.Refusal, .changed)
        }
        XCTAssertEqual(try Data(contentsOf: url), before, "a refused save writes nothing")
        XCTAssertEqual(try store.save(photo, made.id, document: #"{"a":2}"#, neuralStrokes: nil, superDenoise: #"{"on":true}"#, expected: 1, now: now), 2)
        let saved = try store.version(photo, made.id)
        XCTAssertEqual(saved.edit, VersionEdit(document: #"{"a":2}"#, neuralStrokes: "[]", superDenoise: #"{"on":true}"#), "nil strokes are left as they were")
        XCTAssertEqual(saved.modified, now.ISO8601Format())
        try store.delete(photo, made.id)
        XCTAssertThrowsError(try store.save(photo, made.id, document: "{}", expected: 2)) { XCTAssertEqual($0 as? VersionStore.Refusal, .missing) }
    }

    // MARK: Identity

    func testAProvisionalRecordMovesUnderTheHashOnceKnown() throws {
        let provisional = LicencePhoto(path: photo.path)
        let made = try store.duplicate(provisional, of: VersionFile.mainID, mainEdit: main, now: now)
        XCTAssertEqual(store.image(photo).versions[made.id]?.edit, main, "found by its path before the move")
        try store.rename(photo, made.id, to: "Agencia")
        let images = try XCTUnwrap(JSONFile.read(url)?["images"] as? [String: Any])
        XCTAssertEqual(images.keys.sorted(), [photo.key], "moved, not copied")
        XCTAssertEqual(store.image(photo).name(of: made.id), "Agencia")
    }

    // MARK: Where it lives

    func testOnlyAPhotoshootThatHasMovedInGetsAStore() throws {
        XCTAssertThrowsError(try VersionStore.forPhotoshoot(folder)) { XCTAssertEqual($0 as? VersionStore.Refusal, .noPhotoshoot) }
        try Data(#"{"version":1,"id":"shoot-1","name":"Shoot"}"#.utf8).write(to: folder.appending(path: PhotoshootRecord.fileName))
        XCTAssertEqual(try VersionStore.forPhotoshoot(folder).url, folder.appending(path: VersionFile.fileName), "no record store: beside the record")

        let saved = RecordStore.current
        defer { RecordStore.current = saved }
        let records = fm.testTemporaryDirectory.appending(path: "LightTableVC1aRecords/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: records, withIntermediateDirectories: true)
        let recordStore = try RecordStore(root: records)
        RecordStore.current = recordStore
        XCTAssertThrowsError(try VersionStore.forPhotoshoot(folder)) { XCTAssertEqual($0 as? VersionStore.Refusal, .notMovedIn) }
        try fm.createDirectory(at: recordStore.directory(.photoshoot, "shoot-1"), withIntermediateDirectories: true)
        try fm.copyItem(at: folder.appending(path: PhotoshootRecord.fileName),
                        to: recordStore.directory(.photoshoot, "shoot-1").appending(path: PhotoshootRecord.fileName))
        try recordStore.register(RecordStore.Entry(kind: .photoshoot, id: "shoot-1", folders: [Library.pathKey(folder)], migrated: "x", source: folder.path))
        XCTAssertEqual(try VersionStore.forPhotoshoot(folder).url, recordStore.directory(.photoshoot, "shoot-1").appending(path: VersionFile.fileName),
                       "born in the store, never in the shoot folder")
        XCTAssertNotNil(RecordStore.Kind.photoshoot.records[VersionFile.fileName], "mirrored like every other record")
    }

    // MARK: Compatibility

    func testUnknownKeysSurviveEveryWriteAtEveryLevel() throws {
        let made = try store.duplicate(photo, of: VersionFile.mainID, mainEdit: main, now: now)
        var json = try XCTUnwrap(JSONFile.read(url))
        json["zzTop"] = "kept"
        var images = try XCTUnwrap(json["images"] as? [String: Any])
        var image = try XCTUnwrap(images[photo.key] as? [String: Any])
        image["zzImage"] = "kept"
        images[photo.key] = image
        images["another-image"] = ["zzOther": "kept"]
        json["images"] = images
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        try addUnknownKey(to: made.id)

        try store.save(photo, made.id, document: "{}", expected: 0)
        try store.rename(photo, made.id, to: "B&W")
        try store.setCurrent(photo, VersionFile.mainID)
        let after = try XCTUnwrap(JSONFile.read(url))
        XCTAssertEqual(after["zzTop"] as? String, "kept")
        let afterImages = try XCTUnwrap(after["images"] as? [String: Any])
        XCTAssertEqual((afterImages[photo.key] as? [String: Any])?["zzImage"] as? String, "kept")
        XCTAssertEqual((afterImages["another-image"] as? [String: Any])?["zzOther"] as? String, "kept")
        XCTAssertEqual(entry(made.id)?["zzLater"] as? String, "kept")
    }

    func testANewerOrUnreadableFileIsReadOnlyAndNeverWritten() throws {
        for (text, newer) in [(#"{"version":2,"images":{"0123abcd":{"versions":{"v":{"name":"Later","document":"{}"}}}}}"#, true),
                              ("not json", false)] {
            try Data(text.utf8).write(to: url)
            let contents = store.read()
            XCTAssertFalse(contents.writable)
            XCTAssertNotNil(contents.problem)
            if newer { XCTAssertEqual(contents.image(photo).name(of: "v"), "Later", "read as well as this version can") }
            XCTAssertThrowsError(try store.duplicate(photo, of: VersionFile.mainID, mainEdit: main))
            XCTAssertThrowsError(try store.rename(photo, VersionFile.mainID, to: "X"))
            XCTAssertEqual(try Data(contentsOf: url), Data(text.utf8), "byte for byte as it was")
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), [VersionFile.fileName], "nothing written beside it")
        }
    }

    // MARK: Naming and size

    func testAVersionsExportNameIsTheStemAHyphenAndItsNameLowerCasedAndSafe() {
        let raw = URL(fileURLWithPath: "/s/5DM03933.CR2")
        XCTAssertEqual(VersionNaming.exportStem(raw, versionName: nil), "5DM03933")
        XCTAssertEqual(VersionNaming.exportStem(raw, versionName: "Agencia"), "5DM03933-agencia")
        XCTAssertEqual(VersionNaming.exportStem(raw, versionName: "B&W / Heavy"), "5DM03933-b-w-heavy")
        XCTAssertEqual(VersionNaming.exportStem(raw, versionName: "★"), "5DM03933-version")
        XCTAssertEqual(FinalsSync.tokenStem(in: "5dm03933-agencia", longestFirst: ["5dm03933"]), "5dm03933", "FinalsMatch still finds the RAW")
    }

    func testTheLongSideComesFromTheVersionsOwnCropAndTheExportNeverUpscales() {
        let source = CGSize(width: 6000, height: 4000)
        let cropped = #"{"crop":{"geometry":{"rect":{"x0":0.1,"y0":0.2,"x1":0.8,"y1":0.9}}}}"#
        XCTAssertEqual(VersionSizeRule.longSide(document: "{}", source: source), 6000)
        XCTAssertEqual(VersionSizeRule.longSide(document: cropped, source: source), 4200)
        XCTAssertEqual(VersionSizeRule.longSide(document: #"{"orientation":"Rotate90"}"#, source: source), 6000)
        XCTAssertEqual(VersionSizeRule.longSide(document: cropped, source: source, export: ExportSettings(longEdge: 2048)), 2048)
        XCTAssertEqual(VersionSizeRule.longSide(document: cropped, source: source, export: ExportSettings(longEdge: 9000)), 4200)
        XCTAssertNil(VersionSizeRule.longSide(document: "not json", source: source))
    }

    // MARK: VERSIONS-VIEW-MODE: the version bar's Main / Alt view mode (nothing written)

    private func image(_ p: LicencePhoto) -> ImageVersions { store.image(p) }

    /// The fixture: a photo with Main, "Version 2" and BW (Main current), one with Main and "Version 2" (Version 2
    /// current), and one with no alternate.
    private func threePhotos() throws -> (three: LicencePhoto, v2: PhotoVersion, bw: PhotoVersion, two: LicencePhoto, twoV2: PhotoVersion, none: LicencePhoto) {
        let three = photo
        let two = LicencePhoto(hash: "4567efgh", path: "/shoot/2026-11-21/5DM03934.CR2")
        let none = LicencePhoto(hash: "89abijkl", path: "/shoot/2026-11-21/5DM03935.CR2")
        let v2 = try store.duplicate(three, of: VersionFile.mainID, mainEdit: main, now: now)
        let bw = try store.duplicate(three, of: v2.id, name: "BW", now: now)
        try store.setCurrent(three, VersionFile.mainID)
        let twoV2 = try store.duplicate(two, of: VersionFile.mainID, mainEdit: main, now: now)
        return (three, v2, bw, two, twoV2, none)
    }

    func testOffShowsTheStoredCurrentVersion() throws {
        let f = try threePhotos()
        XCTAssertEqual(image(f.three).effectiveID(nil), VersionFile.mainID)
        XCTAssertEqual(image(f.two).effectiveID(nil), f.twoV2.id)
        XCTAssertEqual(image(f.none).effectiveID(nil), VersionFile.mainID)
    }

    func testMainShowsMainEvenWhenTheStoredCurrentIsAnAlternate() throws {
        let f = try threePhotos()
        XCTAssertEqual(image(f.two).currentID, f.twoV2.id)
        XCTAssertEqual(image(f.two).effectiveID(.main), VersionFile.mainID)
        XCTAssertEqual(image(f.three).effectiveID(.main), VersionFile.mainID)
    }

    func testAltShowsTheFirstAlternate() throws {
        let f = try threePhotos()
        XCTAssertEqual(image(f.three).effectiveID(.alt), f.v2.id, "Main, Version 2, BW: Version 2")
        XCTAssertEqual(image(f.two).effectiveID(.alt), f.twoV2.id)
    }

    func testAltKeepsAnAlternatePickedByHand() throws {
        let f = try threePhotos()
        try store.setCurrent(f.three, f.bw.id)
        XCTAssertEqual(image(f.three).firstAlternate, f.v2.id)
        XCTAssertEqual(image(f.three).effectiveID(.alt), f.bw.id, "the stored alternate wins over the first one")
    }

    func testAltOnAPhotoWithNoAlternateShowsMain() throws {
        let f = try threePhotos()
        XCTAssertEqual(image(f.none).effectiveID(.alt), VersionFile.mainID)
        XCTAssertFalse(image(f.none).hasVersions)
    }

    func testDeletingTheFirstAlternateUnderAltShowsTheNextAndLeavesTheStoredCurrentAlone() throws {
        let f = try threePhotos()
        XCTAssertEqual(image(f.three).effectiveID(.alt), f.v2.id)
        try store.delete(f.three, f.v2.id, now: now)
        XCTAssertEqual(image(f.three).effectiveID(.alt), f.bw.id, "the next alternate, with no write of its own")
        XCTAssertEqual(image(f.three).current, VersionFile.mainID, "the stored current is untouched")
        XCTAssertNil(JSONFile.read(url).flatMap { (($0["images"] as? [String: Any])?[f.three.key] as? [String: Any])?["previousCurrent"] })
    }

    func testDeletingTheCurrentVersionGoesToMain() throws {
        let f = try threePhotos()
        try store.delete(f.two, f.twoV2.id, now: now)
        XCTAssertEqual(image(f.two).currentID, VersionFile.mainID)
    }

    func testAPickTheModeWouldHideTurnsTheModeOff() {
        XCTAssertNil(VersionMode.after(picking: "bw", in: .main), "Main hides an alternate: off")
        XCTAssertEqual(VersionMode.after(picking: VersionFile.mainID, in: .main), .main)
        XCTAssertEqual(VersionMode.after(picking: "bw", in: .alt), .alt, "Alt keeps a stored alternate")
        XCTAssertNil(VersionMode.after(picking: VersionFile.mainID, in: .alt), "Alt would show the first alternate over Main: off")
        XCTAssertNil(VersionMode.after(picking: "bw", in: nil))
    }

    func testReorderLeavesTheCurrentVersionAlone() throws {
        let bw = try store.duplicate(photo, of: VersionFile.mainID, mainEdit: main, name: "BW", now: now)
        let warm = try store.duplicate(photo, of: bw.id, name: "Warm", now: now)
        try store.reorder(photo, [warm.id, bw.id])
        XCTAssertEqual(image(photo).currentID, warm.id, "a hand pick is left alone")
        XCTAssertEqual(image(photo).firstAlternate, warm.id)
        try store.reorder(photo, [bw.id, warm.id])
        XCTAssertEqual(image(photo).currentID, warm.id)
        XCTAssertThrowsError(try store.reorder(photo, [warm.id]), "every live version once")
    }

    // MARK: Helpers

    private func entry(_ id: String, list: String = "versions") -> [String: Any]? {
        (((JSONFile.read(url)?["images"] as? [String: Any])?[photo.key] as? [String: Any])?[list] as? [String: Any])?[id] as? [String: Any]
    }

    private func deletedEntry(_ id: String) -> [String: Any]? { entry(id, list: "deleted") }

    private func addUnknownKey(to id: String) throws {
        var json = try XCTUnwrap(JSONFile.read(url))
        var images = try XCTUnwrap(json["images"] as? [String: Any])
        var image = try XCTUnwrap(images[photo.key] as? [String: Any])
        var versions = try XCTUnwrap(image["versions"] as? [String: Any])
        var version = try XCTUnwrap(versions[id] as? [String: Any])
        version["zzLater"] = "kept"
        versions[id] = version
        image["versions"] = versions
        images[photo.key] = image
        json["images"] = images
        try JSONSerialization.data(withJSONObject: json).write(to: url)
    }
}
