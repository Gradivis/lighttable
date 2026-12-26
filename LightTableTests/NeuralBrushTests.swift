import XCTest

// Neural brush, slice 1: planner, blend, pipeline (with fake fillers) and the lazy model load. No model or real
// folder is touched here; NeuralBrushGoldenTests.swift runs the real model when its environment is set.

// MARK: - Helpers

func brushNoise(width: Int, height: Int, mean: Double, deviation: Double, seed: UInt64) -> PixelCrop {
    var rng = BrushNoise(seed: seed)
    let bytes = (0..<(width * height * 3)).map { _ in BrushBlend.byte(Float(mean + deviation * rng.gaussian())) }
    return PixelCrop(width: width, height: height, rgb: bytes)
}

func stripedCrop(width: Int, height: Int) -> PixelCrop {
    var bytes = [UInt8](repeating: 0, count: width * height * 3)
    for y in 0..<height {
        for x in 0..<width {
            let v: UInt8 = (x / 4) % 2 == 0 ? 40 : 200
            for c in 0..<3 { bytes[(y * width + x) * 3 + c] = v }
        }
    }
    return PixelCrop(width: width, height: height, rgb: bytes)
}

func brushDisc(width: Int, height: Int, centreX: Double, centreY: Double, radius: Double) -> MaskCrop {
    NeuralBrushPlanner.mask(points: [CGPoint(x: centreX, y: centreY)], radius: radius, in: FillRect(x: 0, y: 0, width: width, height: height))
}

/// Mean of channel `c` over the pixels where `region` is true.
func brushMean(_ crop: PixelCrop, channel c: Int = 0, where region: [Bool]) -> Double {
    var sum = 0.0, n = 0.0
    for i in 0..<region.count where region[i] {
        sum += Double(crop.rgb[i * 3 + c])
        n += 1
    }
    return n > 0 ? sum / n : 0
}

/// A test filler: records each crop it is handed, then fills, fails, hangs or answers at the wrong size.
final class FakeFiller: InpaintFiller, @unchecked Sendable {
    enum Mode { case stripes, wrongSize, fails, hangs }
    struct Failure: Error {}

    let id = "fake"
    let version = "1"
    let maxCropEdge: Int
    let mode: Mode
    private let lock = NSLock()
    private var seen: [PixelCrop] = []

    init(mode: Mode, maxCropEdge: Int = NeuralBrushTuning.maxCropEdge) {
        self.mode = mode
        self.maxCropEdge = maxCropEdge
    }

    var crops: [PixelCrop] {
        lock.lock()
        defer { lock.unlock() }
        return seen
    }

    private func record(_ crop: PixelCrop) {
        lock.lock()
        seen.append(crop)
        lock.unlock()
    }

    func fill(_ crop: PixelCrop, mask: MaskCrop) async throws -> PixelCrop {
        record(crop)
        switch mode {
        case .stripes: return stripedCrop(width: crop.width, height: crop.height)
        case .wrongSize: return PixelCrop(width: crop.width + 1, height: crop.height, red: 0, green: 0, blue: 0)
        case .fails: throw Failure()
        case .hangs:
            try await Task.sleep(nanoseconds: 30_000_000_000)
            return crop
        }
    }
}

// MARK: - Planner

final class NeuralBrushPlannerTests: XCTestCase {
    let spikeWidth = 5760, spikeHeight = 3840
    let regionD = BrushStroke(points: [CGPoint(x: 4334, y: 1991), CGPoint(x: 4338, y: 2498)], width: 69)

