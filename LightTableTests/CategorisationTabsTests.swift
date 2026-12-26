//
//  CategorisationTabsTests.swift
//  LightTableTests
//
//  DK3: the tab row on each side (Originals: Originals, Culled Photoshoot, Decide Later, Rejected; Edits: All Edits,
//  Final Selection), Rejected left out of every tab, count and filter but its own, the Unedited Picks filter in the grid
//  and the strip, and the count behind Export Final Selection's warning. Synthetic names only.
//

import LightTableKit
import XCTest

final class CategorisationTabsTests: XCTestCase {
    private let folder = URL(fileURLWithPath: "/Users/Shared/dk3-\(UUID().uuidString)/Originals", isDirectory: true)
    private let names = ["A.CR3", "B.CR3", "C.CR3", "D.CR3", "E.CR3", "F.CR3"]
    /// A undecided, B 1 star, C 2 stars, D 3 stars, E 5 stars, F 4 stars and Rejected (a stale rating left on it).
    private let ratings = ["B.CR3": 1, "C.CR3": 2, "D.CR3": 3, "E.CR3": 5, "F.CR3": 4]
    private let rejected: Set<String> = ["F.CR3"]
    private var files: [URL] { names.map { folder.appending(path: $0) } }

    private func shown(_ filter: OriginalsFilter) -> [String] {
        filter.apply(files, in: folder, picks: Set(names), flags: rejected, notExported: Set(names), ratings: ratings).map(\.lastPathComponent)
    }

    func testEachSideOffersItsOwnTabsInOrder() {
        XCTAssertEqual(OriginalsFilter.tabs(.originals), [.all, .keepers, .decideLater, .flagged])
        XCTAssertEqual(OriginalsFilter.tabs(.finals), [.all], "BATCH4: no Final Selection tab, every file in Finals is final")
        XCTAssertEqual(OriginalsFilter.tabs(.originals).map { $0.label(flagged: 2, stage: .editing) },
                       ["Originals", "Culled Photoshoot", "Decide Later", "Rejected (2)"])
        XCTAssertEqual(OriginalsFilter.tabs(.finals).map { $0.label(flagged: 0, stage: .finals) }, ["All Edits"])
    }

    func testNotExportedYetIsKeptButOfferedOnNeitherSide() {
        XCTAssertFalse(OriginalsFilter.tabs(.originals).contains(.notExported))
        XCTAssertFalse(OriginalsFilter.tabs(.finals).contains(.notExported))
        XCTAssertEqual(OriginalsFilter.notExported.label, "Not exported yet")
        XCTAssertEqual(OriginalsFilter.notExported.rawValue, "notExported", "the stored value is unchanged")
    }

    func testDecideLaterIsOneAndTwoStarsAndCulledIsThreeToFive() {
        XCTAssertEqual(shown(.decideLater), ["B.CR3", "C.CR3"])
        XCTAssertEqual(shown(.keepers), ["D.CR3", "E.CR3"])
        XCTAssertEqual(shown(.all), ["A.CR3", "B.CR3", "C.CR3", "D.CR3", "E.CR3"])
    }

    func testRejectedIsInNoTabButItsOwn() {
        for filter in OriginalsFilter.allCases where filter != .flagged {
            XCTAssertFalse(shown(filter).contains("F.CR3"), "\(filter)")
        }
        XCTAssertEqual(shown(.flagged), ["F.CR3"])
        XCTAssertEqual(OriginalsFilter.missingShown(.decideLater, files, in: folder, picks: ["Z.CR3"], flags: []), [])
    }

    func testSwitchingSideFallsBackToTheFirstTabWhenTheFilterIsNotOfferedThere() {
        XCTAssertEqual(OriginalsFilter.onSwitch(.keepers, to: .finals), .all)
        XCTAssertEqual(OriginalsFilter.onSwitch(.flagged, to: .finals), .all)
        XCTAssertEqual(OriginalsFilter.onSwitch(.picked, to: .originals), .all)
        XCTAssertEqual(OriginalsFilter.onSwitch(.notExported, to: .originals), .all)
        XCTAssertEqual(OriginalsFilter.onSwitch(.picked, to: .finals), .all, "BATCH4: Final Selection is no longer a Finals tab")
        XCTAssertEqual(OriginalsFilter.onSwitch(.decideLater, to: .originals), .decideLater)
    }

    func testAResumedPlaceNeverOpensOnATabTheSideDoesNotOffer() {
        var notes: [String] = []
        var place = ResumePlace(screen: "photoshoot")
        place.side = PhotoshootSide.finals.rawValue
        place.filter = OriginalsFilter.keepers.rawValue
        XCTAssertEqual(ShootResume(place, versioned: false, notes: &notes).filter, .all)
        place.side = PhotoshootSide.originals.rawValue
        place.filter = OriginalsFilter.notExported.rawValue
        XCTAssertEqual(ShootResume(place, versioned: false, notes: &notes).filter, .all)
        place.filter = OriginalsFilter.decideLater.rawValue
        XCTAssertEqual(ShootResume(place, versioned: false, notes: &notes).filter, .decideLater)
    }

