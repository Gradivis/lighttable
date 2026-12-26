//
//  HistoricalEditsTests.swift
//  LightTableTests
//
//  HE1, from the caller: a photoshoot's Historical Edits folder beside Finals. Its files are not
//  current finals (the Finals listing, matching, the gallery's scan and Analyse Finals never see them), stay searchable
//  from what is already known of them, keep their licences (the original's hash), and move only by the explicit
//  action, which refuses any clash whole. Everything is in this run's own temporary folder (LightTestRunRoot), with a
//  stand-in describer (never a real model).
//

import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class HistoricalEditsTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var shoot: URL!
    private var finals: URL!
    private var workbench: URL!
    private var historical: URL { HistoricalEdits.folder(in: shoot) }
    private let sha = String(repeating: "ab", count: 32)

    override func setUpWithError() throws {
        root = fm.testTemporaryDirectory.appending(path: "LightTableHE1/\(UUID().uuidString)", directoryHint: .isDirectory)
        shoot = root.appending(path: "Shoot", directoryHint: .isDirectory)
        finals = shoot.appending(path: "Finals", directoryHint: .isDirectory)
        workbench = root.appending(path: "Workbench", directoryHint: .isDirectory)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
        try fm.createDirectory(at: workbench.appending(path: "2026-11-14"), withIntermediateDirectories: true)
        // Two originals; IMG_0001's hash is recorded, so its final is known by it.
        for name in ["IMG_0001.CR2", "IMG_0002.CR2"] { try Data("raw \(name)".utf8).write(to: workbench.appending(path: "2026-11-14/" + name)) }
        try JSONSerialization.data(withJSONObject: ["version": 1, "originals": ["2026-11-14/IMG_0001.CR2": ["sha256": sha, "size": 1]]])
            .write(to: shoot.appending(path: OriginalsIndex.fileName))
        try jpeg(finals.appending(path: "IMG_0001.jpg"))
        try Data("<x:xmpmeta/>".utf8).write(to: finals.appending(path: "IMG_0001.xmp"))
        try jpeg(finals.appending(path: "IMG_0002.jpg"))
    }

    private func jpeg(_ url: URL) throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private func names(_ folder: URL) -> [String] {
        ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    private func retire(_ names: String...) throws {
        try HistoricalEdits.retire(names.map { finals.appending(path: $0) }, finalsFolder: finals, shootFolder: shoot)
    }

    // MARK: Stand-ins

    private final class Describer: PhotoDescriber, @unchecked Sendable {
        let model = "fake-he1"
        private let lock = NSLock()
        private var asked: [String] = []
        var calls: [String] { lock.withLock { asked } }
        func unavailable() async -> String? { nil }
        func describe(_ photo: URL) async throws -> GeneratedCaption {
            lock.withLock { asked.append(photo.lastPathComponent) }
            return GeneratedCaption(description: "A photo.", keywords: ["photo"])
        }
    }

    private struct Idle: IdleGate { func waitUntilIdle() async {} }

    private var places: AnalysisPlaces {
        AnalysisPlaces(folders: [.init(finals: finals, store: shoot, shoot: shoot, historical: historical)])
    }

    private func captions(_ describer: Describer) -> FinalsCaptions {
        let run = FinalsCaptions(indexURL: root.appending(path: "Support/analysis.json"), describer: describer, vision: NoVision(), gate: Idle(), pause: .zero)
        let places = places
        run.places = { places }
        return run
    }

    // MARK: Not current finals

    func testAHistoricalFinalIsNotAmongTheCurrentFinalsTheGalleryOrMatching() throws {
        try retire("IMG_0001.jpg")

        XCTAssertEqual(Originals.list(finals.path).files.map(\.lastPathComponent), ["IMG_0002.jpg"], "the Finals side lists the current final only")
        XCTAssertEqual(FinalsCaptions.finals(in: [finals]).map(\.lastPathComponent), ["IMG_0002.jpg"], "Analyse Finals' list")
        XCTAssertEqual(FolderScan.photos(in: finals).map(\.id), ["IMG_0002.jpg"], "the gallery, delivery and publishing scan")
        XCTAssertEqual(Array(FinalsSync.statuses(finalsFolder: finals, workingCopy: workbench, records: [:]).keys), ["IMG_0002.jpg"])
        XCTAssertEqual(HistoricalEdits.items(in: shoot).map(\.key), ["IMG_0001.jpg"])
        XCTAssertEqual(names(historical), ["IMG_0001.jpg", "IMG_0001.xmp"], "the sidecar went with it")
    }

    func testAnalyseFinalsNeverAsksTheModelAboutAHistoricalFinal() async throws {
        try fm.createDirectory(at: historical, withIntermediateDirectories: false)
        try jpeg(historical.appending(path: "Old.jpg"))
        try retire("IMG_0001.jpg")
        let describer = Describer()
        await captions(describer).pass(places: places)
        XCTAssertEqual(describer.calls, ["IMG_0002.jpg"])
    }

    // MARK: Still searchable

    func testAHistoricalFinalIsStillFoundBySearchFromWhatWasKnownOfIt() async throws {
        _ = try ShootAnalysis.update(RecordStore.url(ShootAnalysis.fileName, in: shoot)) {
            $0.set(Caption(description: "A red balloon over the harbour.", keywords: ["balloon"], descriptionSource: .user, keywordsSource: .user),
                   final: "IMG_0001.jpg", raw: nil)
        }
        let describer = Describer()
        let run = captions(describer)
        await run.pass(places: places)
        XCTAssertEqual(run.search("balloon"), [finals.appending(path: "IMG_0001.jpg").standardizedFileURL])

        try retire("IMG_0001.jpg")
        await run.pass(places: places)
        XCTAssertEqual(run.search("balloon"), [historical.appending(path: "IMG_0001.jpg").standardizedFileURL],
                       "found where it is now, once, and not at its old place in Finals")
        XCTAssertEqual(run.caption(for: historical.appending(path: "IMG_0001.jpg")).keywords, ["balloon"])
        XCTAssertFalse(describer.calls.contains("IMG_0001.jpg"))
    }

    /// 210-A: the search cache drops a Historical Edits path once nothing is there (moved back, or the photoshoot renamed
    /// or moved), but keeps one whose photoshoot folder can't be reached now (a drive away).
    func testTheSearchCacheDropsAnOldHistoricalPathAfterAMoveBackOrARename() async throws {
        _ = try ShootAnalysis.update(RecordStore.url(ShootAnalysis.fileName, in: shoot)) {
            $0.set(Caption(description: "A red balloon over the harbour.", keywords: ["balloon"], descriptionSource: .user, keywordsSource: .user),
                   final: "IMG_0001.jpg", raw: nil)
        }
        let run = captions(Describer())
        try retire("IMG_0001.jpg")
        await run.pass(places: places)
        XCTAssertEqual(run.search("balloon"), [historical.appending(path: "IMG_0001.jpg").standardizedFileURL])

        try HistoricalEdits.restore([historical.appending(path: "IMG_0001.jpg")], finalsFolder: finals, shootFolder: shoot)
        await run.pass(places: places)
        XCTAssertEqual(run.search("balloon"), [finals.appending(path: "IMG_0001.jpg").standardizedFileURL], "moved back: found once, in Finals")

        let old = root.appending(path: "Old Name/Historical Edits/IMG_0009.jpg").standardizedFileURL.path
        let away = root.appending(path: "Drive Away/Shoot/Historical Edits/IMG_0003.jpg").standardizedFileURL.path
        let awayPlaces = AnalysisPlaces(folders: places.folders + [.init(finals: root.appending(path: "Drive Away/Shoot/Finals"), store: shoot, shoot: shoot,
                                                                           historical: root.appending(path: "Drive Away/Shoot/Historical Edits"))])
        XCTAssertEqual(FinalsCaptions.goneHistorical([old, away, finals.appending(path: "IMG_0002.jpg").path], places: awayPlaces), [old],
                       "a renamed photoshoot's old path goes; one on a drive that is away, and a current final, stay")
    }

    // MARK: Licences

    func testLicencesOnAMovedFinalStillResolve() throws {
        let settings = root.appending(path: "Settings", directoryHint: .isDirectory)
        try fm.createDirectory(at: settings, withIntermediateDirectories: true)
        let licence: [String: Any] = ["id": "l-1", "customer": ["kind": "client", "id": "acme"], "created": "2026-12-01T09:00:00Z", "type": "Commercial"]
        try JSONSerialization.data(withJSONObject: ["version": 1, "photos": [sha: ["paths": [], "licences": [licence]]]])
            .write(to: LicenceFile.url(in: settings))
        let shoots = [Library.DeliveryShoot(folder: shoot, originals: workbench, finals: finals)]
        // As the photo panel knows the final in Finals: by the original FinalsSync finds for it.
        let final = finals.appending(path: "IMG_0001.jpg")
        let original = FinalsSync.statuses(finalsFolder: finals, workingCopy: workbench, records: [:])["IMG_0001.jpg"]?.original
        let before = LicencePhoto.identify(final, original: original, workingCopy: workbench, shootFolder: shoot)
        XCTAssertEqual(before.hash, sha)

        try retire("IMG_0001.jpg")
        let moved = historical.appending(path: "IMG_0001.jpg")
        let after = Library.deliveredPhoto(moved, shoots: shoots)
        XCTAssertEqual(after.key, before.key)
        XCTAssertEqual(HistoricalEdits.licencePhoto(moved, shootFolder: shoot, workingCopy: workbench).key, before.key)
        XCTAssertEqual(LicenceFile.read(in: settings).licences(for: after).map(\.id), ["l-1"])
    }

    func testALightTableRecordInFinalsJsonStillNamesTheOriginalAfterTheMove() throws {
        let final = finals.appending(path: "Sunset-final.jpg")
        try jpeg(final)
        let original = workbench.appending(path: "2026-11-14/IMG_0001.CR2")
        var record = FinalsRecord.entry(for: original, workingCopy: workbench, source: .lightTable)
        record.finalStamp = try XCTUnwrap(FileStamp.of(final))
        try FinalsRecord.write(["Sunset-final.jpg": record], in: shoot, photoshoot: "he1")
        try retire("Sunset-final.jpg")
        XCTAssertEqual(HistoricalEdits.licencePhoto(historical.appending(path: "Sunset-final.jpg"), shootFolder: shoot, workingCopy: workbench).hash, sha)
    }

    // MARK: Only by the explicit action

    func testNothingMovesWithoutTheExplicitAction() async throws {
        try fm.createDirectory(at: historical, withIntermediateDirectories: false)
        try jpeg(historical.appending(path: "Placed by hand.jpg"))
        let (finalsBefore, historicalBefore) = (names(finals), names(historical))
        await captions(Describer()).pass(places: places)
        _ = FinalsSync.statuses(finalsFolder: finals, workingCopy: workbench, records: [:])
        _ = FinalsWatch.read(finalsFolder: finals, workingCopy: workbench, shootFolder: shoot, photoshoot: "he1", record: true)
        _ = HistoricalEdits.originals(in: shoot, workingCopy: workbench)
        _ = Library.deliveredPhoto(historical.appending(path: "Placed by hand.jpg"), shoots: [.init(folder: shoot, originals: workbench, finals: finals)])
        XCTAssertEqual(names(finals), finalsBefore)
        XCTAssertEqual(names(historical), historicalBefore)
    }

    func testMoveBackPutsTheFinalAndItsSidecarBackAtTheSamePath() throws {
        try retire("IMG_0001.jpg")
        try HistoricalEdits.restore([historical.appending(path: "IMG_0001.jpg")], finalsFolder: finals, shootFolder: shoot)
        XCTAssertEqual(names(finals), ["IMG_0001.jpg", "IMG_0001.xmp", "IMG_0002.jpg"])
        XCTAssertEqual(names(historical), [])
    }

    // MARK: Clashes and refusals

    func testANameAlreadyInHistoricalEditsRefusesTheWholeMove() throws {
        try fm.createDirectory(at: historical, withIntermediateDirectories: false)
        try Data("older".utf8).write(to: historical.appending(path: "IMG_0002.jpg"))
        XCTAssertThrowsError(try retire("IMG_0001.jpg", "IMG_0002.jpg")) { error in
            XCTAssertTrue(error.localizedDescription.hasPrefix("Nothing was moved"), error.localizedDescription)
        }
        XCTAssertEqual(names(finals), ["IMG_0001.jpg", "IMG_0001.xmp", "IMG_0002.jpg"], "not even the final with a free name moved")
        XCTAssertEqual(try Data(contentsOf: historical.appending(path: "IMG_0002.jpg")), Data("older".utf8), "nothing replaced")
    }

    func testMovingBackOverAFinalOfTheSameNameIsRefused() throws {
        try retire("IMG_0002.jpg")
        try jpeg(finals.appending(path: "IMG_0002.jpg"))
        XCTAssertThrowsError(try HistoricalEdits.restore([historical.appending(path: "IMG_0002.jpg")], finalsFolder: finals, shootFolder: shoot))
        XCTAssertEqual(names(historical), ["IMG_0002.jpg"])
    }

    func testASidecarSharedWithAFinalThatStaysRefusesTheMove() throws {
        try jpeg(finals.appending(path: "IMG_0001.tif"))
        XCTAssertThrowsError(try retire("IMG_0001.jpg")) { error in
            XCTAssertTrue(error.localizedDescription.contains("shares its sidecar"), error.localizedDescription)
        }
        XCTAssertFalse(fm.fileExists(atPath: historical.appending(path: "IMG_0001.jpg").path))
    }

    func testFinalsOutsideThePhotoshootsFolderAreRefused() throws {
        XCTAssertThrowsError(try HistoricalEdits.retire([finals.appending(path: "IMG_0001.jpg")], finalsFolder: finals, shootFolder: root))
        XCTAssertEqual(names(finals), ["IMG_0001.jpg", "IMG_0001.xmp", "IMG_0002.jpg"])
    }

    // Older photoshoots (Nova Nights - Part One, 2026-12-20) record the photoshoot folder itself as the finals folder:
    // the Finals side lists it and one level down, so its finals are in its Finals subfolder.

    func testFinalsRecordedAsThePhotoshootFolderMoveAndComeBack() throws {
        try jpeg(shoot.appending(path: "IMG_0003.jpg"))
        let picked = [finals.appending(path: "IMG_0001.jpg"), shoot.appending(path: "IMG_0003.jpg")]
        try HistoricalEdits.retire(picked, finalsFolder: shoot, shootFolder: shoot)

        XCTAssertEqual(names(historical.appending(path: "Finals")), ["IMG_0001.jpg", "IMG_0001.xmp"], "same path, sidecar with it")
        XCTAssertEqual(names(historical).filter { $0.hasSuffix(".jpg") }, ["IMG_0003.jpg"])
        XCTAssertEqual(Originals.list(shoot.path).files.map { Originals.key($0, in: shoot) }, ["Finals/IMG_0002.jpg"],
                       "the Finals side never lists Historical Edits")
        XCTAssertEqual(HistoricalEdits.items(in: shoot).map(\.key), ["Finals/IMG_0001.jpg", "IMG_0003.jpg"], "the view lists both")
        XCTAssertEqual(HistoricalEdits.originals(in: shoot, workingCopy: workbench)["Finals/IMG_0001.jpg"]?.lastPathComponent, "IMG_0001.CR2")
        XCTAssertFalse(ShootRename.finals(in: shoot).contains { $0.hasPrefix(HistoricalEdits.folderName) }, "a rename leaves them alone")

        try HistoricalEdits.restore(HistoricalEdits.items(in: shoot).map(\.url), finalsFolder: shoot, shootFolder: shoot)
        XCTAssertEqual(names(finals), ["IMG_0001.jpg", "IMG_0001.xmp", "IMG_0002.jpg"])
        XCTAssertTrue(fm.fileExists(atPath: shoot.appending(path: "IMG_0003.jpg").path))
        XCTAssertEqual(HistoricalEdits.items(in: shoot), [])
    }

    /// Statuses and matching are for finals directly in the recorded folder, in every layout (FinalsSync, keyed by name):
    /// here only the loose final. The Finals subfolder's get none, as a normal Finals folder's subfolders get none.
    func testFinalsRecordedAsThePhotoshootFolderGiveOnlyLooseFinalsAStatus() throws {
        try jpeg(shoot.appending(path: "IMG_0003.jpg"))
        try fm.createDirectory(at: shoot.appending(path: "Collages"), withIntermediateDirectories: true)
        try jpeg(shoot.appending(path: "Collages/IMG_0002-pair.jpg"))
        XCTAssertEqual(FinalsSync.statuses(finalsFolder: shoot, workingCopy: workbench, records: [:]).keys.sorted(), ["IMG_0003.jpg"])
        XCTAssertEqual(FinalsSync.statuses(finalsFolder: finals, workingCopy: workbench, records: [:]).keys.sorted(), ["IMG_0001.jpg", "IMG_0002.jpg"])
    }

    func testAFileAlreadyInHistoricalEditsIsNotMovedIntoItAgain() throws {
        try HistoricalEdits.retire([finals.appending(path: "IMG_0001.jpg")], finalsFolder: shoot, shootFolder: shoot)
        let inside = historical.appending(path: "Finals/IMG_0001.jpg")
        XCTAssertThrowsError(try HistoricalEdits.retire([inside], finalsFolder: shoot, shootFolder: shoot))
        XCTAssertTrue(fm.fileExists(atPath: inside.path))
    }

    func testAPhotoshootFolderReachedThroughALinkStillHasItsPlace() throws {
        let link = root.appending(path: "Linked", directoryHint: .isDirectory)
        try fm.createSymbolicLink(at: link, withDestinationURL: shoot)
        XCTAssertTrue(HistoricalEdits.hasPlace(finalsFolder: finals, shootFolder: link))
        XCTAssertTrue(HistoricalEdits.hasPlace(finalsFolder: link, shootFolder: shoot))
        XCTAssertFalse(HistoricalEdits.hasPlace(finalsFolder: finals, shootFolder: root))
    }

    // FIN2: the actions exist only in the Finals view, in the agreed words.

    func testTheMovesAreOfferedOnlyInTheFinalsView() {
        XCTAssertTrue(HistoricalEditsWords.offered(on: .finals))
        XCTAssertFalse(HistoricalEditsWords.offered(on: .originals))
    }

    func testTheAgreedWording() {
        XCTAssertEqual(HistoricalEditsWords.menuItem, "Move to Historical Edits")
        XCTAssertEqual(HistoricalEditsWords.moveBack, "Move back to Finals")
        XCTAssertFalse(HistoricalEditsWords.explanation.contains("Move Back"))
        for word in [HistoricalEditsWords.menuItem, HistoricalEditsWords.moveBack, HistoricalEditsWords.help, HistoricalEditsWords.explanation] {
            XCTAssertFalse(word.contains("\u{2014}"), word)
            XCTAssertFalse(word.lowercased().contains("(v1)"), word)
        }
    }

    func testTheQuestionAsksAboutTheFilesThereNowInPathOrder() {
        let (a, b, c) = (finals.appending(path: "b.jpg"), finals.appending(path: "a.jpg"), finals.appending(path: "c.jpg"))
        XCTAssertEqual(HistoricalEditsWords.targets([a, b, c], missing: [c]), [b, a])
        XCTAssertEqual(HistoricalEditsWords.targets([URL](), missing: []), [])
    }
}