    func testMaskGrowsPastTheBrush() {
        XCTAssertEqual(NeuralBrushPlanner.grownRadius(width: 10), 8, accuracy: 1e-9, "5 + the 3 px minimum")
        XCTAssertEqual(NeuralBrushPlanner.grownRadius(width: 69), 37.5, accuracy: 1e-9, "4% of 69 is under the minimum")
        XCTAssertEqual(NeuralBrushPlanner.grownRadius(width: 175), 94.5, accuracy: 1e-9, "87.5 + 4% of 175")
        let mask = brushDisc(width: 200, height: 200, centreX: 100, centreY: 100, radius: 23)
        let count = mask.coverage.filter { $0 == 255 }.count
        XCTAssertEqual(Double(count), Double.pi * 23 * 23, accuracy: Double.pi * 23 * 23 * 0.02)
        XCTAssertEqual(mask.coverage[100 * 200 + 100], 255)
        XCTAssertEqual(mask.coverage[100 * 200 + 100 + 24], 0)
        XCTAssertTrue(mask.coverage.allSatisfy { $0 == 0 || $0 == 255 })
    }

    func testSingleCropRespectsCapAndKeepsContext() throws {
        let plan = try NeuralBrushPlanner.plan(regionD, imageWidth: spikeWidth, imageHeight: spikeHeight)
        XCTAssertEqual(plan.tiles.count, 1)
        let crop = plan.tiles[0].crop
        XCTAssertEqual(crop.width, 1024, "3 x the 582 px stroke is over the cap, so the cap")
        XCTAssertEqual(crop.height, 1024)
        XCTAssertTrue(crop.contains(plan.strokeRect))
        XCTAssertGreaterThanOrEqual(plan.strokeRect.x - crop.x, NeuralBrushTuning.minContext)
        XCTAssertGreaterThanOrEqual(plan.strokeRect.y - crop.y, NeuralBrushTuning.minContext)
        XCTAssertGreaterThanOrEqual(crop.maxX - plan.strokeRect.maxX, NeuralBrushTuning.minContext)
        XCTAssertGreaterThanOrEqual(crop.maxY - plan.strokeRect.maxY, NeuralBrushTuning.minContext)
    }

    func testSmallDabGetsTheMinimumCropAndContextFactor() throws {
        let dab = try NeuralBrushPlanner.plan(BrushStroke(points: [CGPoint(x: 2000, y: 2000)], width: 40), imageWidth: spikeWidth, imageHeight: spikeHeight)
        XCTAssertEqual(dab.tiles[0].crop.width, NeuralBrushTuning.minCropEdge)
        let a2 = try NeuralBrushPlanner.plan(BrushStroke(points: [CGPoint(x: 3235, y: 2085), CGPoint(x: 3355, y: 2110)], width: 175),
                                             imageWidth: spikeWidth, imageHeight: spikeHeight)
        let side = max(a2.strokeRect.width, a2.strokeRect.height)
        XCTAssertEqual(a2.tiles[0].crop.width, 3 * side, "under the cap a crop is 3 x the stroke, as in the spike (909 px there)")
    }

    func testCropsClampAtThePictureEdge() throws {
        for point in [CGPoint(x: 10, y: 10), CGPoint(x: 5750, y: 3830), CGPoint(x: 5755, y: 20)] {
            let plan = try NeuralBrushPlanner.plan(BrushStroke(points: [point], width: 60), imageWidth: spikeWidth, imageHeight: spikeHeight)
            let crop = plan.tiles[0].crop
            XCTAssertTrue(FillRect(x: 0, y: 0, width: spikeWidth, height: spikeHeight).contains(crop), "\(point)")
            XCTAssertTrue(crop.contains(plan.strokeRect), "\(point)")
            XCTAssertGreaterThanOrEqual(plan.strokeRect.x, 0)
            XCTAssertLessThanOrEqual(plan.strokeRect.maxX, spikeWidth)
        }
        // Radius 30 + 3 = 33, so the mask box is 66 px; the crop wants max(512, 3 x 66, 66 + 2 x 128) = 512, which
        // fits the 600 px width and shrinks to the 400 px height, centred on x = 300.
        let small = try NeuralBrushPlanner.plan(BrushStroke(points: [CGPoint(x: 300, y: 200)], width: 60), imageWidth: 600, imageHeight: 400)
        let smallCrop = small.tiles[0].crop
        XCTAssertEqual(smallCrop, FillRect(x: 44, y: 0, width: 512, height: 400))
        XCTAssertTrue(FillRect(x: 0, y: 0, width: 600, height: 400).contains(smallCrop))
        XCTAssertTrue(smallCrop.contains(small.strokeRect))
        XCTAssertGreaterThanOrEqual(smallCrop.width, min(600, NeuralBrushTuning.minCropEdge))
        XCTAssertGreaterThanOrEqual(smallCrop.height, min(400, NeuralBrushTuning.minCropEdge))
    }