    func testTheSidesAreCalledOriginalsAndEdits() {
        XCTAssertEqual(PhotoshootSide.originals.title, "Originals")
        XCTAssertEqual(PhotoshootSide.finals.title, "Edits")
        XCTAssertEqual(PhotoshootSide.finals.rawValue, "finals", "the stored side is unchanged")
        XCTAssertEqual(PickStage.finals.label, "Selected as final", "picks.json's stage label is unchanged")
    }

    // MARK: Unedited Picks

    private func matching(_ matched: [String: String]) -> FinalsMatching { FinalsMatching(matched: matched) }

    func testUneditedPicksArePicksWithNoFinalOfTheirPhotoAndNeverRejected() {
        let m = matching(["A.jpg": "A.CR3", "C-2.jpg": "c.jpg"])
        let picked: Set<String> = ["A.CR3", "B.CR3", "C.CR3", "F.CR3"]
        XCTAssertEqual(UneditedPicks.keys(picked: picked, matching: m, rejected: rejected), ["B.CR3"],
                       "C.CR3 has a final through its camera JPEG (same photo); F is Rejected")
        XCTAssertEqual(UneditedPicks.keys(picked: [], matching: m, rejected: []), [])
    }

    func testTheGridsUneditedPicksFilterWorksWithTheOtherFilters() {
        let keys = names
        var inputs = ShownInputs(files: files, folder: folder, filter: .all, picks: [], flags: rejected, notExported: [],
                                 ratings: ratings, content: [:], licensed: [], pending: [], marksFilter: PhotoMarksFilter(),
                                 cullFilter: CullFilter(), cullMarks: CullMarks(), cullHints: false, photoSort: .initial, scores: [:],
                                 uneditedPicks: ["B.CR3", "D.CR3", "E.CR3"])
        XCTAssertEqual(ShownList.compute(inputs).count, keys.count - 1)
        inputs.marksFilter.uneditedPicks = true
        XCTAssertEqual(ShownList.compute(inputs).map(\.lastPathComponent), ["B.CR3", "D.CR3", "E.CR3"])
        inputs.filter = .keepers
        XCTAssertEqual(ShownList.compute(inputs).map(\.lastPathComponent), ["D.CR3", "E.CR3"])
        inputs.marksFilter.minRating = 5
        XCTAssertEqual(ShownList.compute(inputs).map(\.lastPathComponent), ["E.CR3"])
        XCTAssertTrue(PhotoMarksFilter(uneditedPicks: true) != PhotoMarksFilter(), "the hidden-by-filter note counts it")
    }

    func testTheStripsUneditedPicksFilter() {
        typealias Facts = FilmstripFilter.Facts
        let filter = FilmstripFilter(uneditedPicksOnly: true)
        XCTAssertTrue(filter.isActive)
        let table = ["a": Facts(uneditedPick: true), "c": Facts(quality: 4, uneditedPick: true), "d": Facts(quality: 4)]
        XCTAssertEqual(filter.matching(keys: ["a", "b", "c", "d"]) { table[$0] ?? Facts() }, ["a", "c"])
        var both = filter
        both.minQuality = 3
        XCTAssertEqual(both.matching(keys: ["a", "b", "c", "d"]) { table[$0] ?? Facts() }, ["c"])
    }

    func testTheUneditedPicksLabelCarriesItsCount() {
        XCTAssertEqual(UneditedPicks.label(3), "Unedited Picks (3)")
        XCTAssertEqual(UneditedPicks.label(0), "Unedited Picks (0)")
    }

    // MARK: Export Final Selection

    func testTheWarningCountsTheUneditedPicksOfAllAndIsSkippedWithNone() {
        let warning = FinalSelectionExport.warning(unedited: 2, total: 7)
        XCTAssertEqual(warning?.title, "2 unedited finals, proceed?")
        XCTAssertEqual(warning?.detail.contains("2 of the 7"), true)
        XCTAssertEqual(FinalSelectionExport.warning(unedited: 1, total: 1)?.title, "1 unedited final, proceed?")
        XCTAssertNil(FinalSelectionExport.warning(unedited: 0, total: 7), "none unedited: exports straight away")
        XCTAssertNil(FinalSelectionExport.warning(unedited: 0, total: 0))
    }

    func testTheExportTakesThePicksThatAreThereLeavingRejectedOut() {
        let there: Set<String> = ["A.CR3", "B.CR3", "F.CR3"]
        let files = FinalSelectionExport.files(picked: ["B.CR3", "A.CR3", "F.CR3", "Gone.CR3"], rejected: rejected, in: folder,
                                               exists: { there.contains($0.lastPathComponent) })
        XCTAssertEqual(files.map(\.lastPathComponent), ["A.CR3", "B.CR3"])
    }

    // MARK: Export Final Selection: picks that already have an edit

    private func urls(_ keys: [String]) -> [URL] { keys.map { folder.appending(path: $0) } }

