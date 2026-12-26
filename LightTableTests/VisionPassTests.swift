//
//  VisionPassTests.swift
//  LightTableTests
//
//  V2: Analyse Finals keeps Apple Vision's reading of every final in its analysis.json
//  entry whether or not Apple's language model can run. Stand-in describer and Vision reader, synthetic JPEGs drawn in
//  code, all in the test's own temporary folder; one test runs the real Vision reader on a drawn image.
//

import ImageIO
import LightTableKit
import PhotoSense
import UniformTypeIdentifiers
import XCTest

/// No Vision at all: version 0 is never older than what is stored, so nothing is read. For tests about other things.
struct NoVision: VisionReader {
    var version: Int { 0 }
    func read(_ photo: URL) async throws -> VisionRecord { VisionRecord(visionVersion: 0) }
}

@MainActor
final class VisionPassTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var shoot: URL!
    private var finals: URL!

    override func setUpWithError() throws {
        root = fm.testTemporaryDirectory.appending(path: "LightTableVision/\(UUID().uuidString)", directoryHint: .isDirectory)
        shoot = root.appending(path: "Shoot", directoryHint: .isDirectory)
        finals = shoot.appending(path: "Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
    }

    private var places: AnalysisPlaces { AnalysisPlaces(folders: [.init(finals: finals, store: shoot, shoot: shoot)]) }
    private var shootFile: URL { shoot.appending(path: ShootAnalysis.fileName) }

    // MARK: Stand-ins

    private final class Describer: PhotoDescriber, @unchecked Sendable {
        let model = "fake-1"
        let notAvailable: String?
        var fails = false
        private let lock = NSLock()
        private var asked: [String] = []
        init(notAvailable: String? = nil) { self.notAvailable = notAvailable }
        var calls: [String] { lock.withLock { asked } }
        func unavailable() async -> String? { notAvailable }
        func describe(_ photo: URL) async throws -> GeneratedCaption {
            lock.withLock { asked.append(photo.lastPathComponent) }
            if fails { throw NSError(domain: "test", code: 1) }
            return GeneratedCaption(description: "Waves roll onto a sandy beach.", keywords: ["sea", "waves"])
        }
    }

    private final class Seer: VisionReader, @unchecked Sendable {
        let version: Int
        let record: VisionRecord
        private let lock = NSLock()
        private var seen: [String] = []
        init(version: Int = 2, record: VisionRecord = VisionPassTests.reading) {
            self.version = version
            self.record = record
        }
        var reads: [String] { lock.withLock { seen } }
        func read(_ photo: URL) async throws -> VisionRecord {
            lock.withLock { seen.append(photo.lastPathComponent) }
            var record = record
            record.visionVersion = version
            return record
        }
    }

    private struct Idle: IdleGate { func waitUntilIdle() async {} }

    private struct Busy: IdleGate {
        func waitUntilIdle() async { while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) } }
    }

    nonisolated static let reading = VisionRecord(
        labels: ["beach", "sky"], people: 2, sharpness: 0.0042, attention: [.init(x: 0.2, y: 0.3, width: 0.5, height: 0.4)],
        objectness: [.init(x: 0.25, y: 0.3, width: 0.4, height: 0.4)], aesthetics: .init(overallScore: 0.31, isUtility: false),
        text: "OPEN DAILY", horizon: .init(degrees: -1.5, confidence: 0.9))

    private func captions(_ describer: Describer, vision: any VisionReader, gate: any IdleGate = Idle()) -> FinalsCaptions {
        let run = FinalsCaptions(indexURL: root.appending(path: "Support/analysis.json"), describer: describer, vision: vision, gate: gate, pause: .zero)
        let places = places
        run.places = { places }
        return run
    }

    @discardableResult
    private func jpeg(_ name: String, width: Int = 64, height: Int = 48, checks: Bool = false) throws -> URL {
        let url = finals.appending(path: name)
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.9, green: 0.8, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if checks {
            context.setFillColor(CGColor(red: 0.1, green: 0.2, blue: 0.6, alpha: 1))
            for y in stride(from: 0, to: height, by: 16) {
                for x in stride(from: (y / 16) % 2 * 16, to: width, by: 32) { context.fill(CGRect(x: x, y: y, width: 16, height: 16)) }
            }
        }
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    private func entry(_ name: String) throws -> Caption {
        try XCTUnwrap(ShootAnalysis.load(shootFile)?.entry(final: name, raw: nil))
    }

    private func rawJSON() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: shootFile)) as? [String: Any])
    }

    // MARK: Apple Intelligence off

    func testWithNoLanguageModelVisionIsStillKeptAndItsLabelsAreSuggestedButNoCaption() async throws {
        try jpeg("A.jpg")
        let describer = Describer(notAvailable: "Apple Intelligence is off.")
        let vision = Seer()
        let run = captions(describer, vision: vision)

        await run.pass(places: places)

        XCTAssertEqual(vision.reads, ["A.jpg"])
        XCTAssertEqual(describer.calls, [], "the model is never asked")
        let a = try entry("A.jpg")
        var expected = Self.reading
        expected.visionVersion = 2
        XCTAssertEqual(a.vision, expected, "every fact kept, with its version")
        XCTAssertEqual(a.suggested?.pendingKeywords, ["beach", "sky"], "Vision's labels wait as keyword suggestions")
        XCTAssertEqual(a.suggested?.keywords.first?.model, "apple-vision-2")
        XCTAssertNil(a.suggested?.pendingDescription, "no caption without the model")
        XCTAssertEqual(a.description, "")
        XCTAssertEqual(a.keywords, [], "suggestions only, nothing applied")
        XCTAssertEqual(run.state, .waiting("Apple Intelligence is off."))
        XCTAssertEqual(run.hits(CaptionQuery(text: "beach")).map(\.found), [.scene], "V4: the label is a fact, found as one")
        XCTAssertEqual(run.hits(CaptionQuery(text: "beach", includeSuggestions: false)).count, 1, "with suggestions off too")
    }

    func testAFailedDescriberKeepsVisionsReadAndOnlyTheModelIsAskedAgain() async throws {
        try jpeg("A.jpg")
        let vision = Seer()
        let broken = Describer()
        broken.fails = true
        await captions(broken, vision: vision).pass(places: places)
        XCTAssertEqual(try entry("A.jpg").vision?.labels, ["beach", "sky"], "Vision's read is kept though the model failed")

        let describer = Describer()
        await captions(describer, vision: vision).pass(places: places)
        XCTAssertEqual(vision.reads, ["A.jpg"], "Vision is not read again")
        XCTAssertEqual(describer.calls, ["A.jpg"], "the failed step is tried again")
        XCTAssertEqual(try entry("A.jpg").suggested?.pendingDescription, "Waves roll onto a sandy beach.")
    }

    func testOnceTheModelCanRunTheCaptionComesWithoutReadingVisionAgain() async throws {
        try jpeg("A.jpg")
        let vision = Seer()
        await captions(Describer(notAvailable: "Apple Intelligence is off."), vision: vision).pass(places: places)
        let describer = Describer()

        await captions(describer, vision: vision).pass(places: places)

        XCTAssertEqual(vision.reads, ["A.jpg"], "Vision's reading is current")
        XCTAssertEqual(describer.calls, ["A.jpg"], "the photo was left for the model")
        let a = try entry("A.jpg")
        XCTAssertEqual(a.suggested?.pendingDescription, "Waves roll onto a sandy beach.")
        XCTAssertEqual(a.vision?.labels, ["beach", "sky"])
    }

    // MARK: Apple Intelligence on

    func testWithTheModelTheVisionBlockAndTheCaptionSuggestionBothArrive() async throws {
        try jpeg("A.jpg")
        let describer = Describer()
        let vision = Seer()
        let run = captions(describer, vision: vision)

        await run.pass(places: places)

        let a = try entry("A.jpg")
        XCTAssertEqual(a.vision?.visionVersion, 2)
        XCTAssertEqual(a.vision?.text, "OPEN DAILY")
        XCTAssertEqual(a.suggested?.pendingDescription, "Waves roll onto a sandy beach.")
        XCTAssertEqual(a.suggested?.pendingKeywords, ["sea", "waves"], "today's route: the model's keywords, not the bare labels")
        XCTAssertEqual(a.description, "", "still a suggestion")
        XCTAssertEqual(run.state, .finished(described: 1))
    }

    // MARK: Versions

    func testAnUpToDateVisionBlockIsSkippedAndAnOlderOneIsReadAgain() async throws {
        try jpeg("Current.jpg")
        try jpeg("Older.jpg")
        try ShootAnalysis.update(shootFile) { file in
            file.set(Caption(vision: VisionRecord(visionVersion: 2, labels: ["kept"])), final: "Current.jpg", raw: nil)
            file.set(Caption(vision: VisionRecord(visionVersion: 1, labels: ["stale"])), final: "Older.jpg", raw: nil)
        }
        let vision = Seer(version: 2)

        await captions(Describer(), vision: vision).pass(places: places)

        XCTAssertEqual(vision.reads, ["Older.jpg"])
        XCTAssertEqual(try entry("Current.jpg").vision?.labels, ["kept"])
        XCTAssertEqual(try entry("Older.jpg").vision?.labels, ["beach", "sky"])

        await captions(Describer(), vision: vision).pass(places: places)
        XCTAssertEqual(vision.reads, ["Older.jpg"], "a second pass reads nothing again")

        let newer = Seer(version: 3)
        await captions(Describer(), vision: newer).pass(places: places)
        XCTAssertEqual(Set(newer.reads), ["Current.jpg", "Older.jpg"], "a new Vision version reads everything again")
    }

    func testUnknownKeysSurviveANewReading() async throws {
        try jpeg("A.jpg")
        let old: [String: Any] = [
            "version": 1, "note": "from a newer LightTable",
            "photos": ["final:A.jpg": ["extra": true, "finals": ["A.jpg": [
                "description": "", "keywords": [String](), "rating": 5,
                "vision": ["visionVersion": 1, "labels": ["old"], "future": ["x": 1]],
            ]]]],
        ]
        try JSONSerialization.data(withJSONObject: old).write(to: shootFile)

        await captions(Describer(), vision: Seer(version: 2)).pass(places: places)

        let json = try rawJSON()
        XCTAssertEqual(json["note"] as? String, "from a newer LightTable")
        let photo = try XCTUnwrap((json["photos"] as? [String: Any])?["final:A.jpg"] as? [String: Any])
        XCTAssertEqual(photo["extra"] as? Bool, true)
        let a = try XCTUnwrap((photo["finals"] as? [String: Any])?["A.jpg"] as? [String: Any])
        XCTAssertEqual(a["rating"] as? Int, 5)
        let vision = try XCTUnwrap(a["vision"] as? [String: Any])
        XCTAssertEqual(vision["visionVersion"] as? Int, 2)
        XCTAssertEqual(vision["labels"] as? [String], ["beach", "sky"])
        XCTAssertEqual(vision["future"] as? [String: Int], ["x": 1], "a key inside the block a newer Vision wrote is kept")
    }

    // MARK: His edits win

    func testHisAcceptedValuesAreUntouchedAndHisKeywordsGetNoLabelSuggestions() async throws {
        try jpeg("A.jpg")
        let answered = Suggested(value: "dunes", state: .accepted, model: "fake-1", date: "2026-12-01T10:00:00Z")
        try ShootAnalysis.update(shootFile) { file in
            file.set(Caption(description: "My words.", keywords: ["dunes", "mine"], descriptionSource: .user, keywordsSource: .user,
                             suggested: Suggestions(keywords: [answered])), final: "A.jpg", raw: nil)
        }

        await captions(Describer(notAvailable: "Apple Intelligence is off."), vision: Seer()).pass(places: places)

        let a = try entry("A.jpg")
        XCTAssertEqual(a.description, "My words.")
        XCTAssertEqual(a.keywords, ["dunes", "mine"])
        XCTAssertEqual(a.descriptionSource, .user)
        XCTAssertEqual(a.suggested?.keywords, [answered], "his answer kept, and no label offered over his keywords")
        XCTAssertEqual(a.vision?.labels, ["beach", "sky"], "the facts still arrive")
    }

    // MARK: The idle gate

    func testNothingIsReadUntilTheMacIsIdle() async throws {
        try jpeg("A.jpg")
        let vision = Seer()
        let run = captions(Describer(notAvailable: "Apple Intelligence is off."), vision: vision, gate: Busy())
        let places = places
        run.start { places }
        try await Task.sleep(for: .milliseconds(150))
        run.stop()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(vision.reads, [])
        XCTAssertFalse(fm.fileExists(atPath: shootFile.path))
    }

    // MARK: The real reader

    func testAppleVisionReadsADrawnImageIntoACurrentRecord() async throws {
        let photo = try jpeg("Checks.jpg", width: 512, height: 384, checks: true)

        let record = try await AppleVision().read(photo)

        XCTAssertEqual(record.visionVersion, VisionRecord.currentVersion)
        XCTAssertNotNil(record.labels)
        XCTAssertEqual(record.people, 0)
        XCTAssertGreaterThan(try XCTUnwrap(record.sharpness), 0, "hard checker edges")
        XCTAssertNotNil(record.aesthetics)
        XCTAssertNotNil(record.attention)
        XCTAssertLessThanOrEqual(record.text?.count ?? 0, VisionRecord.textLimit)
    }
}