    func testLongStrokeIsTiledUnderTheCapAndCoversTheMask() throws {
        let stroke = BrushStroke(points: [CGPoint(x: 100, y: 300), CGPoint(x: 3000, y: 500), CGPoint(x: 5600, y: 320)], width: 60)
        let plan = try NeuralBrushPlanner.plan(stroke, imageWidth: spikeWidth, imageHeight: 800)
        XCTAssertGreaterThan(plan.tiles.count, 1)
        let image = FillRect(x: 0, y: 0, width: spikeWidth, height: 800)
        for (index, tile) in plan.tiles.enumerated() {
            XCTAssertLessThanOrEqual(tile.crop.width, NeuralBrushTuning.tileCropEdge)
            XCTAssertLessThanOrEqual(tile.crop.height, NeuralBrushTuning.tileCropEdge)
            XCTAssertTrue(image.contains(tile.crop))
            let box = NeuralBrushPlanner.bounds(of: tile.points, radius: plan.radius).intersection(image)!
            XCTAssertTrue(tile.crop.contains(box), "tile \(index) crop holds its mask")
            if index > 0 { XCTAssertEqual(tile.points.first, plan.tiles[index - 1].points.last, "tiles follow the path in order") }
        }
        let rect = plan.strokeRect
        let full = NeuralBrushPlanner.mask(points: plan.path, radius: plan.radius, in: rect)
        var union = [UInt8](repeating: 0, count: rect.width * rect.height)
        for tile in plan.tiles {
            let mask = NeuralBrushPlanner.mask(points: tile.points, radius: plan.radius, in: tile.crop)
            for y in 0..<tile.crop.height {
                for x in 0..<tile.crop.width where mask.coverage[y * tile.crop.width + x] == 255 {
                    let gx = tile.crop.x + x - rect.x, gy = tile.crop.y + y - rect.y
                    XCTAssertTrue(gx >= 0 && gy >= 0 && gx < rect.width && gy < rect.height)
                    union[gy * rect.width + gx] = 255
                }
            }
        }
        XCTAssertEqual(union, full.coverage, "the tiles' masks union to the stroke's grown mask exactly")
    }

    func testPlanAndMaskAreDeterministic() throws {
        let stroke = BrushStroke(points: [CGPoint(x: 100, y: 300), CGPoint(x: 4000, y: 700)], width: 90)
        let a = try NeuralBrushPlanner.plan(stroke, imageWidth: spikeWidth, imageHeight: spikeHeight)
        let b = try NeuralBrushPlanner.plan(stroke, imageWidth: spikeWidth, imageHeight: spikeHeight)
        XCTAssertEqual(a, b)
        XCTAssertEqual(NeuralBrushPlanner.mask(points: a.path, radius: a.radius, in: a.strokeRect),
                       NeuralBrushPlanner.mask(points: b.path, radius: b.radius, in: b.strokeRect))
    }

    func testRejectsEmptyOffPictureAndTooWideStrokes() {
        XCTAssertThrowsError(try NeuralBrushPlanner.plan(BrushStroke(points: [], width: 40), imageWidth: 100, imageHeight: 100)) {
            XCTAssertEqual($0 as? InpaintFillError, .emptyStroke)
        }
        XCTAssertThrowsError(try NeuralBrushPlanner.plan(BrushStroke(points: [CGPoint(x: -500, y: -500)], width: 40), imageWidth: 100, imageHeight: 100)) {
            XCTAssertEqual($0 as? InpaintFillError, .emptyStroke)
        }
        XCTAssertThrowsError(try NeuralBrushPlanner.plan(BrushStroke(points: [CGPoint(x: 2000, y: 2000)], width: 900), imageWidth: spikeWidth, imageHeight: spikeHeight)) {
            XCTAssertEqual($0 as? InpaintFillError, .strokeTooWide)
        }
    }
}

