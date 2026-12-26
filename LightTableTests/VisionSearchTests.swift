//
//  VisionSearchTests.swift
//  LightTableTests
//
//  V4 (slice 9): ⌘F over Vision's labels and the text in the photo, and the people filter, from the
//  Photos section's side: a synthetic analysis.json search cache written here, loaded as the app loads it. No photos.
//

import XCTest

final class VisionSearchTests: XCTestCase {
    private var cache: URL!

    override func setUpWithError() throws {
        let folder = FileManager.default.testTemporaryDirectory.appending(path: "LightTableVisionSearch/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        cache = folder.appending(path: CaptionIndex.fileName)
    }

    private func index(_ json: String) throws -> CaptionIndex {
        try Data(json.utf8).write(to: cache)
        return CaptionIndex.load(cache)
    }

    /// One entry as the app writes it; `vision` is the raw JSON of the caption's vision block, or nil for none.
    private static func entry(_ path: String, description: String = "", keywords: [String] = [], suggested: String? = nil,
                              vision: String?) -> String {
        let words = keywords.map { "\"\($0)\"" }.joined(separator: ",")
        let pending = suggested.map { #","suggested":{"keywords":[{"value":"\#($0)","state":"suggested","model":"fake-1","date":"2026-12-05T10:00:00Z"}]}"# } ?? ""
        let seen = vision.map { #","vision":\#($0)"# } ?? ""
        return #""\#(path)":{"stamp":"1@1","model":"fake-1","vision":1,"caption":{"description":"\#(description)","keywords":[\#(words)]\#(pending)\#(seen)}}"#
    }

    private func library() throws -> CaptionIndex {
        try index(#"{"version":1,"photos":{"# + [
            Self.entry("/S/Finals/Harbour.jpg", description: "Boats in the harbour.", vision: #"{"visionVersion":1,"labels":["harbor"],"people":0}"#),
            Self.entry("/S/Finals/Beach.jpg", vision: #"{"visionVersion":1,"labels":["beach","sky"],"people":2}"#),
            Self.entry("/S/Finals/Dunes.jpg", vision: #"{"visionVersion":1,"labels":["beach","sand"],"people":0}"#),
            Self.entry("/S/Finals/Sign.jpg", vision: #"{"visionVersion":1,"labels":["sign"],"people":1,"text":"OPEN 24 HOURS\nHarbour Café"}"#),
            Self.entry("/S/Finals/Unread.jpg", description: "A beach at dusk.", vision: nil),
        ].joined(separator: ",") + "}}")
    }

    private func hit(_ name: String, suggested: Bool = false, found: CaptionHit.FoundBy? = nil) -> CaptionHit {
        CaptionHit(path: "/S/Finals/\(name)", suggested: suggested, found: found)
    }

    func testTextInThePhotoIsFoundAndMarkedText() throws {
        let found = SuggestionSearch.run("open hours", includeSuggestions: true, in: try library())
        XCTAssertEqual(found.shown, [hit("Sign.jpg", found: .text)])
    }

    func testAVisionLabelIsFoundAndMarkedScene() throws {
        let found = SuggestionSearch.run("sand", includeSuggestions: true, in: try library())
        XCTAssertEqual(found.shown, [hit("Dunes.jpg", found: .scene)])
    }

    func testAcceptedValuesAreSearchedAsBeforeAndComeFirst() throws {
        let found = SuggestionSearch.run("harbour", includeSuggestions: true, in: try library())
        XCTAssertEqual(found.shown, [hit("Harbour.jpg"), hit("Sign.jpg", found: .text)],
                       "his words first and unmarked (the label 'harbor' adds nothing), then the text in the photo")
        XCTAssertEqual(SuggestionSearch.run("dusk", includeSuggestions: true, in: try library()).shown, [hit("Unread.jpg")])
    }

    func testIncludeSuggestionsOffNeverHidesLabelOrTextHits() throws {
        let cache = try index(#"{"version":1,"photos":{"# + [
            Self.entry("/S/Finals/Beach.jpg", vision: #"{"visionVersion":1,"labels":["beach"]}"#),
            Self.entry("/S/Finals/Sign.jpg", vision: #"{"visionVersion":1,"text":"BEACH CLOSED"}"#),
            Self.entry("/S/Finals/Pending.jpg", suggested: "beach", vision: nil),
        ].joined(separator: ",") + "}}")
        let off = SuggestionSearch.run("beach", includeSuggestions: false, in: cache)
        XCTAssertEqual(off.shown, [hit("Beach.jpg", found: .scene), hit("Sign.jpg", found: .text)])
        XCTAssertEqual(off.hiddenSuggested, 1, "only the pending suggestion is left out")
        let on = SuggestionSearch.run("beach", includeSuggestions: true, in: cache)
        XCTAssertEqual(on.shown, [hit("Beach.jpg", found: .scene), hit("Sign.jpg", found: .text), hit("Pending.jpg", suggested: true)])
    }

    func testPeopleFilterNarrowsToWithOrWithoutPeopleAndCountsWhatItLeavesOut() throws {
        let cache = try library()
        XCTAssertEqual(SuggestionSearch.run("beach", includeSuggestions: true, in: cache).shown,
                       [hit("Unread.jpg"), hit("Beach.jpg", found: .scene), hit("Dunes.jpg", found: .scene)], "off: every match")

        let with = SuggestionSearch.run("beach", includeSuggestions: true, people: .with, in: cache)
        XCTAssertEqual(with.shown, [hit("Beach.jpg", found: .scene)])
        XCTAssertEqual(with.hiddenByPeople, 2, "no people, and not yet read by Vision (unknown), are left out")

        let without = SuggestionSearch.run("beach", includeSuggestions: true, people: .without, in: cache)
        XCTAssertEqual(without.shown, [hit("Dunes.jpg", found: .scene)])
        XCTAssertEqual(without.hiddenByPeople, 2)

        let none = SuggestionSearch.run("dusk", includeSuggestions: true, people: .with, in: cache)
        XCTAssertEqual(none.shown, [])
        XCTAssertFalse(none.isEmpty, "the section, and its filter, stay to change it back")
    }

    func testAnOldCacheWithoutVisionStillLoadsAndSearches() throws {
        let old = try index(#"{"version":1,"photos":{"/S/Finals/Old.jpg":{"stamp":"1@1","model":"fake-1","caption":{"description":"A red door.","keywords":["door"],"descriptionSource":"generated","keywordsSource":"generated","model":"fake-1"}}}}"#)
        XCTAssertEqual(old.photos.count, 1, "read, not thrown away for a rebuild")
        XCTAssertNil(old.photos["/S/Finals/Old.jpg"]?.vision)
        XCTAssertEqual(SuggestionSearch.run("red door", includeSuggestions: true, in: old).shown, [hit("Old.jpg")])
        XCTAssertEqual(SuggestionSearch.run("red door", includeSuggestions: true, people: .without, in: old).hiddenByPeople, 1)
    }
}
