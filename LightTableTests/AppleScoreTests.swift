//
//  AppleScoreTests.swift
//  LightTableTests
//
//  V5 (slice 10): Apple's aesthetics score kept quietly beside his stars and picks, and an Apple score
//  sort that is never the default. From the caller's side: a photoshoot in the test's own temporary folder with
//  originals.json and analysis.json written here (no photos), stars and picks set through the Library, then the log
//  and the grid's order read back. Only the reader test draws an image, and it is synthetic.
//

import CoreGraphics
import ImageIO
import PhotoSense
import UniformTypeIdentifiers
import XCTest

@MainActor
final class AppleScoreTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var shootFolder: URL!
    private var workbench: URL!
    private var finals: URL!
    private var support: URL!

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAppleScore-\(UUID().uuidString)", directoryHint: .isDirectory)
        shootFolder = root.appending(path: "Shoot", directoryHint: .isDirectory)
        workbench = root.appending(path: "Workbench", directoryHint: .isDirectory)
        finals = shootFolder.appending(path: "Finals", directoryHint: .isDirectory)
        support = root.appending(path: "Support", directoryHint: .isDirectory)
        for folder in [shootFolder, workbench, finals, support] { try fm.createDirectory(at: folder!, withIntermediateDirectories: true) }
    }

    private var shoot: Photoshoot {
        Photoshoot(folder: shootFolder, record: PhotoshootRecord(json: ["id": "shoot-score", "name": "Score",
                                                                        "photoDumpPath": workbench.path, "finalsPath": finals.path]))
    }

    private var logURL: URL { TasteLog.url(shootID: "shoot-score", in: support) }

    private func library() async -> Library {
        let settings = root.appending(path: "Settings")
        let library = Library(persist: false, showDemo: false, personas: PersonaRegistry(folder: settings, keys: KeyStore.memory().store),
                              places: StoragePlaces(folder: settings))
        XCTAssertNil(library.tasteLog, "a test's library logs nothing unless told where")
        library.tasteLog = support
        await library.reloadPicks(of: shoot)
        return library
    }

    /// Originals in originals.json; those given a score get their own `side: original` reading in analysis.json.
    private func originals(_ scores: [String: Float?]) throws {
        var rows: [String: [String: Any]] = [:]
        for (i, name) in scores.keys.sorted().enumerated() { rows[name] = ["sha256": "0", "size": 1, "captured": "2026:12:05 10:00:0\(i)"] }
        try JSONSerialization.data(withJSONObject: ["version": 1, "originals": rows]).write(to: RecordStore.url(OriginalsIndex.fileName, in: shootFolder))
        try ShootAnalysis.update(RecordStore.url(ShootAnalysis.fileName, in: shootFolder)) { analysis in
            for (name, score) in scores {
                guard let score else { continue }
                let raw = RawIdentity(name: name, captured: rows[name]?["captured"] as? String)
                analysis.setOriginal(VisionRecord(sharpness: 0.004, aesthetics: .init(overallScore: score, isUtility: score < 0)), raw: raw)
            }
        }
    }

    /// A final with Vision's reading (V2), listed under its own name (no RAW known).
    private func final(_ name: String, score: Float) throws {
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: finals.appending(path: name))
        var caption = Caption()
        caption.vision = VisionRecord(aesthetics: .init(overallScore: score, isUtility: true))
        try ShootAnalysis.update(RecordStore.url(ShootAnalysis.fileName, in: shootFolder)) { $0.set(caption, final: name, raw: nil) }
    }

    // MARK: The log

    func testAStarOnAScoredPhotoAppendsALineAndOnAnUnscoredOneDoesNot() async throws {
        try originals(["A.png": 0.39, "B.png": nil])
        let library = await library()

        try await library.mark(["A.png", "B.png"], .rating(4), side: .originals, in: shoot, selectRated: false).value

        let lines = TasteLog.read(logURL)
        XCTAssertEqual(lines.count, 1, "only the scored photo")
        let line = try XCTUnwrap(lines.first)
        XCTAssertEqual(line.key, "A.png")
        XCTAssertEqual(line.side, "originals")
        XCTAssertEqual(line.score, 0.39)
        XCTAssertFalse(line.isUtility)
        XCTAssertEqual(line.stars, 4)
        XCTAssertFalse(line.picked)
        XCTAssertNotNil(ISO8601DateFormatter().date(from: line.date))

        try await library.mark(["B.png"], .rating(2), side: .originals, in: shoot).value
        XCTAssertEqual(TasteLog.read(logURL).count, 1, "a star on an unscored photo writes nothing")
    }

    func testAPickOnAScoredFinalLogsItWithItsStars() async throws {
        try final("F.jpg", score: 0.5)
        let library = await library()
        try await library.mark(["F.jpg"], .rating(3), side: .finals, in: shoot).value

        try await library.queuePicked(["F.jpg"], true, stage: .finals, in: shoot).value

        let lines = TasteLog.read(logURL)
        XCTAssertEqual(lines.map(\.stars), [3, 3])
        XCTAssertEqual(lines.map(\.picked), [false, true])
        XCTAssertEqual(lines.map(\.side), ["finals", "finals"])
        XCTAssertEqual(lines.last?.score, 0.5)
        XCTAssertEqual(lines.last?.isUtility, true)
    }

    func testAContentFlagOrDeletionFlagIsNotLogged() async throws {
        try originals(["A.png": 0.2])
        let library = await library()

        try await library.mark(["A.png"], .content(.nudity, true), side: .originals, in: shoot).value
        try await library.queueFlagged(["A.png"], true, in: shoot).value

        XCTAssertFalse(fm.fileExists(atPath: logURL.path))
    }

    func testTheLogIsAppendOnly() async throws {
        try originals(["A.png": 0.1, "B.png": -0.2])
        let library = await library()
        try fm.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let earlier = Data("not even json, written by someone else\n".utf8)
        try earlier.write(to: logURL)

        try await library.mark(["A.png"], .rating(5), side: .originals, in: shoot).value
        let once = try Data(contentsOf: logURL)
        try await library.mark(["A.png"], .rating(1), side: .originals, in: shoot).value
        try await library.queuePicked(["B.png"], true, stage: .editing, in: shoot).value
        let after = try Data(contentsOf: logURL)

        XCTAssertTrue(once.starts(with: earlier), "what was there is kept as it was")
        XCTAssertTrue(after.starts(with: once), "each change only adds at the end")
        XCTAssertEqual(TasteLog.read(logURL).map(\.stars), [5, 1, 0])
        XCTAssertEqual(TasteLog.read(logURL).map(\.key), ["A.png", "A.png", "B.png"])
        XCTAssertEqual(TasteLog.read(logURL).last?.picked, true)
    }

    func testTheLogLivesInLightTablesFolderNeverTheShoot() async throws {
        try originals(["A.png": 0.3])
        let library = await library()
        let before = Set(try fm.contentsOfDirectory(atPath: shootFolder.path))

        try await library.mark(["A.png"], .rating(4), side: .originals, in: shoot).value

        XCTAssertTrue(logURL.path.hasPrefix(support.path + "/TasteLog/"))
        XCTAssertEqual(logURL.pathExtension, "jsonl")
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: shootFolder.path)), before.union(["picks.json"]), "only his star's own picks.json")
    }

    // MARK: Never his marks

    func testTheScoreCodeNeverWritesStarsPicksOrFlags() throws {
        try originals(["A.png": 0.9, "B.png": -0.9])
        let picksFile = RecordStore.url(PhotoshootPicks.fileName, in: shootFolder)
        let picks = Data(#"{"version":1,"stages":{"editing":{"files":{"A.png":{}}}},"photos":{"originals":{"B.png":{"rating":2,"content":["nudity"]}}},"flags":{"deletion":{"B.png":{}}}}"#.utf8)
        try picks.write(to: picksFile)
        let analysis = try Data(contentsOf: RecordStore.url(ShootAnalysis.fileName, in: shootFolder))

        let scores = TasteLog.scores(["A.png", "B.png"], side: .originals, shootFolder: shootFolder)
        try TasteLog.append(TasteLog.lines([.init(key: "A.png", stars: 0, picked: true)], side: .originals, scores: scores, date: .now), to: logURL)
        _ = PhotoSort.appleScore.sorted([workbench.appending(path: "B.png"), workbench.appending(path: "A.png")]) { scores[$0.lastPathComponent]?.overallScore }

        XCTAssertEqual(scores.mapValues(\.overallScore), ["A.png": 0.9, "B.png": -0.9])
        XCTAssertEqual(try Data(contentsOf: picksFile), picks)
        XCTAssertEqual(try Data(contentsOf: RecordStore.url(ShootAnalysis.fileName, in: shootFolder)), analysis)
        XCTAssertEqual(PhotoshootPicks.read(in: shootFolder).ratings[.originals]?["A.png"], nil, "no star from a score")
    }

    // MARK: The sort

    func testTheAppleScoreSortOrdersByScoreAndPutsUnscoredLast() {
        let files = ["u1", "low", "high", "u2", "mid"].map { workbench.appending(path: $0) }
        let scores: [String: Float] = ["low": -0.3, "high": 0.6, "mid": 0.1]

        let sorted = PhotoSort.appleScore.sorted(files) { scores[$0.lastPathComponent] }

        XCTAssertEqual(sorted.map(\.lastPathComponent), ["high", "mid", "low", "u1", "u2"])
    }

    func testTheDefaultSortIsUnchanged() {
        let files = ["c", "a", "b"].map { workbench.appending(path: $0) }
        XCTAssertEqual(PhotoSort.initial, .listed)
        XCTAssertEqual(PhotoSort.listed.sorted(files) { _ in 1 }, files, "listed order is the grid's order as it was")
        XCTAssertEqual(PhotoshootSort.initial, .latest, "Home's saved sorts are not touched")
        XCTAssertEqual(GallerySort.initial, .date)
        XCTAssertFalse(PhotoshootSort.allCases.map(\.label).contains("Apple score"))
        XCTAssertFalse(GallerySort.allCases.map(\.label).contains("Apple score"))
    }

    func testTheGridReadsScoresForBothSides() throws {
        try originals(["A.png": 0.4, "B.png": nil])
        try final("F.jpg", score: -0.1)

        XCTAssertEqual(TasteLog.scores(["A.png", "B.png"], side: .originals, shootFolder: shootFolder).mapValues(\.overallScore), ["A.png": 0.4])
        XCTAssertEqual(TasteLog.scores(["F.jpg", "G.jpg"], side: .finals, shootFolder: shootFolder).mapValues(\.overallScore), ["F.jpg": -0.1])
    }

    // MARK: Originals get the score

    private struct Idle: IdleGate { func waitUntilIdle() async {} }

    func testOriginalsCheapSetNowIncludesTheScore() async throws {
        let width = 640, height = 480
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.9, green: 0.85, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0.2, green: 0.3, blue: 0.6, alpha: 1))
        context.fillEllipse(in: CGRect(x: 200, y: 140, width: 220, height: 200))
        let url = workbench.appending(path: "Drawn.png")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        try JSONSerialization.data(withJSONObject: ["version": 1, "originals": ["Drawn.png": ["sha256": "0", "size": 1, "captured": "2026:12:05 10:00:00"]]])
            .write(to: RecordStore.url(OriginalsIndex.fileName, in: shootFolder))
        let cull = CullShoot(id: "shoot-score", folder: shootFolder, originals: workbench)

        await CullingHintsRun(cache: support, reader: AppleCullReader(), gate: Idle(), enabled: { true }, pause: .zero).pass(cull, now: true)

        let analysis = try XCTUnwrap(ShootAnalysis.load(cull.analysisFile))
        let record = try XCTUnwrap(analysis.original(RawIdentity(name: "Drawn.png", captured: "2026:12:05 10:00:00")))
        XCTAssertNotNil(record.aesthetics)
        XCTAssertEqual(record.visionVersion, AppleCullReader.version)
        XCTAssertGreaterThan(AppleCullReader.version, VisionRecord.currentVersion, "originals read before V5 are read once more for the score")
    }
}