// MARK: - Blend

final class BrushBlendTests: XCTestCase {
    let size = 160

    func testPixelsOutsideTheMaskAreUntouched() {
        let original = brushNoise(width: size, height: size, mean: 128, deviation: 20, seed: 3)
        let mask = brushDisc(width: size, height: size, centreX: 80, centreY: 80, radius: 40)
        for seamFix in [true, false] {
            let out = BrushBlend.compose(original: original, fill: stripedCrop(width: size, height: size), mask: mask, feather: 6, seed: 7, seamFix: seamFix)
            for i in 0..<(size * size) where mask.coverage[i] < MaskCrop.insideThreshold {
                XCTAssertEqual(out.rgb[i * 3..<i * 3 + 3], original.rgb[i * 3..<i * 3 + 3], "pixel \(i)")
            }
            XCTAssertNotEqual(out, original)
        }
    }

    func testFeatherRisesMonotonicallyFromTheEdge() {
        let mask = brushDisc(width: size, height: size, centreX: 80, centreY: 80, radius: 40)
        let alpha = BrushBlend.featherAlpha(mask: mask, feather: 6)
        let row = (0..<size).map { alpha[80 * size + $0] }
        XCTAssertEqual(row[30], 0, "outside")
        let first = row.firstIndex { $0 > 0 }!
        XCTAssertLessThan(row[first], 1, "the edge pixel is only partly replaced")
        for x in first..<80 { XCTAssertLessThanOrEqual(row[x], row[x + 1]) }
        XCTAssertEqual(row[first + 8], 1, "fully replaced past the feather")
    }

    func testSeamFixRemovesAnInjectedEdgeStep() {
        let original = brushNoise(width: size, height: size, mean: 100, deviation: 3, seed: 1)
        let fill = brushNoise(width: size, height: size, mean: 140, deviation: 3, seed: 2)
        let mask = brushDisc(width: size, height: size, centreX: 80, centreY: 80, radius: 45)
        let inside = mask.inside
        let distIn = BrushBlend.distance(to: inside.map { !$0 }, width: size, height: size)
        let distOut = BrushBlend.distance(to: inside, width: size, height: size)
        let band: [Bool] = (0..<inside.count).map { inside[$0] && distIn[$0] > 6 && distIn[$0] <= 12 }
        let ring: [Bool] = (0..<inside.count).map { !inside[$0] && distOut[$0] <= 6 }
        func step(_ seamFix: Bool) -> Double {
            let out = BrushBlend.compose(original: original, fill: fill, mask: mask, feather: 6, seed: 7, seamFix: seamFix)
            return abs(brushMean(out, where: band) - brushMean(out, where: ring))
        }
        XCTAssertGreaterThan(step(false), 30, "the injected 40-level step shows without the fix")
        XCTAssertLessThan(step(true), 0.2 * step(false))
    }

    func testGrainIsLeftAloneWhenTheFillKeepsIt() {
        let original = brushNoise(width: size, height: size, mean: 128, deviation: 8, seed: 1)
        let fill = brushNoise(width: size, height: size, mean: 128, deviation: 8, seed: 2)
        let mask = brushDisc(width: size, height: size, centreX: 80, centreY: 80, radius: 40)
        XCTAssertGreaterThanOrEqual(BrushBlend.grainStats(of: fill, original: original, mask: mask).ratio, NeuralBrushTuning.regrainThreshold)
        XCTAssertEqual(BrushBlend.regrain(fill, original: original, mask: mask, seed: 7), fill)
        let flat = PixelCrop(width: size, height: size, red: 90, green: 90, blue: 90)
        XCTAssertEqual(BrushBlend.grainStats(of: flat, original: flat, mask: mask).ratio, 1, "no surround grain, nothing to match")
        XCTAssertEqual(BrushBlend.regrain(flat, original: flat, mask: mask, seed: 7), flat)
    }