    func testWithNoExistingEditsOnlyTheUneditedPicksAreExportedAfterTheWarning() {
        var flow = FinalSelectionFlow(unedited: urls(["A.CR3", "B.CR3"]), edited: [])
        XCTAssertEqual(flow.step, .warning)
        flow.proceed()
        XCTAssertEqual(flow.step, .export(urls(["A.CR3", "B.CR3"])))
        XCTAssertFalse(flow.retiring)
    }

    func testCancelAtTheWarningExportsNothing() {
        var flow = FinalSelectionFlow(unedited: urls(["A.CR3"]), edited: urls(["D.CR3"]))
        flow.cancel()
        XCTAssertEqual(flow.step, .done)
        flow.choose(.overwrite)
        XCTAssertEqual(flow.step, .done, "nothing is asked or exported after a cancel")
    }

    func testExistingEditsAreAskedAboutOnceAfterTheUneditedOnes() {
        var flow = FinalSelectionFlow(unedited: urls(["A.CR3"]), edited: urls(["D.CR3", "E.CR3"]))
        flow.proceed()
        XCTAssertEqual(flow.step, .existing)
        XCTAssertEqual(FinalSelectionExport.existingQuestion(2), "2 picks already have an edit")
        XCTAssertEqual(FinalSelectionExport.existingQuestion(1), "1 pick already has an edit")
        XCTAssertEqual(ExistingEdits.allCases, [.skip, .secondCopy, .overwrite], "Skip first, the default")
        XCTAssertEqual(ExistingEdits.allCases.map(\.label), ["Skip", "Save as second copy", "Overwrite"])
    }

    func testSkipExportsOnlyTheUneditedPicks() {
        var flow = FinalSelectionFlow(unedited: urls(["A.CR3"]), edited: urls(["D.CR3"]))
        flow.proceed()
        flow.choose(.skip)
        XCTAssertEqual(flow.step, .export(urls(["A.CR3"])))
        XCTAssertFalse(flow.retiring)
    }

    func testSecondCopyExportsEveryPickAndMovesNothing() {
        var flow = FinalSelectionFlow(unedited: urls(["A.CR3"]), edited: urls(["D.CR3"]))
        flow.proceed()
        flow.choose(.secondCopy)
        XCTAssertEqual(flow.step, .export(urls(["A.CR3", "D.CR3"])))
        XCTAssertFalse(flow.retiring)
    }

    func testOverwriteExportsEveryPickAfterMovingTheOldEdits() {
        var flow = FinalSelectionFlow(unedited: [], edited: urls(["D.CR3"]))
        XCTAssertEqual(flow.step, .existing, "no warning when every pick has an edit")
        flow.choose(.overwrite)
        XCTAssertEqual(flow.step, .export(urls(["D.CR3"])))
        XCTAssertTrue(flow.retiring)
    }

    func testSkipWithOnlyEditedPicksExportsNothing() {
        var flow = FinalSelectionFlow(unedited: [], edited: urls(["D.CR3"]))
        flow.choose(.skip)
        XCTAssertEqual(flow.step, .done)
        XCTAssertEqual(FinalSelectionFlow(unedited: [], edited: []).step, .done)
    }

    func testThePicksSplitIntoUneditedAndEdited() {
        let split = FinalSelectionExport.split(urls(["A.CR3", "B.CR3", "D.CR3"]), in: folder, unedited: ["B.CR3"])
        XCTAssertEqual(split.unedited, urls(["B.CR3"]))
        XCTAssertEqual(split.edited, urls(["A.CR3", "D.CR3"]))
    }

    func testTheEditsAPickHasAreEveryFinalOfItsPhoto() {
        let m = matching(["D.jpg": "D.CR3", "D-2.jpg": "d.jpg", "E.jpg": "E.CR3"])
        XCTAssertEqual(FinalSelectionExport.edits(of: ["D.CR3"], matching: m), ["D-2.jpg", "D.jpg"])
    }

    func testOverwriteMovesTheOldEditIntoHistoricalEditsNeverDeletingIt() throws {
        let shoot = FileManager.default.temporaryDirectory.appending(path: "dk3-overwrite-\(UUID().uuidString)", directoryHint: .isDirectory)
        let finals = shoot.appending(path: "Finals", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: finals, withIntermediateDirectories: true)
        try Data("old edit".utf8).write(to: finals.appending(path: "D.jpg"))
        try Data("other".utf8).write(to: finals.appending(path: "E.jpg"))
        try FinalSelectionExport.retire(["D.jpg"], finalsFolder: finals, shootFolder: shoot)
        XCTAssertFalse(FileManager.default.fileExists(atPath: finals.appending(path: "D.jpg").path), "the name is free for the new export")
        let kept = HistoricalEdits.folder(in: shoot).appending(path: "D.jpg")
        XCTAssertEqual(try String(contentsOf: kept, encoding: .utf8), "old edit")
        XCTAssertTrue(FileManager.default.fileExists(atPath: finals.appending(path: "E.jpg").path))
    }
}
