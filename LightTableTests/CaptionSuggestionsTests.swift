//
//  CaptionSuggestionsTests.swift
//  LightTableTests
//
//  SG2: the Info panel's Suggested rows, the grid's dot and Has suggestions filter, and ⌘F's
//  suggestion marks, from the views' side. A stand-in describer (never a real model), synthetic JPEGs, all in the test's
//  own temporary folder.
//

import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class CaptionSuggestionsTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var shoot: URL!
    private var finals: URL!

    override func setUpWithError() throws {
        root = fm.testTemporaryDirectory.appending(path: "LightTableSuggestions/\(UUID().uuidString)", directoryHint: .isDirectory)
        shoot = root.appending(path: "Shoot", directoryHint: .isDirectory)
        finals = shoot.appending(path: "Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
    }

    private var places: AnalysisPlaces { AnalysisPlaces(folders: [.init(finals: finals, store: shoot, shoot: shoot)]) }

    private struct Describer: PhotoDescriber {
        let answers: [String: GeneratedCaption]
        var model: String { "fake-1" }
        func unavailable() async -> String? { nil }
        func describe(_ photo: URL) async throws -> GeneratedCaption {
            answers[photo.lastPathComponent] ?? GeneratedCaption(description: "", keywords: [])
        }
    }

    private struct Idle: IdleGate { func waitUntilIdle() async {} }

    /// A finished Analyse Finals pass over the given finals' answers, nothing yet answered.
    private func analysed(_ answers: [String: GeneratedCaption]) async throws -> FinalsCaptions {
        for name in answers.keys.sorted() { try jpeg(name) }
        let run = FinalsCaptions(indexURL: root.appending(path: "Support/analysis.json"), describer: Describer(answers: answers), vision: NoVision(),
                                 gate: Idle(), pause: .zero)
        let places = places
        run.places = { places }
        await run.pass(places: places)
        return run
    }

    @discardableResult
    private func jpeg(_ name: String) throws -> URL {
        let url = finals.appending(path: name)
        let context = try XCTUnwrap(CGContext(data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    private func photo(_ name: String) -> URL { finals.appending(path: name) }

    // MARK: The Suggested rows' buttons

    func testTheRowsButtonsAcceptEditAndDismissAndTheDotGoesWhenNothingIsLeft() async throws {
        let run = try await analysed(["A.jpg": .init(description: "A lake at dusk.", keywords: ["lake", "dusk", "trees"])])
        let a = photo("A.jpg"), actions = SuggestionActions(captions: run, url: a)
        XCTAssertEqual(SuggestionMarks.pending([a], in: run.index), [a], "the tile has its dot")

        try actions.saveEditedDescription(" Dusk at the lake ")
        try actions.accept(.keyword("lake"))
        try actions.dismiss(.keyword("dusk"))

        var caption = run.caption(for: a)
        XCTAssertEqual(caption.description, "Dusk at the lake", "saving the field opened by Edit counts as accepting")
        XCTAssertEqual(caption.descriptionSource, .user)
        XCTAssertEqual(caption.suggested?.description?.state, .edited)
        XCTAssertEqual(caption.keywords, ["lake"])
        XCTAssertEqual(caption.suggested?.keywords.map(\.state), [.accepted, .dismissed, .suggested])
        XCTAssertEqual(SuggestionMarks.pending([a], in: run.index), [a], "trees still waits")

        try actions.accept(.keyword("trees"))
        caption = run.caption(for: a)
        XCTAssertEqual(caption.keywords, ["lake", "trees"])
        XCTAssertEqual(SuggestionMarks.pending([a], in: run.index), [], "answered: no dot")
    }

    func testTheDescriptionsCheckAcceptsItAsItIsAndItsCrossLeavesTheFieldAlone() async throws {
        let run = try await analysed(["A.jpg": .init(description: "A lake at dusk.", keywords: []),
                                      "B.jpg": .init(description: "A boat.", keywords: [])])
        try SuggestionActions(captions: run, url: photo("A.jpg")).accept(.description)
        try SuggestionActions(captions: run, url: photo("B.jpg")).dismiss(.description)
        XCTAssertEqual(run.caption(for: photo("A.jpg")).description, "A lake at dusk.")
        XCTAssertEqual(run.caption(for: photo("A.jpg")).suggested?.description?.state, .accepted)
        XCTAssertEqual(run.caption(for: photo("B.jpg")).description, "")
        XCTAssertNil(run.caption(for: photo("B.jpg")).descriptionSource)
        XCTAssertEqual(run.caption(for: photo("B.jpg")).suggested?.description?.state, .dismissed)
    }

    func testAcceptAllAndTheKeywordRowsCrossAnswerEveryPendingKeywordAtOnce() async throws {
        let run = try await analysed(["A.jpg": .init(description: "", keywords: ["lake", "dusk"]),
                                      "B.jpg": .init(description: "", keywords: ["boat", "sea"])])
        try SuggestionActions(captions: run, url: photo("A.jpg")).acceptAllKeywords()
        try SuggestionActions(captions: run, url: photo("B.jpg")).dismissAllKeywords()
        XCTAssertEqual(run.caption(for: photo("A.jpg")).keywords, ["lake", "dusk"])
        XCTAssertEqual(run.caption(for: photo("B.jpg")).keywords, [])
        XCTAssertEqual(run.caption(for: photo("B.jpg")).suggested?.keywords.map(\.state), [.dismissed, .dismissed])
        XCTAssertEqual(SuggestionMarks.pending([photo("A.jpg"), photo("B.jpg")], in: run.index), [])
    }

    func testEditingTheKeywordsFromTheirSuggestionsAcceptsWhatIsLeftInAndDismissesWhatIsTakenOut() async throws {
        let run = try await analysed(["A.jpg": .init(description: "", keywords: ["lake", "dusk", "water"])])
        let a = photo("A.jpg"), actions = SuggestionActions(captions: run, url: a)
        try run.edit(a, description: nil, keywords: ["mine"])

        let prefill = SuggestionActions.keywordsPrefill(typed: "mine, Lake", pending: ["lake", "dusk", "water"])
        XCTAssertEqual(prefill, "mine, Lake, dusk, water", "what he typed first, then the pending ones not already there")

        try actions.saveEditedKeywords("mine, lake, still water")
        let caption = run.caption(for: a)
        XCTAssertEqual(caption.keywords, ["mine", "lake", "still water"], "the list as he saved it")
        XCTAssertEqual(caption.keywordsSource, .user)
        XCTAssertEqual(caption.suggested?.keywords.map(\.state), [.accepted, .dismissed, .dismissed])
        XCTAssertEqual(caption.suggested?.hasPending, false)
    }

    // MARK: Rows that keep their place

    func testAnAnsweredRowKeepsItsPlaceWithItsAnswerUntilAnotherPhotoIsShown() {
        func item(_ value: String, _ state: Suggested<String>.State = .suggested) -> Suggested<String> {
            Suggested(value: value, state: state, model: "m", date: "2026-12-05T10:00:00Z")
        }
        let first = Suggestions(description: item("A lake."), keywords: [item("lake"), item("dusk"), item("old", .dismissed)])
        let rows = SuggestionRows.shown(kept: nil, now: first)
        XCTAssertEqual(rows?.description?.value, "A lake.")
        XCTAssertEqual(rows?.keywords.map(\.value), ["lake", "dusk"], "one dismissed before is not shown")

        let answered = Suggestions(description: item("A lake.", .accepted), keywords: [item("lake", .dismissed), item("dusk"), item("old", .dismissed)])
        let kept = SuggestionRows.shown(kept: rows, now: answered)
        XCTAssertEqual(kept?.description?.state, .accepted, "still there, with its answer")
        XCTAssertEqual(kept?.keywords.map(\.value), ["lake", "dusk"], "the chips stay in their order")
        XCTAssertEqual(kept?.keywords.map(\.state), [.dismissed, .suggested])

        XCTAssertNil(SuggestionRows.shown(kept: nil, now: Suggestions(description: item("A lake.", .accepted), keywords: [item("lake", .dismissed)])),
                     "shown afresh (another photo, then back): nothing pending, no rows")
        XCTAssertNil(SuggestionRows.shown(kept: nil, now: nil))
    }

    // MARK: Has suggestions filter

    func testHasSuggestionsPassesOnlyPhotosWithOneWaitingAndIsOffByDefault() {
        var filter = PhotoMarksFilter()
        XCTAssertFalse(filter.hasSuggestions)
        XCTAssertTrue(filter.passes(rating: 0, content: [], suggestions: false))
        filter.hasSuggestions = true
        XCTAssertFalse(filter.passes(rating: 0, content: [], suggestions: false))
        XCTAssertTrue(filter.passes(rating: 0, content: [], suggestions: true))
        filter.minRating = 3
        XCTAssertFalse(filter.passes(rating: 2, content: [], suggestions: true), "it narrows the other filters, never widens them")
        XCTAssertNotEqual(filter, PhotoMarksFilter(), "so the hidden-by-filter note offers to clear it")
    }

    // MARK: ⌘F

    func testSearchMarksSuggestionHitsAndIncludeSuggestionsOffCountsWhatItLeavesOut() async throws {
        let run = try await analysed(["A.jpg": .init(description: "Boats.", keywords: []),
                                      "B.jpg": .init(description: "Boats in the harbour.", keywords: ["harbour"])])
        try run.edit(photo("A.jpg"), description: "The harbour at noon", keywords: nil)
        let a = photo("A.jpg").standardizedFileURL.path, b = photo("B.jpg").standardizedFileURL.path

        let on = SuggestionSearch.run("harbour", includeSuggestions: true, in: run.index)
        XCTAssertEqual(on.shown, [CaptionHit(path: a, suggested: false), CaptionHit(path: b, suggested: true)])
        XCTAssertEqual(on.hiddenSuggested, 0)

        let off = SuggestionSearch.run("harbour", includeSuggestions: false, in: run.index)
        XCTAssertEqual(off.shown, [CaptionHit(path: a, suggested: false)])
        XCTAssertEqual(off.hiddenSuggested, 1)

        let onlySuggested = SuggestionSearch.run("boats harbour", includeSuggestions: false, in: run.index)
        XCTAssertEqual(onlySuggested.shown, [])
        XCTAssertFalse(onlySuggested.isEmpty, "the section, and its switch, stay to turn it back on")
        XCTAssertTrue(SuggestionSearch.run("zebra", includeSuggestions: true, in: run.index).isEmpty)
    }
}
