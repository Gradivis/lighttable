//
//  FinalsCaptionsTests.swift
//  LightTableTests
//
//  AN1, CAP1: Finals analysis from the caller's side. A stand-in
//  describer (never a real model) and an always-idle gate; every final, analysis.json and cache is in the test's own
//  temporary folder. Nothing is written beside a photo, and no XMP anywhere.
//

import CryptoKit
import ImageIO
import LightTableKit
import PhotoSense
import UniformTypeIdentifiers
import XCTest

@MainActor
final class FinalsCaptionsTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var shoot: URL!
    private var finals: URL!
    private var indexURL: URL!

    override func setUpWithError() throws {
        root = fm.testTemporaryDirectory.appending(path: "LightTableAnalysis/\(UUID().uuidString)", directoryHint: .isDirectory)
        shoot = root.appending(path: "Shoot", directoryHint: .isDirectory)
        finals = shoot.appending(path: "Finals", directoryHint: .isDirectory)
        indexURL = root.appending(path: "Support/analysis.json")
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
    }

    private var places: AnalysisPlaces { AnalysisPlaces(folders: [.init(finals: finals, store: shoot, shoot: shoot)]) }
    private var shootFile: URL { shoot.appending(path: ShootAnalysis.fileName) }

    // MARK: Stand-ins

    private final class FakeDescriber: PhotoDescriber, @unchecked Sendable {
        let model: String
        private let lock = NSLock()
        private var asked: [String] = []
        var answers: [String: GeneratedCaption]
        var notAvailable: String?
        init(model: String = "fake-1", answers: [String: GeneratedCaption] = [:]) {
            self.model = model
            self.answers = answers
        }
        var calls: [String] { lock.withLock { asked } }
        func unavailable() async -> String? { notAvailable }
        func describe(_ photo: URL) async throws -> GeneratedCaption {
            lock.withLock { asked.append(photo.lastPathComponent) }
            return answers[photo.lastPathComponent] ?? GeneratedCaption(description: "A photo.", keywords: ["photo"])
        }
    }

    private struct Idle: IdleGate { func waitUntilIdle() async {} }

    /// Never idle until cancelled.
    private struct Busy: IdleGate {
        func waitUntilIdle() async { while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) } }
    }

    private func captions(_ describer: FakeDescriber, gate: any IdleGate = Idle(), index: URL? = nil) -> FinalsCaptions {
        let run = FinalsCaptions(indexURL: index ?? indexURL, describer: describer, vision: NoVision(), gate: gate, pause: .zero)
        let places = places
        run.places = { places }
        return run
    }

    @discardableResult
    private func jpeg(_ name: String, caption: String? = nil, in folder: URL? = nil) throws -> URL {
        let url = (folder ?? finals).appending(path: name)
        let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        let image = try XCTUnwrap(context.makeImage())
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        if let caption {
            let metadata = CGImageMetadataCreateMutable()
            XCTAssertTrue(CGImageMetadataSetValueWithPath(metadata, nil, "dc:description" as CFString, caption as CFString))
            CGImageDestinationAddImageAndMetadata(dest, image, metadata, nil)
        } else {
            CGImageDestinationAddImage(dest, image, nil)
        }
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    private func hash(_ url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
    }

    /// Every file under `folder`, relative to it.
    private func files(under folder: URL) -> [String] {
        let base = folder.standardizedFileURL.path + "/"
        return (fm.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { !$0.hasDirectoryPath }.map { $0.standardizedFileURL.path.replacingOccurrences(of: base, with: "") }.sorted()
    }

    private func stored() throws -> ShootAnalysis { try XCTUnwrap(ShootAnalysis.load(shootFile)) }

    // MARK: A pass

    func testAPassKeepsTheAnalysisInThePhotoshootsAnalysisJSONAndNeverWritesBesideAPhoto() async throws {
        let sea = try jpeg("Reef 0001.jpg")
        let neon = try jpeg("Neon 0002.jpg")
        let before = try [hash(sea), hash(neon)]
        let describer = FakeDescriber(answers: [
            "Reef 0001.jpg": .init(description: "A diver swims over a coral reef. Sunlight falls through the water.", keywords: ["Underwater", "coral reef", "diver"]),
            "Neon 0002.jpg": .init(description: "A person stands under pink and blue neon light.", keywords: ["neon", "colorful light", "night"]),
        ])
        let run = captions(describer)

        await run.pass(places: places)

        XCTAssertEqual(Set(describer.calls), ["Reef 0001.jpg", "Neon 0002.jpg"])
        XCTAssertEqual(try [hash(sea), hash(neon)], before, "a final is never written")
        XCTAssertEqual(files(under: finals), ["Neon 0002.jpg", "Reef 0001.jpg"], "nothing beside the photos")
        XCTAssertEqual(files(under: shoot), ["Finals/Neon 0002.jpg", "Finals/Reef 0001.jpg", "analysis.json"])
        XCTAssertFalse(files(under: root).contains { $0.lowercased().hasSuffix(".xmp") }, "no XMP anywhere")
        let reef = try XCTUnwrap(try stored().photos["final:Reef 0001.jpg"]?.finals["Reef 0001.jpg"])
        XCTAssertEqual(reef.description, "", "SG1: a suggestion, not a value")
        XCTAssertEqual(reef.suggested?.pendingDescription, "A diver swims over a coral reef. Sunlight falls through the water.")
        XCTAssertEqual(reef.suggested?.pendingKeywords, ["underwater", "coral reef", "diver"])
        XCTAssertEqual(reef.suggested?.description?.model, "fake-1")
        XCTAssertEqual(run.state, .finished(described: 2))

        XCTAssertEqual(run.search("photos taken underwater"), [sea])
        XCTAssertEqual(run.search("photos of me with coloured lights"), [neon])
        XCTAssertEqual(run.search("photos of me"), [], "nobody is recognised, so 'me' alone finds nothing")

        let reloaded = CaptionIndex.load(indexURL)
        XCTAssertEqual(indexURL.lastPathComponent, "analysis.json")
        XCTAssertEqual(reloaded.photos.count, 2, "the search cache is saved")
        XCTAssertEqual(reloaded.search("reef"), [sea.standardizedFileURL.path])
    }

    func testAFinalIsKeptUnderItsRawByNameAndCaptureTimeSoAMovedShootKeepsItsAnalysis() async throws {
        try jpeg("ISLANDER-5DM04259.jpg")
        try jpeg("Loose.jpg")
        try writeOriginal("2026-11-15/5DM04259.CR3", captured: "2026-11-15T21:03:11.24")
        try FinalsRecord.writeMatching(FinalsMatching(matched: ["ISLANDER-5DM04259.jpg": "2026-11-15/5DM04259.CR3"]), in: shoot, photoshoot: "S")
        await captions(FakeDescriber(answers: ["ISLANDER-5DM04259.jpg": .init(description: "A figure in red light.", keywords: ["red"])]))
            .pass(places: places)

        let file = try stored()
        let photo = try XCTUnwrap(file.photos["raw:5DM04259.CR3 2026-11-15T21:03:11.24"])
        XCTAssertEqual(photo.raw, RawIdentity(name: "5DM04259.CR3", captured: "2026-11-15T21:03:11.24"))
        XCTAssertEqual(photo.finals["ISLANDER-5DM04259.jpg"]?.suggested?.pendingDescription, "A figure in red light.")
        XCTAssertNotNil(file.photos["final:Loose.jpg"], "a final with no known RAW is listed by its own name")
        let text = try String(contentsOf: shootFile, encoding: .utf8)
        XCTAssertFalse(text.contains(root.path), "never a path")

        // The whole photoshoot moved, the cache gone: nothing is asked again and search finds it where it is now.
        let moved = root.appending(path: "Elsewhere/Shoot", directoryHint: .isDirectory)
        try fm.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: shoot, to: moved)
        let again = FakeDescriber()
        let run = FinalsCaptions(indexURL: root.appending(path: "Fresh/analysis.json"), describer: again, vision: NoVision(), gate: Idle(), pause: .zero)
        let movedFinals = moved.appending(path: "Finals", directoryHint: .isDirectory)
        await run.pass(places: AnalysisPlaces(folders: [.init(finals: movedFinals, store: moved, shoot: moved)]))
        XCTAssertEqual(again.calls, [])
        XCTAssertEqual(run.search("red light").map(\.lastPathComponent), ["ISLANDER-5DM04259.jpg"])
    }

    func testAFinalListedBeforeItsRawWasKnownMovesUnderItOnTheNextSave() async throws {
        let photo = try jpeg("IMG_0042.jpg")
        let run = captions(FakeDescriber())
        await run.pass(places: places)
        XCTAssertNotNil(try stored().photos["final:IMG_0042.jpg"])

        try writeOriginal("2026-11-15/IMG_0042.CR3", captured: "2026-11-15T10:00:00")
        try FinalsRecord.writeMatching(FinalsMatching(matched: ["IMG_0042.jpg": "2026-11-15/IMG_0042.CR3"]), in: shoot, photoshoot: "S")
        try run.edit(photo, description: "The pool at night", keywords: nil)
        let file = try stored()
        XCTAssertNil(file.photos["final:IMG_0042.jpg"])
        XCTAssertEqual(file.photos["raw:IMG_0042.CR3 2026-11-15T10:00:00"]?.finals["IMG_0042.jpg"]?.description, "The pool at night")
        XCTAssertEqual(file.photos["raw:IMG_0042.CR3 2026-11-15T10:00:00"]?.finals["IMG_0042.jpg"]?.suggested?.pendingKeywords, ["photo"],
                       "the suggested keywords came along")
    }

    func testASecondPassResumesAndOnlyDescribesWhatIsNew() async throws {
        try jpeg("A.jpg")
        let describer = FakeDescriber()
        await captions(describer).pass(places: places)
        XCTAssertEqual(describer.calls, ["A.jpg"])

        try jpeg("B.jpg")
        await captions(describer).pass(places: places)
        XCTAssertEqual(describer.calls, ["A.jpg", "B.jpg"], "A is not asked again, from the saved cache")

        try fm.removeItem(at: indexURL)
        await captions(describer).pass(places: places)
        XCTAssertEqual(describer.calls, ["A.jpg", "B.jpg"], "with the cache gone, the photoshoot's analysis.json is enough")
        XCTAssertEqual(CaptionIndex.load(indexURL).photos.count, 2, "and the cache is rebuilt from it")
    }

    func testStoppingWhileTheMacIsBusyLeavesEverythingAsItWas() async throws {
        try jpeg("A.jpg")
        let describer = FakeDescriber()
        let run = captions(describer, gate: Busy())
        let places = places
        run.start { places }
        XCTAssertTrue(run.isRunning)
        try await Task.sleep(for: .milliseconds(150))
        run.stop()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(run.isRunning)
        XCTAssertEqual(run.state, .off)
        XCTAssertEqual(describer.calls, [], "nothing is described until the Mac is idle")
        XCTAssertFalse(fm.fileExists(atPath: shootFile.path))
    }

    func testAModelThatCannotRunWaitsAndWritesNothing() async throws {
        try jpeg("A.jpg")
        let describer = FakeDescriber()
        describer.notAvailable = "Apple Intelligence is off."
        let run = captions(describer)
        await run.pass(places: places)
        XCTAssertEqual(run.state, .waiting("Apple Intelligence is off."))
        XCTAssertEqual(describer.calls, [])
        XCTAssertFalse(fm.fileExists(atPath: shootFile.path))
    }

    func testCollagesAndOtherFilesAreLeftOut() async throws {
        let collages = finals.appending(path: "Collages", directoryHint: .isDirectory)
        try fm.createDirectory(at: collages, withIntermediateDirectories: true)
        try jpeg("Diptych.jpg", in: collages)
        try Data("notes".utf8).write(to: finals.appending(path: "notes.txt"))
        try jpeg("A.jpg")
        XCTAssertEqual(FinalsCaptions.finals(in: [finals, finals]).map(\.lastPathComponent), ["A.jpg"])
    }

    // MARK: A gallery with no photoshoot

    func testAGalleryInsideAFinalsFolderKeepsItsAnalysisAboveFinalsNeverInsideIt() async throws {
        let sona = root.appending(path: "Sona", directoryHint: .isDirectory)
        let dark = sona.appending(path: "Finals/Dark", directoryHint: .isDirectory)
        try fm.createDirectory(at: dark, withIntermediateDirectories: true)
        try jpeg("Sona 1.jpg", in: dark)
        XCTAssertEqual(AnalysisPlaces.store(forGallery: dark).standardizedFileURL, sona.standardizedFileURL)
        let neon = root.appending(path: "Persona/Nova Nights - 04", directoryHint: .isDirectory)
        XCTAssertEqual(AnalysisPlaces.store(forGallery: neon).standardizedFileURL.path, root.appending(path: "Persona").standardizedFileURL.path)

        let run = FinalsCaptions(indexURL: indexURL, describer: FakeDescriber(), vision: NoVision(), gate: Idle(), pause: .zero)
        await run.pass(places: AnalysisPlaces(folders: [.init(finals: dark, store: AnalysisPlaces.store(forGallery: dark), shoot: nil)]))
        XCTAssertEqual(files(under: sona), ["Finals/Dark/Sona 1.jpg", "analysis.json"])
        XCTAssertNotNil(ShootAnalysis.load(sona.appending(path: "analysis.json"))?.photos["final:Sona 1.jpg"])
    }

    // MARK: His words win

    func testHisOwnDescriptionIsNeverWrittenOverButAnEmptyKeywordListIsFilled() async throws {
        let photo = try jpeg("A.jpg")
        try ShootAnalysis.update(shootFile) { $0.set(Caption(description: "Me at the lake", descriptionSource: .user), final: "A.jpg", raw: nil) }
        let describer = FakeDescriber(answers: ["A.jpg": .init(description: "A lake at dusk.", keywords: ["lake"])])
        let run = captions(describer)
        await run.pass(places: places)

        let caption = run.caption(for: photo)
        XCTAssertEqual(caption.description, "Me at the lake")
        XCTAssertEqual(caption.descriptionSource, .user)
        XCTAssertEqual(caption.keywords, [])
        XCTAssertEqual(caption.suggested?.pendingKeywords, ["lake"], "the empty keywords get suggestions")
        XCTAssertNil(caption.suggested?.description, "no suggestion over his description")
        XCTAssertEqual(try stored().entry(final: "A.jpg", raw: nil)?.description, "Me at the lake")
    }

    func testHisOwnKeywordsKeepTheirCaseAndNumberButGeneratedOnesAreTidied() {
        let mine = (1...30).map { "Word_\($0)" }
        let kept = FinalAnalysis.merged(Caption(), description: nil, keywords: mine + ["Word_1", " "], source: .user, model: nil)
        XCTAssertEqual(kept.keywords, mine)
        XCTAssertEqual(kept.keywordsSource, .user)
        let made = FinalAnalysis.merged(Caption(), description: nil, keywords: mine, source: .generated, model: "m")
        XCTAssertEqual(made.keywords.count, 20)
        XCTAssertEqual(made.keywords.first, "word 1")
    }

    func testACaptionEmbeddedInTheJPEGIsHisAndIsSearchable() async throws {
        let photo = try jpeg("A.jpg", caption: "Swimming in the sea at Ericeira")
        let run = captions(FakeDescriber(answers: ["A.jpg": .init(description: "Water.", keywords: ["sea"])]))
        await run.pass(places: places)
        let caption = run.caption(for: photo)
        XCTAssertEqual(caption.description, "Swimming in the sea at Ericeira")
        XCTAssertEqual(caption.descriptionSource, .user)
        XCTAssertEqual(try stored().entry(final: "A.jpg", raw: nil)?.description, "", "the generated description is not stored beside his")
        XCTAssertEqual(run.search("ericeira"), [photo])
    }

    func testHisEditInThePanelWinsOverEveryLaterRunEvenWithANewModel() async throws {
        let photo = try jpeg("A.jpg")
        let run = captions(FakeDescriber(model: "fake-1", answers: ["A.jpg": .init(description: "A blue square.", keywords: ["blue"])]))
        await run.pass(places: places)
        try run.edit(photo, description: "The pool at night", keywords: nil)
        XCTAssertEqual(run.caption(for: photo).descriptionSource, .user)
        XCTAssertEqual(try stored().entry(final: "A.jpg", raw: nil)?.descriptionSource, .user, "saved as his in the photoshoot")

        let second = FakeDescriber(model: "fake-2", answers: ["A.jpg": .init(description: "Something else.", keywords: ["other"])])
        let rerun = captions(second)
        await rerun.pass(places: places)
        XCTAssertEqual(second.calls, ["A.jpg"], "the suggestions are from an older model, so it is asked")
        let caption = rerun.caption(for: photo)
        XCTAssertEqual(caption.description, "The pool at night", "his description stays")
        XCTAssertNil(caption.suggested?.description)
        XCTAssertEqual(caption.suggested?.pendingKeywords, ["other"], "keyword suggestions are renewed")
        XCTAssertEqual(rerun.search("pool"), [photo])
    }

    func testAnAnalysisFileFromANewerLightTableIsLeftAsItIs() async throws {
        let photo = try jpeg("A.jpg")
        let newer = #"{"version": 9, "photos": {}}"#
        try Data(newer.utf8).write(to: shootFile)
        let run = captions(FakeDescriber(answers: ["A.jpg": .init(description: "A blue square.", keywords: ["blue"])]))
        await run.pass(places: places)
        XCTAssertEqual(try String(contentsOf: shootFile, encoding: .utf8), newer)
        XCTAssertEqual(run.search("blue square"), [photo], "the search still has it")
        XCTAssertNotNil(run.index.photos[photo.standardizedFileURL.path]?.problem)
        XCTAssertThrowsError(try run.edit(photo, description: "x", keywords: nil))
        XCTAssertEqual(try String(contentsOf: shootFile, encoding: .utf8), newer)
    }

    func testUnknownKeysInAnAnalysisFileAreKept() throws {
        try Data(#"{"version": 1, "note": "kept", "photos": {"final:A.jpg": {"raw": null, "extra": 1, "finals": {"A.jpg": {"description": "x", "keywords": [], "descriptionSource": "user", "future": true}}}}}"#.utf8)
            .write(to: shootFile)
        try ShootAnalysis.update(shootFile) { $0.set(Caption(description: "y", descriptionSource: .user), final: "B.jpg", raw: nil) }
        let json = try XCTUnwrap(JSONFile.read(shootFile))
        XCTAssertEqual(json["note"] as? String, "kept")
        let a = try XCTUnwrap((json["photos"] as? [String: Any])?["final:A.jpg"] as? [String: Any])
        XCTAssertEqual(a["extra"] as? Int, 1)
        XCTAssertEqual(((a["finals"] as? [String: Any])?["A.jpg"] as? [String: Any])?["future"] as? Bool, true)
    }

    // MARK: Moving AN1's captions.json

    /// AN1's index as it was: by path, a stamp with the sidecar's part.
    private func oldIndex(_ entries: [(URL, Caption)]) throws -> URL {
        var index = CaptionIndex()
        for (url, caption) in entries { index.photos[url.standardizedFileURL.path] = .init(stamp: "1@1|1@1", caption: caption, model: "fake-1") }
        let url = indexURL.deletingLastPathComponent().appending(path: AnalysisMigration.oldFileName)
        try index.save(url)
        return url
    }

    private func generated(_ description: String, _ keywords: [String]) -> Caption {
        Caption(description: description, keywords: keywords, descriptionSource: .generated, keywordsSource: .generated, model: "fake-1")
    }

    func testMigrationMovesEachEntryIntoItsPhotoshootLeavesBlackAndWhiteForTheModelAndRenamesTheOldFile() async throws {
        let a = try jpeg("ISLANDER-5DM04259.jpg")
        let bw = try jpeg("ISLANDER-5DM04260.jpg")
        let kept = try jpeg("Kept.jpg")
        try writeOriginal("2026-11-15/5DM04259.CR3", captured: "2026-11-15T21:03:11.24")
        try FinalsRecord.writeMatching(FinalsMatching(matched: ["ISLANDER-5DM04259.jpg": "2026-11-15/5DM04259.CR3"]), in: shoot, photoshoot: "S")
        try ShootAnalysis.update(shootFile) { $0.set(Caption(description: "His words", descriptionSource: .user), final: "Kept.jpg", raw: nil) }
        let old = try oldIndex([(a, generated("A figure in red light.", ["red"])), (bw, generated("A figure.", ["black and white", "low key"])),
                                (kept, generated("Generated words.", ["x"])), (finals.appending(path: "Gone.jpg"), generated("Gone.", ["gone"]))])
        let oldBytes = try Data(contentsOf: old)

        let report = AnalysisMigration.run(old: old, cache: indexURL, places: places)

        XCTAssertEqual(report.moved, 1)
        XCTAssertEqual(report.alreadyThere, 1, "what the photoshoot's file has wins")
        XCTAssertEqual(report.redo, 1)
        XCTAssertEqual(report.gone, 1)
        XCTAssertTrue(report.renamed)
        XCTAssertEqual(report.failures, [])
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        XCTAssertEqual(try Data(contentsOf: old.deletingLastPathComponent().appending(path: "captions.json.migrated")), oldBytes, "kept, never deleted")
        let log = try String(contentsOf: indexURL.deletingLastPathComponent().appending(path: AnalysisMigration.logName), encoding: .utf8)
        XCTAssertTrue(log.contains("moved 1 into 1 analysis.json files"), log)

        let file = try stored()
        XCTAssertEqual(file.photos["raw:5DM04259.CR3 2026-11-15T21:03:11.24"]?.finals["ISLANDER-5DM04259.jpg"]?.description, "A figure in red light.")
        XCTAssertNil(file.entry(final: "ISLANDER-5DM04260.jpg", raw: nil), "left for the model")
        XCTAssertEqual(file.entry(final: "Kept.jpg", raw: nil)?.description, "His words")
        XCTAssertEqual(files(under: finals), ["ISLANDER-5DM04259.jpg", "ISLANDER-5DM04260.jpg", "Kept.jpg"])

        // The app then reads the new cache: migrated finals are not asked again, the black and white one is.
        let describer = FakeDescriber()
        let run = captions(describer)
        await run.migrate(places: places)
        XCTAssertEqual(run.search("red light"), [a])
        await run.pass(places: places)
        XCTAssertEqual(describer.calls, ["ISLANDER-5DM04260.jpg"])
        XCTAssertNotNil(try stored().entry(final: "ISLANDER-5DM04260.jpg", raw: nil))

        // A second run (captions.json back again) changes nothing.
        let before = try Data(contentsOf: shootFile)
        try fm.copyItem(at: old.deletingLastPathComponent().appending(path: "captions.json.migrated"), to: old)
        try fm.removeItem(at: old.deletingLastPathComponent().appending(path: "captions.json.migrated"))
        let second = AnalysisMigration.run(old: old, cache: indexURL, places: places)
        XCTAssertEqual(second.moved, 0)
        XCTAssertEqual(second.alreadyThere, 2)
        XCTAssertEqual(try Data(contentsOf: shootFile), before)
    }

    func testMigrationThatCannotWriteAPhotoshootKeepsCaptionsJSONForNextLaunch() throws {
        let a = try jpeg("A.jpg")
        try Data(#"{"version": 9}"#.utf8).write(to: shootFile)
        let old = try oldIndex([(a, generated("A.", ["a"]))])
        let report = AnalysisMigration.run(old: old, cache: indexURL, places: places)
        XCTAssertFalse(report.renamed)
        XCTAssertEqual(report.failures.count, 1)
        XCTAssertTrue(fm.fileExists(atPath: old.path))
    }

    /// A whole library's captions.json at once (invented): several photoshoots and a gallery, with finals to redo and one gone.
    func testMigrationOfALibraryWithSeveralPhotoshootsAndAGallery() throws {
        let copyRoot = root.appending(path: "Photography", directoryHint: .isDirectory)
        let library: [(path: String, keywords: [String])] = [
            ("Studio/Harbour Walk/Finals/Harbour-0001.jpg", ["harbour", "boats"]),
            ("Studio/Harbour Walk/Finals/Harbour-0002.jpg", ["black and white", "boats"]),
            ("Studio/Harbour Walk/Finals/Harbour-0003.jpg", ["rope"]),
            ("Studio/Rooftops/Finals/Rooftops 0001.jpg", ["roof", "dusk"]),
            ("Studio/Rooftops/Finals/Gone.jpg", ["gone"]),
            ("Client/Night Market/Finals/Night-0001.jpg", ["black and white"]),
            ("Galleries/Best of the Year/Harbour-0001.jpg", ["harbour"]),
            ("Galleries/Best of the Year/Lanterns é.jpg", ["lantern"]),
        ]
        var copy = CaptionIndex()
        for (path, keywords) in library {
            let photo = copyRoot.appending(path: path)
            try fm.createDirectory(at: photo.deletingLastPathComponent(), withIntermediateDirectories: true)
            if photo.lastPathComponent != "Gone.jpg" { try Data().write(to: photo) }
            copy.photos[photo.standardizedFileURL.path] = .init(stamp: "1@1|1@1", caption: generated("A photo.", keywords), model: "fake-1")
        }
        XCTAssertEqual(copy.photos.count, library.count)
        let old = indexURL.deletingLastPathComponent().appending(path: AnalysisMigration.oldFileName)
        try copy.save(old)
        // Photoshoots are the folders holding a Finals folder; the rest are galleries.
        let folders = Set(copy.photos.keys.map { URL(fileURLWithPath: $0).deletingLastPathComponent() })
        let shoots = folders.filter { $0.lastPathComponent == "Finals" }
            .map { AnalysisPlaces.Folder(finals: $0, store: $0.deletingLastPathComponent(), shoot: $0.deletingLastPathComponent()) }
        let galleries = folders.filter { $0.lastPathComponent != "Finals" }
            .map { AnalysisPlaces.Folder(finals: $0, store: AnalysisPlaces.store(forGallery: $0), shoot: nil) }

        let report = AnalysisMigration.run(old: old, cache: indexURL, places: AnalysisPlaces(folders: shoots + galleries))

        XCTAssertEqual(report.failures, [])
        XCTAssertTrue(report.renamed)
        XCTAssertEqual(report.moved, 5)
        XCTAssertEqual(report.redo, 2)
        XCTAssertEqual(report.gone, 1)
        let written = files(under: copyRoot).filter { $0.hasSuffix(ShootAnalysis.fileName) }
        XCTAssertFalse(written.contains { $0.contains("/Finals/") || $0.hasPrefix("Finals/") }, "never inside a Finals folder: \(written)")
        XCTAssertFalse(files(under: copyRoot).contains { $0.lowercased().hasSuffix(".xmp") })
        let kept = Set(copy.photos.filter { !AnalysisMigration.needsRedo($0.value.caption) }.keys.map { URL(fileURLWithPath: $0).deletingLastPathComponent() })
        let stores = kept.filter { $0.lastPathComponent == "Finals" }.map { $0.deletingLastPathComponent().appending(path: ShootAnalysis.fileName) }
        XCTAssertTrue(stores.allSatisfy { fm.fileExists(atPath: $0.path) }, "every photoshoot with a caption kept has its own analysis.json")
        let total = try written.map { try XCTUnwrap(ShootAnalysis.load(copyRoot.appending(path: $0))) }
            .reduce(0) { $0 + $1.photos.values.reduce(0) { $0 + $1.finals.count } }
        XCTAssertEqual(total, report.moved)
        XCTAssertEqual(CaptionIndex.load(indexURL).photos.count, report.moved)
    }

    // MARK: Suggestions (SG1)

    func testAnOldFilesMachineWordsStayAcceptedAndANewModelOnlySuggests() async throws {
        let photo = try jpeg("A.jpg")
        let old = #"{"version": 1, "photos": {"final:A.jpg": {"finals": {"A.jpg": {"description": "Old words.", "keywords": ["old"], "descriptionSource": "generated", "keywordsSource": "generated", "model": "fake-0"}}}}}"#
        try Data(old.utf8).write(to: shootFile)
        let before = try XCTUnwrap(try stored().entry(final: "A.jpg", raw: nil))
        XCTAssertEqual(before.description, "Old words.")
        XCTAssertNil(before.suggested, "an old file reads as it was")

        let run = captions(FakeDescriber(answers: ["A.jpg": .init(description: "New words.", keywords: ["old", "new"])]))
        await run.pass(places: places)

        let after = try XCTUnwrap(try stored().entry(final: "A.jpg", raw: nil))
        XCTAssertEqual(after.description, "Old words.", "the machine's old words stay as accepted")
        XCTAssertEqual(after.keywords, ["old"])
        XCTAssertEqual(after.model, "fake-0")
        XCTAssertEqual(after.suggested?.pendingDescription, "New words.")
        XCTAssertEqual(after.suggested?.pendingKeywords, ["new"], "a keyword already there is not suggested")
        XCTAssertEqual(after.suggested?.keywords.first?.model, "fake-1")
        XCTAssertNotNil(ISO8601DateFormatter().date(from: after.suggested?.description?.date ?? ""))
        XCTAssertEqual(run.caption(for: photo).description, "Old words.")
        XCTAssertEqual(run.hits(CaptionQuery(text: "old words")), [CaptionHit(path: photo.standardizedFileURL.path, suggested: false)])
    }

    func testHisAnswersAcceptEditAndDismissOneFieldAndOneKeywordAtATime() async throws {
        let photo = try jpeg("A.jpg")
        let run = captions(FakeDescriber(answers: ["A.jpg": .init(description: "A lake at dusk.", keywords: ["lake", "dusk", "water", "trees"])]))
        await run.pass(places: places)
        XCTAssertEqual(run.caption(for: photo).description, "", "nothing applied before he answers")

        try run.answer(photo, .description, .edit("  Dusk at the lake "))
        try run.answer(photo, .keyword("lake"), .accept)
        try run.answer(photo, .keyword("dusk"), .dismiss)
        try run.answer(photo, .keyword("water"), .edit("Still Water"))

        var caption = try XCTUnwrap(try stored().entry(final: "A.jpg", raw: nil))
        XCTAssertEqual(caption.description, "Dusk at the lake", "saving an edit counts as accepting it")
        XCTAssertEqual(caption.descriptionSource, .user)
        XCTAssertEqual(caption.suggested?.description?.state, .edited)
        XCTAssertEqual(caption.suggested?.description?.value, "A lake at dusk.", "what was suggested is kept")
        XCTAssertEqual(caption.keywords, ["lake", "still water"])
        XCTAssertEqual(caption.keywordsSource, .user)
        XCTAssertEqual(caption.suggested?.keywords.map(\.state), [.accepted, .dismissed, .edited, .suggested])
        XCTAssertEqual(caption.suggested?.pendingKeywords, ["trees"])
        XCTAssertEqual(run.caption(for: photo), FinalAnalysis.combined(stored: caption, embedded: Caption()), "the panel sees the same")

        try run.answer(photo, .description, .accept)
        XCTAssertEqual(try stored().entry(final: "A.jpg", raw: nil)?.description, "Dusk at the lake", "an answered suggestion takes no second answer")

        try run.acceptAllKeywords(photo)
        caption = try XCTUnwrap(try stored().entry(final: "A.jpg", raw: nil))
        XCTAssertEqual(caption.keywords, ["lake", "still water", "trees"])
        XCTAssertEqual(caption.suggested?.hasPending, false)
        XCTAssertEqual(caption.suggested?.keywords[1].state, .dismissed, "accept all leaves a dismissed one dismissed")
    }

    func testADismissedSuggestionIsNotOfferedAgainUntilTheModelChanges() async throws {
        let photo = try jpeg("A.jpg")
        let answers: [String: GeneratedCaption] = ["A.jpg": .init(description: "A lake at dusk.", keywords: ["lake"])]
        let first = FakeDescriber(model: "fake-1", answers: answers)
        await captions(first).pass(places: places)
        let run = captions(first)
        try run.answer(photo, .description, .dismiss)
        try run.answer(photo, .keyword("lake"), .dismiss)

        // The same model, with a fresh cache: it is not asked again and nothing comes back.
        await captions(first, index: root.appending(path: "Fresh/analysis.json")).pass(places: places)
        XCTAssertEqual(first.calls, ["A.jpg"])
        var caption = try XCTUnwrap(try stored().entry(final: "A.jpg", raw: nil))
        XCTAssertEqual(caption.suggested?.description?.state, .dismissed)
        XCTAssertEqual(caption.suggested?.hasPending, false)

        let second = FakeDescriber(model: "fake-2", answers: answers)
        await captions(second).pass(places: places)
        XCTAssertEqual(second.calls, ["A.jpg"])
        caption = try XCTUnwrap(try stored().entry(final: "A.jpg", raw: nil))
        XCTAssertEqual(caption.suggested?.pendingDescription, "A lake at dusk.", "a new model offers it again")
        XCTAssertEqual(caption.suggested?.pendingKeywords, ["lake"])
        XCTAssertEqual(caption.suggested?.description?.model, "fake-2")
        XCTAssertEqual(caption.description, "")
    }

    func testUnknownKeysInSuggestionsSurviveAnAnswer() throws {
        let text = #"""
        {"version": 1, "photos": {"final:A.jpg": {"finals": {"A.jpg": {"description": "", "keywords": [],
          "suggested": {"flags": [{"value": "nudity", "state": "suggested"}],
                        "description": {"value": "A lake.", "state": "suggested", "model": "m", "date": "2026-12-05T10:00:00Z", "visionVersion": 3},
                        "keywords": [{"value": "lake", "state": "suggested", "model": "m", "date": "2026-12-05T10:00:00Z", "score": 0.9}]}}}}}}
        """#
        try Data(text.utf8).write(to: shootFile)
        try ShootAnalysis.update(shootFile) { file in
            var caption = file.entry(final: "A.jpg", raw: nil) ?? Caption()
            caption.answer(.keyword("lake"), .accept)
            file.set(caption, final: "A.jpg", raw: nil)
        }
        let json = try XCTUnwrap(JSONFile.read(shootFile))
        let a = try XCTUnwrap(((json["photos"] as? [String: Any])?["final:A.jpg"] as? [String: Any])?["finals"] as? [String: Any])
        let suggested = try XCTUnwrap((a["A.jpg"] as? [String: Any])?["suggested"] as? [String: Any])
        XCTAssertNotNil(suggested["flags"], "a field this version doesn't know is kept")
        XCTAssertEqual((suggested["description"] as? [String: Any])?["visionVersion"] as? Int, 3)
        let keyword = try XCTUnwrap((suggested["keywords"] as? [[String: Any]])?.first)
        XCTAssertEqual(keyword["score"] as? Double, 0.9)
        XCTAssertEqual(keyword["state"] as? String, "accepted")
        XCTAssertEqual(try stored().entry(final: "A.jpg", raw: nil)?.keywords, ["lake"])
    }

    func testSearchFindsAcceptedValuesAndSuggestionsOnlyWhenAskedMarkingThem() async throws {
        let mine = try jpeg("A.jpg")
        let suggested = try jpeg("B.jpg")
        let run = captions(FakeDescriber(answers: ["A.jpg": .init(description: "Boats.", keywords: ["boat"]),
                                                   "B.jpg": .init(description: "Boats in the harbour.", keywords: ["harbour"])]))
        await run.pass(places: places)
        try run.edit(mine, description: "The harbour at noon", keywords: nil)

        XCTAssertEqual(run.hits(CaptionQuery(text: "harbour")), [CaptionHit(path: mine.standardizedFileURL.path, suggested: false),
                                                                  CaptionHit(path: suggested.standardizedFileURL.path, suggested: true)])
        XCTAssertEqual(run.hits(CaptionQuery(text: "harbour", includeSuggestions: false)).map(\.url), [mine.standardizedFileURL])
        XCTAssertEqual(run.search("harbour"), [mine.standardizedFileURL, suggested.standardizedFileURL], "⌘F includes them by default")

        try run.answer(suggested, .keyword("harbour"), .dismiss)
        try run.answer(suggested, .description, .dismiss)
        XCTAssertEqual(run.hits(CaptionQuery(text: "harbour")).map(\.path), [mine.standardizedFileURL.path], "a dismissed one is not searched")
        try run.answer(mine, .keyword("boat"), .accept)
        XCTAssertEqual(run.hits(CaptionQuery(text: "boat", includeSuggestions: false)).map(\.path), [mine.standardizedFileURL.path])
    }

    // MARK: Words

    func testSearchWordsIgnoreHowTheQuestionIsAskedAndMeetBothSpellings() {
        XCTAssertEqual(CaptionWords.terms("Photos of me with coloured lights"), ["color", "light"])
        let caption = Caption(description: "A dancer under colorful stage lighting.", keywords: [])
        XCTAssertTrue(CaptionWords.matches(caption, terms: CaptionWords.terms("coloured lights")))
        XCTAssertFalse(CaptionWords.matches(caption, terms: CaptionWords.terms("underwater")))
        XCTAssertTrue(CaptionWords.matches(Caption(keywords: ["multicoloured"]), terms: CaptionWords.terms("colours")))
    }

    func testThePromptHoldsOnlyWhatVisionSawAndTheAnswerIsTrimmed() {
        let look = PhotoLook(labels: ["underwater", "swimming pool"], people: 1, colours: ["blue", "teal"], palette: .colour, dark: false,
                             nameWords: PhotoLook.nameWords(URL(fileURLWithPath: "/x/Pool Party IMG_0042.jpg")))
        XCTAssertEqual(look.nameWords, ["pool", "party"])
        let prompt = CaptionPrompt.prompt(look)
        XCTAssertTrue(prompt.contains("underwater, swimming pool"))
        XCTAssertTrue(prompt.contains("People in it: one."))
        XCTAssertTrue(prompt.contains("It is in colour. Main colours: blue, teal."))
        XCTAssertTrue(CaptionPrompt.instructions.contains("Never name anyone"))
        let answer = CaptionPrompt.finished(description: " One. Two! Three? ", keywords: ["Pool", "pool", " Water "], look: look)
        XCTAssertEqual(answer.description, "One. Two!")
        XCTAssertEqual(answer.keywords, ["pool", "water", "underwater", "swimming pool", "blue", "teal"])
        var mono = look
        mono.palette = .toned
        XCTAssertTrue(CaptionPrompt.prompt(mono).contains("toned monochrome"))
        XCTAssertFalse(CaptionPrompt.prompt(mono).contains("black and white"))
        XCTAssertTrue(mono.keywords.contains("monochrome"))
    }

    // MARK: Colour, black and white, toned

    /// A width by height sRGB picture, each pixel from `colour(x, y)` (0 to 1 each), y from the top.
    private func picture(_ width: Int = 64, _ height: Int = 64, _ colour: (Int, Int) -> (Double, Double, Double)) throws -> CGImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b) = colour(x, y)
                let i = (y * width + x) * 4
                (bytes[i], bytes[i + 1], bytes[i + 2]) = (UInt8((r * 255).rounded()), UInt8((g * 255).rounded()), UInt8((b * 255).rounded()))
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        return try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                     provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    func testTonesNameTheMainColoursAndSeeBlackAndWhite() throws {
        let split = PhotoLook.tones(try picture { _, y in y < 32 ? (1, 0, 0) : (0, 0, 1) })
        XCTAssertEqual(Set(split.colours), ["red", "blue"])
        XCTAssertEqual(split.palette, .colour)
        let grey = PhotoLook.tones(try picture { _, _ in (0.1, 0.1, 0.1) })
        XCTAssertEqual(grey.colours, [])
        XCTAssertEqual(grey.palette, .blackAndWhite)
        XCTAssertTrue(grey.dark)
    }

    /// CAP1: a low-key frame, mostly black, lit deep red on one side and deep blue on the other, a few bright highlights.
    /// AN1 called it black and white (too few pixels bright and saturated); it is colour.
    func testADarkHighContrastRedAndBlueFrameIsColour() throws {
        let frame = try picture { x, y in
            if (x - 32) * (x - 32) + (y - 32) * (y - 32) < 9 { return (1, 1, 1) }
            if x < 22 { let l = 0.05 + 0.3 * Double(y) / 63; return (l, l * 0.06, l * 0.1) }
            if x > 42 { let l = 0.05 + 0.25 * Double(63 - y) / 63; return (l * 0.08, l * 0.15, l) }
            return (0.01, 0.01, 0.01)
        }
        let tones = PhotoLook.tones(frame)
        XCTAssertEqual(tones.palette, .colour)
        XCTAssertEqual(Set(tones.colours), ["red", "blue"])
        XCTAssertTrue(tones.dark)
        var look = PhotoLook(colours: tones.colours, palette: tones.palette, dark: tones.dark)
        XCTAssertFalse(CaptionPrompt.prompt(look).contains("black and white"))
        look.labels = []
        XCTAssertFalse(look.keywords.contains("black and white"))
    }

    /// CAP1: a true greyscale palette (indexed) PNG, read as the describer reads a final.
    func testAGreyscalePalettePNGIsBlackAndWhite() throws {
        let width = 64, height = 64
        let table = (0..<256).flatMap { [UInt8($0), UInt8($0), UInt8($0)] }
        let space = try XCTUnwrap(CGColorSpace(indexedBaseSpace: CGColorSpace(name: CGColorSpace.sRGB)!, last: 255, colorTable: table))
        let indices = (0..<(width * height)).map { i -> UInt8 in UInt8((i % width) * 255 / (width - 1) / 2 + ((i / width) % 2) * 100) }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(indices) as CFData))
        let image = try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: space,
                                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil,
                                          shouldInterpolate: false, intent: .defaultIntent))
        let url = finals.appending(path: "Grey.png")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let tones = PhotoLook.tones(try XCTUnwrap(PhotoLook.image(url)))
        XCTAssertEqual(tones.palette, .blackAndWhite)
        XCTAssertEqual(tones.colours, [])
    }

    /// CAP1: one tint (sepia) and a split tone (cool shadows, warm highlights) are toned monochrome, never colour.
    func testSepiaAndSplitTonedMonochromeAreToned() throws {
        let sepia = PhotoLook.tones(try picture { x, y in
            let l = 0.08 + 0.9 * Double(x + y) / 126
            return (l, l * 0.84, l * 0.66)
        })
        XCTAssertEqual(sepia.palette, .toned)
        XCTAssertEqual(sepia.colours, [])
        let split = PhotoLook.tones(try picture { x, y in
            let l = 0.06 + 0.92 * Double(x + y) / 126
            return l < 0.5 ? (l * 0.86, l * 0.92, l) : (l, l * 0.92, l * 0.82)
        })
        XCTAssertEqual(split.palette, .toned)
        XCTAssertNotEqual(split.palette, .colour)
    }

    // MARK: The switch

    func testTheSwitchIsAnalyseFinalsOffByDefaultAndCarriesTheOldDescribeFinalsValue() throws {
        XCTAssertEqual(ModuleSwitch.webshop.label, "Show Webshop Elements")
        XCTAssertEqual(ModuleSwitch.webshop.key, "showWebshop")
        XCTAssertEqual(ModuleSwitch.analyseFinals.label, "Analyse Finals")
        XCTAssertEqual(ModuleSwitch.analyseFinals.key, "analyseFinals")
        let help = ModuleSwitch.analyseFinals.help.lowercased()
        XCTAssertTrue(help.contains("analysis"))
        for word in ["caption", "sidecar", "xmp", "lightroom"] { XCTAssertFalse(help.contains(word), word) }

        XCTAssertFalse(UISettings(store: PreferencesStore(folder: root.appending(path: "fresh", directoryHint: .isDirectory))).isOn(.analyseFinals))

        for old in [false, true] {
            let folder = root.appending(path: "old-\(old)", directoryHint: .isDirectory)
            let store = PreferencesStore(folder: folder)
            store.setUI(old, forKey: "describeFinals")
            XCTAssertEqual(UISettings(store: store).isOn(.analyseFinals), old)
            XCTAssertEqual(PreferencesStore(folder: folder).ui("analyseFinals") as? Bool, old, "written under the new key")
        }

        let folder = root.appending(path: "both", directoryHint: .isDirectory)
        let store = PreferencesStore(folder: folder)
        store.setUI(false, forKey: "describeFinals")
        store.setUI(true, forKey: "analyseFinals")
        XCTAssertTrue(UISettings(store: store).isOn(.analyseFinals), "once the new key is set, it is the one read")
    }

    // MARK: Helpers

    private func writeOriginal(_ key: String, captured: String) throws {
        let url = shoot.appending(path: OriginalsIndex.fileName)
        try JSONFile.write(url, version: OriginalsIndex.version) { old in
            var out = old
            var originals = old["originals"] as? [String: Any] ?? [:]
            originals[key] = ["sha256": String(repeating: "0", count: 64), "size": 1, "captured": captured]
            out["originals"] = originals
            out["photoshoot"] = "S"
            return out
        }
    }
}