    func testGrainIsAddedWhenLostAndLandsNearTheSurround() {
        let original = brushNoise(width: 256, height: 256, mean: 128, deviation: 8, seed: 1)
        let fill = PixelCrop(width: 256, height: 256, red: 128, green: 128, blue: 128)
        let mask = brushDisc(width: 256, height: 256, centreX: 128, centreY: 128, radius: 60)
        XCTAssertLessThan(BrushBlend.grainStats(of: fill, original: original, mask: mask).ratio, 0.1)
        let grained = BrushBlend.regrain(fill, original: original, mask: mask, seed: 7)
        // 15%: quantising to bytes and the mask edge (where the high-pass sees flat grey outside) cost a little.
        XCTAssertEqual(BrushBlend.grainStats(of: grained, original: original, mask: mask).ratio, 1, accuracy: 0.15)
        for i in 0..<(256 * 256) where mask.coverage[i] < MaskCrop.insideThreshold {
            XCTAssertEqual(grained.rgb[i * 3], 128)
        }
    }

    func testRegrainIsDeterministicForASeed() {
        let original = brushNoise(width: 128, height: 128, mean: 128, deviation: 8, seed: 1)
        let fill = PixelCrop(width: 128, height: 128, red: 128, green: 128, blue: 128)
        let mask = brushDisc(width: 128, height: 128, centreX: 64, centreY: 64, radius: 30)
        let a = BrushBlend.regrain(fill, original: original, mask: mask, seed: 7)
        XCTAssertEqual(a, BrushBlend.regrain(fill, original: original, mask: mask, seed: 7))
        XCTAssertNotEqual(a, BrushBlend.regrain(fill, original: original, mask: mask, seed: 8))
    }
}

// MARK: - Pipeline

final class NeuralBrushPipelineTests: XCTestCase {
    let longStroke = BrushStroke(points: [CGPoint(x: 100, y: 300), CGPoint(x: 2900, y: 300)], width: 40)
    let grey = PixelCrop(width: 3000, height: 600, red: 100, green: 100, blue: 100)

    func testPatchCoversOnlyTheStrokeRectAndLeavesTheSourceAlone() async throws {
        let image = brushNoise(width: 2000, height: 1200, mean: 110, deviation: 6, seed: 4)
        let copy = image
        let stroke = BrushStroke(points: [CGPoint(x: 900, y: 600), CGPoint(x: 1100, y: 620)], width: 50)
        let plan = try NeuralBrushPlanner.plan(stroke, imageWidth: 2000, imageHeight: 1200)
        let result = try await NeuralBrushPipeline.fillStroke(image: image, stroke: stroke, filler: FakeFiller(mode: .stripes))
        XCTAssertEqual(image, copy)
        XCTAssertEqual(result.rect, plan.strokeRect.cgRect)
        XCTAssertEqual(result.patch.width, plan.strokeRect.width)
        XCTAssertEqual(result.patch.height, plan.strokeRect.height)
        let source = image.cropped(to: plan.strokeRect)
        let mask = NeuralBrushPlanner.mask(points: plan.path, radius: plan.radius, in: plan.strokeRect)
        for i in 0..<mask.coverage.count where mask.coverage[i] == 0 {
            XCTAssertEqual(result.patch.rgb[i * 3..<i * 3 + 3], source.rgb[i * 3..<i * 3 + 3])
        }
        XCTAssertNotEqual(result.patch, source)
    }

    func testTilesRunInOrderAndEachSeesTheFillsBeforeIt() async throws {
        let plan = try NeuralBrushPlanner.plan(longStroke, imageWidth: 3000, imageHeight: 600)
        XCTAssertGreaterThanOrEqual(plan.tiles.count, 3)
        let filler = FakeFiller(mode: .stripes)
        _ = try await NeuralBrushPipeline.fillStroke(image: grey, stroke: longStroke, filler: filler)
        let crops = filler.crops
        XCTAssertEqual(crops.count, plan.tiles.count)
        for (crop, tile) in zip(crops, plan.tiles) {
            XCTAssertEqual(crop.width, tile.crop.width)
            XCTAssertEqual(crop.height, tile.crop.height)
        }
        XCTAssertTrue(crops[0].rgb.allSatisfy { $0 == 100 }, "the first tile sees only the source")
        for k in 1..<crops.count { XCTAssertTrue(crops[k].rgb.contains { $0 != 100 }, "tile \(k) sees the earlier fill") }
    }

