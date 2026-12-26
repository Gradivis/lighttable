//
//  ContentFlagsSidecarTests.swift
//  LightTableTests
//
//  Per-photo content flags in the gallery sidecar: `photos.<key>.flags`, a
//  list of flag names, and `photos.<key>.content`, the highest level, derived. Additive, still contract version 1.
//  Fake galleries in a temporary folder only; nothing is deleted.
//

import XCTest

@MainActor
final class ContentFlagsSidecarTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/compat", directoryHint: .isDirectory)

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableContentFlags/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    // MARK: Helpers

    private func cf5Store() -> CredentialStore { CredentialStore(keys: KeyStore.memory().store, legacyFile: nil) }

    /// A Finals folder holding a gallery.json with these photo entries and any extra top-level keys.
    private func cf5Gallery(_ photos: [String: Any], extra: [String: Any] = [:]) throws -> URL {
        let folder = root.appending(path: "G\(UUID().uuidString.prefix(6))/Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var json: [String: Any] = ["contract_version": 1, "id": "cf5-\(UUID().uuidString)", "name": "Flags", "type": "portfolio", "photos": photos]
        json.merge(extra) { _, new in new }
        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: folder.appending(path: Gallery.sidecarName))
        return folder
    }

    private func cf5Fixture(_ name: String) throws -> URL {
        let folder = root.appending(path: "\(name)/Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.copyItem(at: fixtures.appending(path: "\(name)/gallery.json"), to: folder.appending(path: Gallery.sidecarName))
        return folder
    }

    private func cf5Read(_ folder: URL) throws -> [String: Any] {
        try XCTUnwrap(JSONFile.read(folder.appending(path: Gallery.sidecarName)))
    }

    private func cf5Entry(_ folder: URL, _ key: String) throws -> [String: Any]? {
        (try cf5Read(folder)["photos"] as? [String: Any])?[key] as? [String: Any]
    }

    private func cf5Same(_ a: Any?, _ b: Any?, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        switch (a, b) {
        case (nil, nil): return
        case let (a?, b?): XCTAssertTrue(NSArray(array: [a]).isEqual(to: [b]), "\(message): \(a) is not \(b)", file: file, line: line)
        default: XCTFail("\(message): \(String(describing: a)) is not \(String(describing: b))", file: file, line: line)
        }
    }

    private func cf5WithoutUpdated(_ json: [String: Any]) -> [String: Any] {
        json.filter { $0.key != "updated" }
    }

    // MARK: The highest level

    func testTheHighestLevelIsTheGreatestKnownFlagAndUnknownOnesAreIgnored() {
        XCTAssertNil(ContentFlag.highest([]))
        XCTAssertNil(ContentFlag.highest(["later-flag"]))
        XCTAssertEqual(ContentFlag.highest(["nudity"]), .nudity)
        XCTAssertEqual(ContentFlag.highest(["explicit", "nudity"]), .explicit)
        XCTAssertEqual(ContentFlag.highest(["nudity", "later-flag", "sexual"]), .sexual)
    }

    // MARK: Reading

    func testFlagsAreReadFromTheSidecar() throws {
        let folder = try cf5Gallery(["A.jpg": ["flags": ["nudity", "sexual"], "content": "sexual"], "B.jpg": ["rating": 2]])
        let g = Gallery(folder: folder, scan: false)
        XCTAssertEqual(g.mark("A.jpg").contentFlags, ["nudity", "sexual"])
        XCTAssertEqual(g.mark("B.jpg").contentFlags, [])
    }

    func testAFlagThisVersionDoesNotKnowIsReadCountsAndIsKeptOnAWrite() throws {
        let folder = try cf5Gallery(["A.jpg": ["flags": ["later-flag", 7]], "B.jpg": ["flags": ["later-flag"]]])
        let g = Gallery(folder: folder, scan: false)
        XCTAssertEqual(g.mark("A.jpg").contentFlags, ["later-flag"], "a value that is not a string is not a flag")
        XCTAssertFalse(g.mark("B.jpg").isEmpty, "an unknown flag counts as a flag")
        g.setContentFlag(.nudity, true, for: ["A.jpg"])
        g.save(credentials: cf5Store())
        cf5Same(try cf5Entry(folder, "A.jpg")?["flags"], ["later-flag", 7, "nudity"], "unknown values kept, in place")
        XCTAssertEqual(try cf5Entry(folder, "A.jpg")?["content"] as? String, "nudity")
        cf5Same(try cf5Entry(folder, "B.jpg"), ["flags": ["later-flag"]], "an entry not changed is left as it is")
    }

    func testAHandSetContentWithNoFlagsAndOneOfAnotherKindSurviveAnUnrelatedWrite() throws {
        let photos: [String: Any] = [
            "Hand.jpg": ["content": "sexual"],
            "Other.jpg": ["content": ["by": "another tool"], "rating": 3],
            "Odd.jpg": ["flags": 7, "content": "explicit"],
            "Rated.jpg": ["rating": 1],
        ]
        let folder = try cf5Gallery(photos)
        let g = Gallery(folder: folder, scan: false)
        XCTAssertEqual(g.mark("Hand.jpg").contentFlags, [], "a single content is not a flag")
        XCTAssertEqual(g.mark("Odd.jpg").contentFlags, [])
        g.setRating(5, for: ["Rated.jpg"])
        g.save(credentials: cf5Store())
        for key in ["Hand.jpg", "Other.jpg", "Odd.jpg"] {
            cf5Same(try cf5Entry(folder, key), photos[key], "\(key) untouched")
        }
        XCTAssertEqual(try cf5Entry(folder, "Rated.jpg")?["rating"] as? Int, 5)
    }

    /// The first-write path (`merged(into:)` straight, no diff against a last-saved copy) must leave a hand-set
    /// `content` and a `flags` of another kind alone when no flag was changed here.
    func testMergingDirectlyLeavesAHandSetContentAndAnOddFlagsValueAlone() throws {
        let photos: [String: Any] = [
            "Hand.jpg": ["content": "sexual"],
            "Odd.jpg": ["flags": 7, "content": "explicit"],
        ]
        let folder = try cf5Gallery(photos)
        let g = Gallery(folder: folder, scan: false)
        let merged = g.merged(into: try cf5Read(folder))
        let entries = merged["photos"] as? [String: Any]
        cf5Same(entries?["Hand.jpg"], photos["Hand.jpg"], "Hand.jpg kept by a direct merge")
        cf5Same(entries?["Odd.jpg"], photos["Odd.jpg"], "Odd.jpg kept by a direct merge")
    }

    // MARK: Writing

    func testSettingSeveralFlagsWritesTheListAndTheHighestLevel() throws {
        let folder = try cf5Gallery(["A.jpg": ["rating": 2], "B.jpg": ["content": "nudity"]])
        let g = Gallery(folder: folder, scan: false)
        g.setContentFlag(.nudity, true, for: ["A.jpg", "B.jpg"])
        g.setContentFlag(.explicit, true, for: ["A.jpg"])
        g.setContentFlag(.sexual, true, for: ["A.jpg"])
        g.setContentFlag(.sexual, true, for: ["A.jpg"])
        g.save(credentials: cf5Store())
        cf5Same(try cf5Entry(folder, "A.jpg"), ["rating": 2, "flags": ["nudity", "explicit", "sexual"], "content": "explicit"], "A")
        cf5Same(try cf5Entry(folder, "B.jpg"), ["flags": ["nudity"], "content": "nudity"], "B")
    }

    func testClearingOneFlagRewritesTheHighestLevel() throws {
        let folder = try cf5Gallery(["A.jpg": ["flags": ["nudity", "explicit"], "content": "explicit"]])
        let g = Gallery(folder: folder, scan: false)
        g.setContentFlag(.explicit, false, for: ["A.jpg"])
        g.save(credentials: cf5Store())
        cf5Same(try cf5Entry(folder, "A.jpg"), ["flags": ["nudity"], "content": "nudity"], "A")
    }

    func testOnlyUnknownFlagsLeftRemovesTheDerivedContent() throws {
        let folder = try cf5Gallery(["A.jpg": ["flags": ["sexual", "later-flag"], "content": "sexual"]])
        let g = Gallery(folder: folder, scan: false)
        g.setContentFlag(.sexual, false, for: ["A.jpg"])
        g.save(credentials: cf5Store())
        cf5Same(try cf5Entry(folder, "A.jpg"), ["flags": ["later-flag"]], "no known level, so no content")
    }

    func testClearingEveryFlagRemovesBothKeysAndAnEntryWithOtherKeysStays() throws {
        let folder = try cf5Gallery([
            "Kept.jpg": ["flags": ["nudity"], "content": "nudity", "rating": 2, "zzLater": ["at": "entry"]],
            "Gone.jpg": ["flags": ["sexual", "nudity"], "content": "sexual"],
        ])
        let g = Gallery(folder: folder, scan: false)
        g.setContentFlag(.nudity, false, for: ["Kept.jpg", "Gone.jpg"])
        g.setContentFlag(.sexual, false, for: ["Gone.jpg"])
        XCTAssertTrue(g.mark("Gone.jpg").isEmpty)
        g.save(credentials: cf5Store())
        cf5Same(try cf5Entry(folder, "Kept.jpg"), ["rating": 2, "zzLater": ["at": "entry"]], "flags and content gone, the rest kept")
        XCTAssertNil(try cf5Entry(folder, "Gone.jpg"), "an entry with nothing left is removed")
    }

    func testAFlagsWriteKeepsEveryUnknownTopLevelAndPerPhotoKey() throws {
        let later: [String: Any] = ["at": "top", "list": [1, "two", ["three": 3]]]
        let folder = try cf5Gallery(["A.jpg": ["zzPhoto": ["deep": [true, 2.5]], "rating": 3]], extra: ["zzFuture": later, "zzNumber": 42])
        let g = Gallery(folder: folder, scan: false)
        g.setContentFlag(.sexual, true, for: ["A.jpg"])
        g.save(credentials: cf5Store())
        let out = try cf5Read(folder)
        cf5Same(out["zzFuture"], later, "top-level object kept")
        XCTAssertEqual(out["zzNumber"] as? Int, 42)
        cf5Same(try cf5Entry(folder, "A.jpg"), ["zzPhoto": ["deep": [true, 2.5]], "rating": 3, "flags": ["sexual"], "content": "sexual"], "A")
    }

    // MARK: Compatibility

    func testAnOlderBuildsSidecarWithNoFlagsRoundTripsUnchanged() throws {
        let folder = try cf5Fixture("alpha56")
        let before = try cf5Read(folder)
        let g = Gallery(folder: folder, scan: false)
        XCTAssertEqual(g.mark("IMG_0001.jpg").contentFlags, [])
        g.save(credentials: cf5Store())
        cf5Same(cf5WithoutUpdated(try cf5Read(folder)), cf5WithoutUpdated(before), "every field as it was")
    }

    func testTheContentFlagsFixtureReadsAndRoundTripsUnchanged() throws {
        let folder = try cf5Fixture("alpha-contentflags")
        let before = try cf5Read(folder)
        let g = Gallery(folder: folder, scan: false)
        XCTAssertEqual(g.mark("IMG_0001.jpg").contentFlags, ["nudity", "sexual"])
        XCTAssertEqual(g.mark("IMG_0001.jpg").rating, 4)
        XCTAssertEqual(g.mark("IMG_0002.jpg").contentFlags, ["explicit", "later-flag"])
        g.save(credentials: cf5Store())
        cf5Same(cf5WithoutUpdated(try cf5Read(folder)), cf5WithoutUpdated(before), "every field as it was")
    }

    /// The migration: alpha 56's gallery.json (no flags) read, a flag set, written: only that entry gains `flags` and
    /// `content`; every other field and the rating are kept.
    func testAnOlderSidecarGainsOnlyFlagsAndContentWhenAFlagIsSet() throws {
        let folder = try cf5Fixture("alpha56")
        let before = try cf5Read(folder)
        let g = Gallery(folder: folder, scan: false)
        g.setContentFlag(.explicit, true, for: ["IMG_0001.jpg"])
        g.save(credentials: cf5Store())
        var expected = cf5WithoutUpdated(before)
        expected["photos"] = ["IMG_0001.jpg": ["rating": 4, "flags": ["explicit"], "content": "explicit"]]
        cf5Same(cf5WithoutUpdated(try cf5Read(folder)), expected, "only the new keys added")
        XCTAssertEqual(Gallery(folder: folder, scan: false).mark("IMG_0001.jpg").contentFlags, ["explicit"], "read back")
    }
}
