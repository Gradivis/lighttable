//
//  CullingHintsTests.swift
//  LightTableTests
//
//  V3 (slice 8): culling hints on Originals, from the caller's side: a photoshoot's originals.json and
//  RAW Workbench folder in the test's own temporary folder, images drawn here (no photos), the run, then what the
//  Originals grid would read and show. The sharp/soft and duplicate tests run the real Vision reader.
//

import CoreImage
import ImageIO
import PhotoSense
import UniformTypeIdentifiers
import Vision
import XCTest

@MainActor
final class CullingHintsTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var shootFolder: URL!
    private var workbench: URL!
    private var support: URL!
    private var rows: [String: [String: Any]] = [:]

    override func setUpWithError() throws {
        root = fm.testTemporaryDirectory.appending(path: "LightTableCull/\(UUID().uuidString)", directoryHint: .isDirectory)
        shootFolder = root.appending(path: "Shoot", directoryHint: .isDirectory)
        workbench = root.appending(path: "Workbench", directoryHint: .isDirectory)
        support = root.appending(path: "Support", directoryHint: .isDirectory)
        try fm.createDirectory(at: shootFolder, withIntermediateDirectories: true)
        try fm.createDirectory(at: workbench, withIntermediateDirectories: true)
        rows = [:]
    }

    private var shoot: CullShoot { CullShoot(id: "test-shoot", folder: shootFolder, originals: workbench) }
    private var analysisFile: URL { RecordStore.url(ShootAnalysis.fileName, in: shootFolder) }

    // MARK: Stand-ins

    private final class Reader: CullReader, @unchecked Sendable {
        let version: Int
        let record: VisionRecord
        private let lock = NSLock()
        private var seen: [String] = []
        init(version: Int = 1, record: VisionRecord = VisionRecord(faces: [], sharpness: 0.004)) {
            self.version = version
            self.record = record
        }
        var reads: [String] { lock.withLock { seen } }
        func read(_ original: URL) async throws -> CullReading {
            lock.withLock { seen.append(original.lastPathComponent) }
            var record = record
            record.visionVersion = version
            return CullReading(record: record, print: nil)
        }
    }

    private struct Idle: IdleGate { func waitUntilIdle() async {} }

    private struct Busy: IdleGate {
        func waitUntilIdle() async { while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) } }
    }

    private func run(_ reader: any CullReader, enabled: Bool = true, gate: any IdleGate = Idle()) -> CullingHintsRun {
        CullingHintsRun(cache: support, reader: reader, gate: gate, enabled: { enabled }, pause: .zero)
    }

    // MARK: Drawn originals

    /// Coloured blocks and discs on a light ground: hard edges everywhere.
    nonisolated private static func shapes(width: Int = 640, height: Int = 480, shift: Int = 0) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.92, green: 0.9, blue: 0.85, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for i in 0 ..< 12 {
            let x = Double((i * 97) % width + shift), y = Double((i * 61) % height), side = Double(30 + (i * 17) % 70)
            context.setFillColor(CGColor(red: Double(i % 3) / 2, green: Double(i % 4) / 3, blue: Double(i % 5) / 4, alpha: 1))
            if i.isMultiple(of: 2) { context.fill(CGRect(x: x, y: y, width: side, height: side)) }
            else { context.fillEllipse(in: CGRect(x: x, y: y, width: side, height: side)) }
        }
        return context.makeImage()!
    }

    /// A smooth diagonal gradient with soft stripes: nothing like `shapes`.
    nonisolated private static func gradient(width: Int = 640, height: Int = 480) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let colours = [CGColor(red: 0.05, green: 0.1, blue: 0.4, alpha: 1), CGColor(red: 0.9, green: 0.5, blue: 0.1, alpha: 1)] as CFArray
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colours, locations: [0, 1])!
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.15))
        for stripe in stride(from: 0, to: height, by: 60) { context.fill(CGRect(x: 0, y: stripe, width: width, height: 20)) }
        return context.makeImage()!
    }

    nonisolated private static func blurred(_ image: CGImage, sigma: Double) -> CGImage {
        let input = CIImage(cgImage: image)
        let output = input.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: input.extent)
        return CIContext().createCGImage(output, from: input.extent)!
    }

    nonisolated private static func resized(_ image: CGImage, scale: Double) -> CGImage {
        let width = Int(Double(image.width) * scale), height = Int(Double(image.height) * scale)
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    /// Writes the image into the Workbench as a verified original (a row in originals.json).
    @discardableResult
    private func original(_ name: String, _ image: CGImage = CullingHintsTests.shapes(), removed: Bool = false) throws -> URL {
        let url = workbench.appending(path: name)
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        var row: [String: Any] = ["sha256": "0", "size": 1, "captured": "2026:12:05 10:00:0\(rows.count)"]
        if removed { row["removed"] = "2026-12-05T10:00:00Z" }
        rows[name] = row
        try JSONSerialization.data(withJSONObject: ["version": 1, "originals": rows]).write(to: RecordStore.url(OriginalsIndex.fileName, in: shootFolder))
        return url
    }

    private func raw(_ name: String) throws -> RawIdentity {
        RawIdentity(name: name, captured: try XCTUnwrap(rows[name]?["captured"] as? String))
    }

    private func marks() -> CullMarks { CullMarks.read(shoot, cache: support) }

    // MARK: Sharp and soft

    func testASharpOriginalHasNoHintAndABlurredOneIsSoft() async throws {
        try original("Sharp.png", Self.shapes())
        try original("Soft.png", Self.blurred(Self.shapes(), sigma: 6))

        await run(AppleCullReader()).pass(shoot, now: false)

        let analysis = try XCTUnwrap(ShootAnalysis.load(analysisFile))
        let sharp = try XCTUnwrap(analysis.original(try raw("Sharp.png"))?.sharpness)
        let soft = try XCTUnwrap(analysis.original(try raw("Soft.png"))?.sharpness)
        XCTAssertGreaterThan(sharp, soft * 10, "Laplacian sharpness, not the aesthetics score, carries the blur")
        let marks = marks()
        XCTAssertEqual(marks.badges("Soft.png").soft, true)
        XCTAssertEqual(marks.badges("Sharp.png").soft, false)
        XCTAssertEqual(CullFilter(chips: [.soft]).apply([workbench.appending(path: "Sharp.png"), workbench.appending(path: "Soft.png")],
                                                       marks: marks, key: { $0.lastPathComponent }, enabled: true).map(\.lastPathComponent),
                       ["Soft.png"])
    }

    func testEyesMaybeClosedComesFromALowEyeOutlineOnAFaceBigEnough() {
        func face(width: Double, eyes: Double?) -> VisionRecord.Face { .init(box: .init(x: 0.1, y: 0.1, width: width, height: width), quality: 0.5, eyes: eyes) }
        XCTAssertTrue(CullHints(VisionRecord(faces: [face(width: 0.2, eyes: 0.32), face(width: 0.2, eyes: 0.05)])).eyesMaybeClosed)
        XCTAssertFalse(CullHints(VisionRecord(faces: [face(width: 0.2, eyes: 0.32)])).eyesMaybeClosed)
        XCTAssertFalse(CullHints(VisionRecord(faces: [face(width: 0.01, eyes: 0.02)])).eyesMaybeClosed, "too small a face to judge")
        XCTAssertFalse(CullHints(VisionRecord(faces: [face(width: 0.2, eyes: nil)])).eyesMaybeClosed)
        XCTAssertEqual(CullHints(nil), CullHints())
    }

    func testEyeReadingsJoinTheFaceTheyOverlap() {
        let left = VisionRecord.Box(x: 0.1, y: 0.1, width: 0.2, height: 0.2), right = VisionRecord.Box(x: 0.6, y: 0.1, width: 0.2, height: 0.2)
        let faces = [VisionRecord.Face(box: left, quality: 0.7), VisionRecord.Face(box: right, quality: 0.4)]
        let eyes = [VisionRecord.Face(box: .init(x: 0.61, y: 0.11, width: 0.19, height: 0.2), eyes: 0.05),
                    VisionRecord.Face(box: .init(x: 0.11, y: 0.1, width: 0.2, height: 0.19), eyes: 0.3)]
        XCTAssertEqual(CullHints.matched(faces, eyes: eyes).map(\.eyes), [0.3, 0.05])
        XCTAssertEqual(CullHints.matched(faces, eyes: eyes).map(\.quality), [0.7, 0.4])
    }

    // MARK: Similar

    func testIdenticalAndNearCopiesGroupAndDifferentImagesDoNot() async throws {
        try original("A.png", Self.shapes())
        try original("A copy.png", Self.shapes())
        try original("A smaller.png", Self.resized(Self.shapes(), scale: 0.75))
        try original("Other.png", Self.gradient())

        await run(AppleCullReader()).pass(shoot, now: true)

        let marks = marks()
        let group = try XCTUnwrap(marks.similar["A.png"])
        XCTAssertEqual(marks.similar["A copy.png"], group)
        XCTAssertEqual(marks.similar["A smaller.png"], group)
        XCTAssertNil(marks.similar["Other.png"], "an unrelated image is in no group")
        let prints = FeaturePrintCache.load(FeaturePrintCache.url(shootID: shoot.id, in: support))
        XCTAssertEqual(prints.count, 4, "feature prints in LightTable's own folder")
        let json = try String(contentsOf: analysisFile, encoding: .utf8)
        XCTAssertFalse(json.contains("featurePrint") || json.contains("elementCount"), "never in the shoot's analysis.json")
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: shootFolder.path).contains(FeaturePrintCache.folderName))
    }

    func testGroupsChainUnderTheOneThresholdAndSingletonsAreLeftOut() {
        let d: [Set<String>: Double] = [["a", "b"]: 0.1, ["b", "c"]: 0.2, ["a", "c"]: 0.5, ["d", "e"]: 0.25, ["a", "f"]: 1.3]
        let distance: (String, String) -> Double? = { d[[$0, $1]] ?? 1.3 }
        let groups = SimilarGroups.groups(["a", "b", "c", "d", "e", "f"], threshold: 0.3, distance: distance)
        XCTAssertEqual(groups, ["a": 1, "b": 1, "c": 1, "d": 2, "e": 2])
        XCTAssertEqual(SimilarGroups.groups(["a", "b", "c", "d", "e", "f"], threshold: 0.15, distance: distance), ["a": 1, "b": 1])
    }

    func testTheSimilarChipStacksEachGroupTogether() {
        var marks = CullMarks()
        marks.similar = ["1": 1, "2": 2, "3": 1, "5": 2]
        let files = ["1", "2", "3", "4", "5"].map { URL(fileURLWithPath: "/w/\($0)") }
        let shown = CullFilter(chips: [.similar]).apply(files, marks: marks, key: { $0.lastPathComponent }, enabled: true)
        XCTAssertEqual(shown.map(\.lastPathComponent), ["1", "3", "2", "5"])
    }

    // MARK: The switch

    func testWithTheSwitchOffNothingRunsAndNoChipsShow() async throws {
        try original("A.png")
        let reader = Reader()
        let off = run(reader, enabled: false)

        off.enqueue(shoot)
        off.enqueue(shoot, now: true)
        await off.finished()
        await off.pass(shoot, now: true)

        XCTAssertEqual(reader.reads, [])
        XCTAssertFalse(fm.fileExists(atPath: analysisFile.path))
        XCTAssertFalse(fm.fileExists(atPath: support.appending(path: FeaturePrintCache.folderName).path))
        XCTAssertEqual(CullChip.offered(enabled: false), [])
        XCTAssertEqual(CullChip.offered(enabled: true), [.soft, .eyes, .similar])
        var marks = CullMarks()
        marks.hints = ["A.png": CullHints(soft: true)]
        let files = [workbench.appending(path: "A.png"), workbench.appending(path: "B.png")]
        XCTAssertEqual(CullFilter(chips: [.soft]).apply(files, marks: marks, key: { $0.lastPathComponent }, enabled: false), files,
                       "a chip left on filters nothing once the hints are off")
    }

    func testTheBackgroundRunWaitsForIdleAndNowDoesNot() async throws {
        try original("A.png")
        let reader = Reader()
        let busy = run(reader, gate: Busy())
        let waiting = Task { await busy.pass(shoot, now: false) }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(reader.reads, [], "nothing read while the Mac is busy")
        waiting.cancel()
        await waiting.value

        busy.enqueue(shoot, now: true)
        await busy.finished()
        XCTAssertEqual(reader.reads, ["A.png"], "Analyse This Photoshoot Now ignores the idle gate")
    }

    // MARK: Storage

    func testOriginalEntriesRoundTripBesideFinalsWithUnknownKeysKept() async throws {
        try original("IMG_1.CR2")
        let raw = try raw("IMG_1.CR2")
        let key = ShootAnalysis.key(raw: raw, final: raw.name)
        let old: [String: Any] = [
            "version": 1, "note": "from a newer LightTable",
            "photos": [key: [
                "raw": ["name": raw.name, "captured": raw.captured!], "side": "original", "extra": true,
                "vision": ["visionVersion": 1, "sharpness": 0.001, "future": ["x": 1]],
                "finals": ["IMG_1.jpg": ["description": "Mine.", "keywords": ["sea"], "descriptionSource": "user"]],
            ]],
        ]
        try JSONSerialization.data(withJSONObject: old).write(to: analysisFile)
        let reader = Reader(version: 2, record: VisionRecord(faces: [], sharpness: 0.004))

        await run(reader).pass(shoot, now: true)

        XCTAssertEqual(reader.reads, ["IMG_1.CR2"], "an older reading is read again")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: analysisFile)) as? [String: Any])
        XCTAssertEqual(json["note"] as? String, "from a newer LightTable")
        let photo = try XCTUnwrap((json["photos"] as? [String: Any])?[key] as? [String: Any])
        XCTAssertEqual(photo["side"] as? String, "original")
        XCTAssertEqual(photo["extra"] as? Bool, true)
        let vision = try XCTUnwrap(photo["vision"] as? [String: Any])
        XCTAssertEqual(vision["visionVersion"] as? Int, 2)
        XCTAssertEqual(vision["sharpness"] as? Double, 0.004)
        XCTAssertEqual(vision["future"] as? [String: Int], ["x": 1])
        let analysis = try XCTUnwrap(ShootAnalysis.load(analysisFile))
        XCTAssertEqual(analysis.entry(final: "IMG_1.jpg", raw: raw)?.description, "Mine.", "the final made from it is untouched")
        XCTAssertEqual(analysis.original(raw)?.sharpness, 0.004)

        // Re-listing the final elsewhere never drops the original's facts.
        var moved = analysis
        moved.set(Caption(description: "Mine."), final: "IMG_1.jpg", raw: nil)
        XCTAssertEqual(moved.original(raw)?.sharpness, 0.004)
        let decoded = try JSONDecoder().decode(ShootAnalysis.self, from: JSONEncoder().encode(analysis))
        XCTAssertEqual(decoded, analysis)
    }

    func testAFinalsOnlyEntryHasNoOriginalFacts() throws {
        var analysis = ShootAnalysis()
        let raw = RawIdentity(name: "IMG_2.CR2", captured: "2026:12:05 10:00:00")
        analysis.set(Caption(vision: VisionRecord(sharpness: 0.0001)), final: "IMG_2.jpg", raw: raw)
        XCTAssertNil(analysis.original(raw), "a final's facts are not the original's")
        XCTAssertEqual(CullHints(analysis.original(raw)), CullHints())
    }

    // MARK: Evicted and removed

    func testEvictedOriginalsAreSkippedAndNeverDownloaded() async throws {
        try original("Here.png")
        let evicted = try original("Evicted.png")
        try original("Removed.png", removed: true)
        JSONFile.datalessProbe.pretend([evicted])
        defer { JSONFile.datalessProbe.download(evicted) }
        let reader = Reader()

        await run(reader).pass(shoot, now: true)

        XCTAssertEqual(reader.reads, ["Here.png"], "neither the evicted nor the removed original is read")
        let analysis = try XCTUnwrap(ShootAnalysis.load(analysisFile))
        XCTAssertNil(analysis.original(try raw("Evicted.png")))
        XCTAssertNotNil(analysis.original(try raw("Here.png")))
    }

    func testASecondPassReadsNothingAgain() async throws {
        try original("A.png")
        let reader = Reader()
        await run(reader).pass(shoot, now: true)
        // The stand-in gives no feature print, so stand in one from the real reader's cache file being present.
        let real = try await VisionRequests.featurePrint(Self.shapes())
        try FeaturePrintCache.save([ShootAnalysis.key(raw: try raw("A.png"), final: "A.png"): real],
                                   to: FeaturePrintCache.url(shootID: shoot.id, in: support))

        await run(reader).pass(shoot, now: true)

        XCTAssertEqual(reader.reads, ["A.png"])
    }

    // MARK: Picks, stars and flags

    func testNothingEverChangesPicksStarsOrFlags() async throws {
        try original("A.png", Self.blurred(Self.shapes(), sigma: 6))
        try original("B.png")
        let picksFile = RecordStore.url("picks.json", in: shootFolder)
        let picks = Data(#"{"version":1,"editing":["A.png"],"flags":["B.png"],"ratings":{"A.png":4},"content":{"B.png":["nudity"]}}"#.utf8)
        try picks.write(to: picksFile)
        let before = try fm.attributesOfItem(atPath: picksFile.path)[.modificationDate] as? Date
        let reader = Reader(record: VisionRecord(faces: [.init(box: .init(x: 0, y: 0, width: 0.3, height: 0.3), quality: 0.1, eyes: 0.01)], sharpness: 0.00001))

        await run(reader).pass(shoot, now: true)

        XCTAssertEqual(try Data(contentsOf: picksFile), picks)
        XCTAssertEqual(try fm.attributesOfItem(atPath: picksFile.path)[.modificationDate] as? Date, before)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: shootFolder.path)), [OriginalsIndex.fileName, "picks.json", ShootAnalysis.fileName])
        let json = try String(contentsOf: analysisFile, encoding: .utf8)
        for word in ["rating", "pick", "flag", "reject", "stars", "content"] { XCTAssertFalse(json.contains(word), word) }
        XCTAssertEqual(marks().badges("A.png"), CullBadges(soft: true, eyes: true, similarGroup: nil), "a hint, and only a hint")
    }
}