    func testCancellationStopsLaterTiles() async throws {
        let filler = FakeFiller(mode: .hangs)
        let image = grey, stroke = longStroke
        let task = Task { try await NeuralBrushPipeline.fillStroke(image: image, stroke: stroke, filler: filler) }
        for _ in 0..<500 where filler.crops.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("a cancelled fill must not finish")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertEqual(filler.crops.count, 1)
    }

    func testFillerErrorsPropagateAndWrongSizesAreRefused() async {
        do {
            _ = try await NeuralBrushPipeline.fillStroke(image: grey, stroke: longStroke, filler: FakeFiller(mode: .fails))
            XCTFail("expected the filler's error")
        } catch {
            XCTAssertTrue(error is FakeFiller.Failure, "\(error)")
        }
        do {
            _ = try await NeuralBrushPipeline.fillStroke(image: grey, stroke: longStroke, filler: FakeFiller(mode: .wrongSize))
            XCTFail("expected badFillSize")
        } catch {
            XCTAssertEqual(error as? InpaintFillError, .badFillSize)
        }
    }
}

// MARK: - Lazy model load

final class NeuralFillerLoadTests: XCTestCase {
    actor Counter {
        var calls = 0
        func bump() -> Int {
            calls += 1
            return calls
        }
    }
    struct LoadFailure: Error {}

    func testModelLoadsOnceForConcurrentAndLaterCalls() async throws {
        let counter = Counter()
        let lazy = LazyLoad<Int> {
            _ = await counter.bump()
            try await Task.sleep(nanoseconds: 50_000_000)
            return 42
        }
        async let a = lazy.value()
        async let b = lazy.value()
        let pair = try await [a, b]
        let later = try await lazy.value()
        XCTAssertEqual(pair + [later], [42, 42, 42])
        let calls = await counter.calls
        let loads = await lazy.loadCount
        XCTAssertEqual(calls, 1, "a second fill does not reload")
        XCTAssertEqual(loads, 1)
    }

    func testFailedLoadIsRetried() async throws {
        let counter = Counter()
        let lazy = LazyLoad<Int> {
            if await counter.bump() == 1 { throw LoadFailure() }
            return 7
        }
        do {
            _ = try await lazy.value()
            XCTFail("first load fails")
        } catch {
            XCTAssertTrue(error is LoadFailure)
        }
        let value = try await lazy.value()
        XCTAssertEqual(value, 7)
    }

    func testFillerLoadsOnlyOnFirstFillAndReportsAMissingModel() async throws {
        let folder = URL(fileURLWithPath: LightTestRunRoot.path).appendingPathComponent("lt-neural-\(UUID().uuidString)", isDirectory: true)
        let filler = LaMaCoreMLFiller(modelURL: folder.appendingPathComponent("Missing.mlpackage"), cacheDirectory: folder.appendingPathComponent("cache"))
        XCTAssertEqual(filler.id, "lama")
        XCTAssertEqual(filler.version, "\(LaMaCoreMLFiller.adapterVersion)+Missing.mlpackage")
        XCTAssertEqual(filler.maxCropEdge, NeuralBrushTuning.maxCropEdge)
        let before = await filler.loadCount
        XCTAssertEqual(before, 0, "nothing loads at init")
        let crop = PixelCrop(width: 8, height: 8, red: 1, green: 2, blue: 3)
        let mask = MaskCrop(width: 8, height: 8, coverage: [UInt8](repeating: 255, count: 64))
        do {
            _ = try await filler.fill(crop, mask: mask)
            XCTFail("expected modelMissing")
        } catch {
            XCTAssertEqual(error as? InpaintFillError, .modelMissing(path: folder.appendingPathComponent("Missing.mlpackage").path))
        }
        let after = await filler.loadCount
        XCTAssertEqual(after, 1)
    }
}
