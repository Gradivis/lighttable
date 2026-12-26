//
//  NeuralFillTests.swift
//  LightTableTests
//
//  Neural slice 3c, from the caller: a Neural brush stroke through HealToolModel.addStroke is filled off the main actor
//  by the one shared filler, its patch is written, and only then is it added as one undo step. Undo, closing the tool
//  and a flush cancel a fill in flight and leave nothing behind. The filler is a fake (never the real model), the
//  developed picture is a made-up grey one, and every file is in this run's own temporary folder. Nothing is deleted.
//

import CoreGraphics
import Foundation
import LightTableKit
import Observation
import XCTest

/// The developed picture with the crop off: 400 x 300 mid grey (R = G = B everywhere).
private func greyPicture() -> CGImage? {
    let (w, h) = (400, 300)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    context.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: w, height: h))
    return context.makeImage()
}

/// HEAL-UX-i2: 2000 x 1500 (big enough that a fill's region is a part of it), grey (R = G = B) that changes with x and
/// y, so a region laid at the wrong place shows.
private func rampPicture() -> CGImage? {
    let (w, h) = (2000, 1500)
    var bytes = [UInt8](repeating: 255, count: w * h * 4)
    for y in 0..<h {
        for x in 0..<w {
            let v = UInt8((x * 7 + y * 3) % 256)
            for c in 0..<3 { bytes[(y * w + x) * 4 + c] = v }
        }
    }
    guard let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
    return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil,
                   shouldInterpolate: false, intent: .defaultIntent)
}

/// HEAL-UX-i2: the regions asked for, each as the engine would give it (that part of the whole ramp picture).
private final class Regions: @unchecked Sendable {
    // @unchecked: behind the lock.
    private let lock = NSLock()
    private var _asked: [FillRect] = []
    var asked: [FillRect] { lock.withLock { _asked } }

    func region(_ area: @Sendable (NeuralStroke.Size) -> FillRect?) -> NeuralRegion? {
        guard let whole = rampPicture(), let rect = area(NeuralStroke.Size(w: whole.width, h: whole.height)),
              let image = whole.cropping(to: rect.cgRect) else { return nil }
        lock.withLock { _asked.append(rect) }
        return NeuralRegion(image: image, at: rect, frame: NeuralStroke.Size(w: whole.width, h: whole.height))
    }
}

/// Fills every crop with a red and green checkerboard; can be held mid-fill until released (cancellation ends the hold with an error).
private final class FillServiceFakeFiller: InpaintFiller, @unchecked Sendable {
    // @unchecked: every field that changes is behind the lock.
    let id = "fake"
    let version = "1"
    let maxCropEdge = 1024
    let adapter = "test"
    private let lock = NSLock()
    private var _inputs: [PixelCrop] = []
    private var _held = false

    var inputs: [PixelCrop] { lock.withLock { _inputs } }
    func hold() { lock.withLock { _held = true } }
    func release() { lock.withLock { _held = false } }

    func fill(_ crop: PixelCrop, mask: MaskCrop) async throws -> PixelCrop {
        lock.withLock { _inputs.append(crop) }
        while lock.withLock({ _held }) { try await Task.sleep(for: .milliseconds(5)) }
        // A checkerboard, not one flat colour: the pipeline's seam fix adds the ring's average colour difference to the
        // fill, which turns any flat fill over a flat grey picture back into exactly that grey (R = G again).
        var rgb = [UInt8](repeating: 0, count: crop.width * crop.height * 3)
        for y in 0..<crop.height {
            for x in 0..<crop.width where (x + y) % 2 == 0 { rgb[(y * crop.width + x) * 3] = 255 }
            for x in 0..<crop.width where (x + y) % 2 == 1 { rgb[(y * crop.width + x) * 3 + 1] = 255 }
        }
        return PixelCrop(width: crop.width, height: crop.height, rgb: rgb)
    }
}

/// Counts how many times the service made its filler (only ever on the main actor).
private final class Loads {
    var count = 0
}

/// How many times the developed picture was asked for.
private final class PictureCount: @unchecked Sendable {
    // @unchecked: behind the lock.
    private let lock = NSLock()
    private var _count = 0
    var count: Int { lock.withLock { _count } }
    func add() { lock.withLock { _count += 1 } }
}

private final class FillServiceFlag: @unchecked Sendable {
    // @unchecked: only read and written on the main actor in these tests.
    var value: Bool?
}

@MainActor
final class NeuralFillTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
    ])
    private var exposure: Control { catalogue["light.exposure"]! }
    private let filler = FillServiceFakeFiller()
    private let loads = Loads()
    private let developed = PictureCount()

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableNeural3cTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private var raw: URL { folder.appending(path: "IMG_0001.CR3") }
    private var sidecar: URL { folder.appending(path: "IMG_0001.xmp") }
    private var patches: [String] { NeuralPatchStore.files(sidecar: sidecar) }

    private static let document = EditState.canonical(["light": ["exposure": 0], "profile": ["id": "lc.color"]])!

    private func environment(picture: @escaping @Sendable () -> CGImage? = greyPicture, regions: Regions? = nil) -> EditSession.Environment {
        var environment = EditSession.Environment(settings: { _, _ in NeuralFillTests.document }, base: { _ in [:] },
                                                  now: { Date(timeIntervalSince1970: 1_800_000_000) }, idle: .seconds(600),
                                                  document: { _ in NeuralFillTests.document },
                                                  develop: { _, _, _ in .init(document: NeuralFillTests.document, controls: [:]) })
        let developed = developed
        environment.neuralPicture = { _, _ in developed.add(); return picture() }
        if let regions { environment.neuralRegion = { _, _, area in regions.region(area) } }
        return environment
    }

    private func open(neural: String? = nil, picture: @escaping @Sendable () -> CGImage? = greyPicture,
                      regions: Regions? = nil) async throws -> EditSession {
        try Data("fake raw".utf8).write(to: raw)
        var fixture = LightCraftSidecarFixture.edited
        if let neural {
            fixture = fixture.replacingOccurrences(of: "<lc:flag>none</lc:flag>", with:
                "<lc:flag>none</lc:flag>\n   <lt:neuralStrokes xmlns:lt=\"\(SidecarReader.lt)\">\(neural)</lt:neuralStrokes>")
        }
        try Data(fixture.utf8).write(to: sidecar)
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: environment(picture: picture, regions: regions)) { true }
        return try XCTUnwrap(opened)
    }

    private static let fakeModel = NeuralStroke.Model(id: "fake", version: "1", adapter: "test")

    private func tool(enabled: Bool = true, installed: NeuralStroke.Model? = NeuralFillTests.fakeModel,
                      makeFiller: (() throws -> any InpaintFiller)? = nil) -> HealToolModel {
        let model = HealToolModel(preferences: PreferencesStore(folder: nil))
        let (filler, loads) = (filler, loads)
        let counted: () throws -> any InpaintFiller = {
            loads.count += 1
            return filler
        }
        model.neuralService = NeuralFillService(makeFiller: makeFiller ?? counted, installedModel: { installed })
        model.neuralEnabled = { enabled }
        return model
    }

    private let left = [CGPoint(x: 0.40, y: 0.5), CGPoint(x: 0.50, y: 0.5)]
    private let overlapping = [CGPoint(x: 0.45, y: 0.5), CGPoint(x: 0.55, y: 0.5)]
    private let farAway = [CGPoint(x: 0.9, y: 0.9)]

    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<1000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("timed out waiting", file: file, line: line)
    }

    private func added(_ result: BrushStrokeResult, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        guard case let .neuralAdded(id) = result else {
            XCTFail("not added: \(result)", file: file, line: line)
            throw CancellationError()
        }
        return id
    }

    // MARK: The brush's size in pixels

    func testTheWidthIsTwiceTheRingRadiusInPixels() {
        let stroke = NeuralFillInput.stroke(points: [CGPoint(x: 0.5, y: 0.25)], size: 0.04, width: 400, height: 300)
        XCTAssertEqual(stroke.width, 32, accuracy: 1e-9, "the ring's radius is 0.04 x 400 = 16 px, so its diameter is 32")
        XCTAssertEqual(stroke.points, [CGPoint(x: 200, y: 75)])
    }

    // MARK: One warm filler, one step

    func testSeveralStrokesLoadTheFillerOnce() async throws {
        let session = try await open()
        let model = tool()
        _ = try added(await model.addStroke(points: left, engine: .neural, in: session))
        _ = try added(await model.addStroke(points: farAway, engine: .neural, in: session))
        XCTAssertEqual(loads.count, 1)
        XCTAssertEqual(session.neuralStrokes.count, 2)
    }

    func testAStrokeIsOneStepAndUndoThenRedoLeavesThePatchAlone() async throws {
        let session = try await open()
        let model = tool()
        let id = try added(await model.addStroke(points: left, engine: .neural, in: session))
        XCTAssertEqual(patches, [id])
        let bytes = try Data(contentsOf: NeuralPatchStore.url(id: id, sidecar: sidecar))
        let stroke = try XCTUnwrap(session.neuralStrokes.first)
        XCTAssertEqual(stroke.id, id)
        XCTAssertEqual(stroke.engine, "neural")
        XCTAssertEqual(stroke.model, NeuralStroke.Model(id: "fake", version: "1", adapter: "test"))
        XCTAssertEqual(stroke.basis, NeuralStroke.Size(w: 400, h: 300))
        XCTAssertEqual(stroke.size, model.size)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.neuralStrokes, [])
        XCTAssertFalse(session.canUndo, "one stroke, one step")
        XCTAssertEqual(try Data(contentsOf: NeuralPatchStore.url(id: id, sidecar: sidecar)), bytes, "undo leaves the patch file alone")
        XCTAssertTrue(session.redo())
        XCTAssertEqual(session.neuralStrokes, [stroke])
        XCTAssertEqual(try Data(contentsOf: NeuralPatchStore.url(id: id, sidecar: sidecar)), bytes)
    }

    func testThePatchFileIsWrittenBeforeTheStep() async throws {
        let session = try await open()
        let model = tool()
        let seen = FillServiceFlag()
        let sidecar = sidecar
        withObservationTracking { _ = session.neuralStrokes } onChange: {
            seen.value = !NeuralPatchStore.files(sidecar: sidecar).isEmpty
        }
        _ = try added(await model.addStroke(points: left, engine: .neural, in: session))
        XCTAssertEqual(seen.value, true, "the patch was on disk when the step was made")
    }

    // MARK: Cancelling

    func testCancellingMidFillWritesNothingAndAddsNoStep() async throws {
        let session = try await open()
        let model = tool()
        filler.hold()
        let pending = Task { await model.addStroke(points: left, engine: .neural, in: session) }
        try await waitUntil { !filler.inputs.isEmpty }
        XCTAssertTrue(model.isFilling)
        model.cancelNeuralFill()
        let result = await pending.value
        XCTAssertEqual(result, .refused(.cancelled))
        XCTAssertEqual(patches, [])
        XCTAssertEqual(session.neuralStrokes, [])
        XCTAssertFalse(session.canUndo)
        XCTAssertFalse(model.isFilling)
    }

    func testUndoDuringAFillCancelsItAndIsUsedUpByThat() async throws {
        let session = try await open()
        let model = tool()
        let first = try added(await model.addStroke(points: farAway, engine: .neural, in: session))
        let strokes = session.neuralStrokes
        filler.hold()
        let pending = Task { await model.addStroke(points: left, engine: .neural, in: session) }
        try await waitUntil { filler.inputs.count == 2 }
        XCTAssertTrue(session.undo(), "the first Undo stops the fill")
        let result = await pending.value
        XCTAssertEqual(result, .refused(.cancelled))
        XCTAssertEqual(session.neuralStrokes, strokes, "the earlier stroke is not undone with it")
        XCTAssertEqual(patches, [first])
        XCTAssertTrue(session.undo(), "the next Undo takes the earlier stroke off")
        XCTAssertEqual(session.neuralStrokes, [])
    }

    func testAFlushCancelsAFillInFlight() async throws {
        let session = try await open()
        let model = tool()
        filler.hold()
        let pending = Task { await model.addStroke(points: left, engine: .neural, in: session) }
        try await waitUntil { !filler.inputs.isEmpty }
        _ = await session.flush()
        let result = await pending.value
        XCTAssertEqual(result, .refused(.cancelled))
        XCTAssertEqual(patches, [])
        XCTAssertEqual(session.neuralStrokes, [])
    }

    func testAnEditDuringTheFillStillLandsTheStrokeWithTheHashItWasFilledOver() async throws {
        let session = try await open()
        let model = tool()
        let before = session.history.current
        filler.hold()
        let pending = Task { await model.addStroke(points: left, engine: .neural, in: session) }
        try await waitUntil { !filler.inputs.isEmpty }
        let moved = session.edit { $0.set(exposure, to: 1) }
        XCTAssertTrue(moved)
        filler.release()
        _ = try added(await pending.value)
        let stroke = try XCTUnwrap(session.neuralStrokes.first)
        XCTAssertEqual(session.edits.overrides["light.exposure"], 1, "the slider move is kept")
        XCTAssertEqual(stroke.settingsHash, NeuralSettingsHash.hash(of: before, engineVersion: PreviewKey.engineVersion, under: stroke.under))
        let now = NeuralSettingsHash.hash(of: session.history.current, engineVersion: PreviewKey.engineVersion, under: stroke.under)
        XCTAssertTrue(stroke.isStale(against: now))
    }

    // MARK: Earlier strokes

    func testAnEarlierOverlappingPatchIsInTheNextFillsInputAndNamedUnder() async throws {
        let session = try await open()
        let model = tool()
        let first = try added(await model.addStroke(points: left, engine: .neural, in: session))
        let input = try XCTUnwrap(filler.inputs.first)
        XCTAssertFalse(Self.hasColour(input), "the first fill sees only the grey picture")
        _ = try added(await model.addStroke(points: overlapping, engine: .neural, in: session))
        XCTAssertTrue(Self.hasColour(try XCTUnwrap(filler.inputs.last)), "the second fill sees the first one's repair")
        XCTAssertEqual(session.neuralStrokes.last?.under, [first])
    }

    func testAFarAwayEarlierStrokeIsNotNamedUnder() async throws {
        let session = try await open()
        let model = tool()
        _ = try added(await model.addStroke(points: left, engine: .neural, in: session))
        _ = try added(await model.addStroke(points: farAway, engine: .neural, in: session))
        XCTAssertEqual(session.neuralStrokes.last?.under, [])
    }

    private static func hasColour(_ crop: PixelCrop) -> Bool {
        stride(from: 0, to: crop.rgb.count, by: 3).contains { crop.rgb[$0] != crop.rgb[$0 + 1] }
    }

    // MARK: Refusals

    func testAMissingModelRefusesCleanly() async throws {
        let session = try await open()
        let model = tool(makeFiller: { throw NeuralFillError.modelMissing })
        let result = await model.addStroke(points: left, engine: .neural, in: session)
        XCTAssertEqual(result, .refused(.modelMissing))
        XCTAssertEqual(model.notice, EditWords.brushNeuralNoModel)
        XCTAssertEqual(patches, [])
        XCTAssertEqual(session.neuralStrokes, [])
        XCTAssertFalse(session.canUndo)
    }

    func testStrokesThatCantBeChangedRefuseCleanly() async throws {
        let session = try await open(neural: #"{"v":2,"strokes":[]}"#)
        XCTAssertNotNil(session.neuralWriteRefusal)
        let model = tool()
        let result = await model.addStroke(points: left, engine: .neural, in: session)
        XCTAssertEqual(result, .refused(.neuralLocked))
        XCTAssertEqual(model.notice, EditWords.brushNeuralLocked)
        XCTAssertEqual(filler.inputs.count, 0)
        XCTAssertEqual(loads.count, 0)
        XCTAssertEqual(patches, [])
        XCTAssertFalse(session.canUndo)
    }

    func testTheSwitchOffRefusesCleanly() async throws {
        let session = try await open()
        let model = tool(enabled: false)
        let result = await model.addStroke(points: left, engine: .neural, in: session)
        XCTAssertEqual(result, .refused(.neuralOff))
        XCTAssertEqual(model.notice, EditWords.brushNeuralOff)
        XCTAssertEqual(loads.count, 0)
        XCTAssertEqual(patches, [])
        XCTAssertEqual(session.neuralStrokes, [])
    }

    // MARK: Slice 3e: a stroke's status, and Redo fill

    private static func status3eStroke(hash: String = "h") -> NeuralStroke {
        NeuralStroke(points: [[0.5, 0.5]], size: 0.02, feather: 50, model: fakeModel, basis: NeuralStroke.Size(w: 400, h: 300),
                     rect: [0, 0, 1, 1], settingsHash: hash, created: "2026-11-29T00:00:00Z")
    }

    func testStatus3eNamesEachOfTheFourStates() {
        let stroke = Self.status3eStroke()
        XCTAssertEqual(NeuralStrokeStatus.of(stroke, currentHash: "h", installed: Self.fakeModel), .current)
        XCTAssertEqual(NeuralStrokeStatus.of(stroke, currentHash: "changed", installed: Self.fakeModel), .stale)
        XCTAssertEqual(NeuralStrokeStatus.of(stroke, currentHash: "h", installed: nil), .modelMissing)
        XCTAssertEqual(NeuralStrokeStatus.of(stroke, currentHash: "h", installed: NeuralStroke.Model(id: "other", version: "1", adapter: "test")),
                       .modelMissing, "another model installed is not the stroke's model")
        XCTAssertEqual(NeuralStrokeStatus.of(stroke, currentHash: "h", installed: NeuralStroke.Model(id: "fake", version: "2", adapter: "test")),
                       .modelNewer)
        XCTAssertEqual(NeuralStrokeStatus.of(stroke, currentHash: "h", installed: NeuralStroke.Model(id: "fake", version: "10", adapter: "test")),
                       .modelNewer, "versions compare as numbers")
        XCTAssertFalse(NeuralStrokeStatus.modelMissing.canRedo)
        XCTAssertTrue(NeuralStrokeStatus.stale.canRedo)
        XCTAssertTrue(NeuralStrokeStatus.modelNewer.canRedo)
        XCTAssertNil(NeuralStrokeStatus.current.words(for: stroke))
        XCTAssertEqual(NeuralStrokeStatus.modelMissing.words(for: stroke), "made with fake 1; model not installed")
        XCTAssertEqual(NeuralStrokeStatus.stale.words(for: stroke), EditWords.neuralStale)
        XCTAssertEqual(NeuralStrokeStatus.modelNewer.words(for: stroke), EditWords.neuralRedoNeeded)
    }

    func testStatus3eTheInstalledLaMaIsReadFromItsFileName() {
        let url = URL(filePath: "/nowhere/LaMa.mlpackage")
        XCTAssertEqual(LaMaCoreMLFiller.version(modelURL: url), "\(LaMaCoreMLFiller.adapterVersion)+LaMa.mlpackage")
        XCTAssertEqual(LaMaCoreMLFiller(modelURL: url, cacheDirectory: folder).version, LaMaCoreMLFiller.version(modelURL: url))
        XCTAssertEqual(LaMaCoreMLFiller(modelURL: url, cacheDirectory: folder).id, LaMaCoreMLFiller.modelID)
    }

    func testAStaleStrokeIsOfferedAndARedoReplacesItInPlaceAsOneStep() async throws {
        let session = try await open()
        let model = tool()
        let first = try added(await model.addStroke(points: left, engine: .neural, in: session))
        let second = try added(await model.addStroke(points: farAway, engine: .neural, in: session))
        let old = try XCTUnwrap(session.neuralStrokes.first)
        let oldBytes = try Data(contentsOf: NeuralPatchStore.url(id: first, sidecar: sidecar))
        XCTAssertNil(model.neuralAttention(in: session), "every stroke is current")
        let moved = session.edit { $0.set(exposure, to: 1) }
        XCTAssertTrue(moved)
        XCTAssertEqual(model.neuralStatus(of: old, in: session), .stale)
        XCTAssertEqual(model.neuralAttention(in: session)?.stroke.id, first)
        XCTAssertEqual(model.neuralAttention(in: session)?.status, .stale)
        XCTAssertEqual(session.neuralStrokes.count, 2, "nothing is redone by itself")

        let redone = try added(await model.redoNeuralFill(strokeID: first, in: session))
        XCTAssertNotEqual(redone, first)
        XCTAssertEqual(session.neuralStrokes.map(\.id), [redone, second], "the same place in the list")
        let fresh = try XCTUnwrap(session.neuralStrokes.first)
        XCTAssertEqual(fresh.points, old.points)
        XCTAssertEqual(fresh.size, old.size)
        XCTAssertEqual(fresh.feather, old.feather)
        XCTAssertEqual(model.neuralStatus(of: fresh, in: session), .current)
        XCTAssertEqual(Set(patches), [first, second, redone], "a new patch file; the old one stays")

        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.neuralStrokes.map(\.id), [first, second], "one undo step brings the old stroke back")
        XCTAssertEqual(session.neuralStrokes.first, old)
        XCTAssertEqual(session.edits.overrides["light.exposure"], 1, "the edit is not undone with it")
        XCTAssertEqual(try Data(contentsOf: NeuralPatchStore.url(id: first, sidecar: sidecar)), oldBytes)
        XCTAssertEqual(Set(patches), [first, second, redone])
    }

    func testARedoIsFilledOverOnlyTheStrokesBeforeIt() async throws {
        let session = try await open()
        let model = tool()
        let first = try added(await model.addStroke(points: left, engine: .neural, in: session))
        _ = try added(await model.addStroke(points: overlapping, engine: .neural, in: session))
        let redone = try added(await model.redoNeuralFill(strokeID: first, in: session))
        XCTAssertFalse(Self.hasColour(try XCTUnwrap(filler.inputs.last)), "the later overlapping patch is not under the redo")
        XCTAssertEqual(session.neuralStrokes.first?.id, redone)
        XCTAssertEqual(session.neuralStrokes.first?.under, [])
        XCTAssertEqual(session.neuralStrokes.last?.under, [first], "the later stroke still names what it was filled over")
    }

    func testARedoIsRefusedWhenTheModelIsMissingOrTheSwitchIsOff() async throws {
        let session = try await open()
        let id = try added(await tool().addStroke(points: left, engine: .neural, in: session))
        let before = session.neuralStrokes
        let inputs = filler.inputs.count

        let missing = tool(installed: nil)
        XCTAssertEqual(missing.neuralAttention(in: session)?.status, .modelMissing)
        let noModel = await missing.redoNeuralFill(strokeID: id, in: session)
        XCTAssertEqual(noModel, .refused(.modelMissing))
        XCTAssertEqual(missing.notice, "made with fake 1; model not installed")

        let off = tool(enabled: false)
        let switchedOff = await off.redoNeuralFill(strokeID: id, in: session)
        XCTAssertEqual(switchedOff, .refused(.neuralOff))
        XCTAssertEqual(off.notice, EditWords.brushNeuralOff)

        XCTAssertEqual(session.neuralStrokes, before)
        XCTAssertEqual(filler.inputs.count, inputs, "nothing was filled")
        XCTAssertEqual(patches, [id])
    }

    func testARedoIsRefusedWhenTheStrokesCantBeChanged() async throws {
        let session = try await open(neural: #"{"v":2,"strokes":[]}"#)
        XCTAssertNotNil(session.neuralWriteRefusal)
        let model = tool()
        let result = await model.redoNeuralFill(strokeID: "anything", in: session)
        XCTAssertEqual(result, .refused(.neuralLocked))
        XCTAssertEqual(model.notice, EditWords.brushNeuralLocked)
        XCTAssertEqual(filler.inputs.count, 0)
        XCTAssertEqual(patches, [])
    }

    /// HEAL-UX-f: a stroke painted while another still fills waits its turn and lands after it (it was refused).
    func testAStrokePaintedWhileAnotherFillsWaitsItsTurnAndLands() async throws {
        let session = try await open()
        let model = tool()
        filler.hold()
        let first = Task { await model.addStroke(points: left, engine: .neural, in: session) }
        try await waitUntil { filler.inputs.count > 0 }
        let started = filler.inputs.count
        let second = Task { await model.addStroke(points: farAway, engine: .neural, in: session) }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(filler.inputs.count, started, "the second fill waits for the first")
        filler.release()
        let one = try added(await first.value)
        let two = try added(await second.value)
        XCTAssertEqual(session.neuralStrokes.map(\.id), [one, two], "both land, in the order painted")
        XCTAssertNil(model.notice)
    }

    /// HEAL-UX-f: a painted stroke is shown until its fill lands, then goes.
    func testAPaintedStrokeStaysShownUntilItsFillLands() async throws {
        let session = try await open()
        let model = tool()
        filler.hold()
        model.beginStroke(at: left[0], picture: CGSize(width: 400, height: 300))
        model.extendStroke(to: left[1])
        let finishing = Task { await model.finishStroke(engine: .neural, in: session) }
        try await waitUntil { filler.inputs.count > 0 }
        XCTAssertEqual(model.landing.count, 1)
        XCTAssertNil(model.stroke)
        filler.release()
        let finished = await finishing.value
        _ = try added(try XCTUnwrap(finished))
        XCTAssertTrue(model.landing.isEmpty)
    }

    /// HEAL-UX-i: strokes on the same edits develop the photo once; an edit in between develops it again.
    func testStrokesOnTheSameEditsShareOneDevelopedPictureAndAnEditMakesANewOne() async throws {
        let session = try await open()
        let model = tool()
        _ = try added(await model.addStroke(points: left, engine: .neural, in: session))
        _ = try added(await model.addStroke(points: farAway, engine: .neural, in: session))
        XCTAssertEqual(developed.count, 1, "the second stroke reused the first one's picture")
        XCTAssertTrue(session.edit { $0.set(exposure, to: 1) })
        _ = try added(await model.addStroke(points: overlapping, engine: .neural, in: session))
        XCTAssertEqual(developed.count, 2, "new edits, a new picture")
        model.close()
        _ = try added(await model.addStroke(points: left, engine: .neural, in: session))
        XCTAssertEqual(developed.count, 3, "closing the tool let the picture go")
    }

    // MARK: HEAL-UX-i2: only the stroke's region is developed

    func testANeuralFillDevelopsOnlyItsRegionAndMakesTheSamePatchAsTheWholePicture() async throws {
        let whole = try await open(picture: rampPicture)
        let wholeID = try added(await tool().addStroke(points: left, engine: .neural, in: whole))
        let wholeStroke = try XCTUnwrap(whole.neuralStrokes.last)
        XCTAssertEqual(developed.count, 1)

        let regions = Regions()
        let session = try await open(picture: rampPicture, regions: regions)
        let id = try added(await tool().addStroke(points: left, engine: .neural, in: session))
        let stroke = try XCTUnwrap(session.neuralStrokes.last)
        XCTAssertEqual(developed.count, 1, "the whole picture was not developed again")
        let area = try XCTUnwrap(regions.asked.first)
        XCTAssertEqual(regions.asked.count, 1)
        XCTAssertLessThan(area.width * area.height, 2000 * 1500 / 2, "only a region")
        XCTAssertEqual(stroke.basis, NeuralStroke.Size(w: 2000, h: 1500), "the basis is the whole frame")
        XCTAssertEqual(stroke.rect, wholeStroke.rect)
        XCTAssertEqual(NeuralPatchStore.read(id: id, sidecar: sidecar), NeuralPatchStore.read(id: wholeID, sidecar: sidecar))
        XCTAssertEqual(filler.inputs.last, filler.inputs.first, "the filler saw the same pixels")
    }

    func testAnEarlierPatchIsLaidAtItsPlaceInARegion() async throws {
        let whole = try await open(picture: rampPicture)
        let wholeTool = tool()
        _ = try added(await wholeTool.addStroke(points: left, engine: .neural, in: whole))
        _ = try added(await wholeTool.addStroke(points: overlapping, engine: .neural, in: whole))
        let wholeInput = try XCTUnwrap(filler.inputs.last)

        let regions = Regions()
        let session = try await open(picture: rampPicture, regions: regions)
        let model = tool()
        let first = try added(await model.addStroke(points: left, engine: .neural, in: session))
        _ = try added(await model.addStroke(points: overlapping, engine: .neural, in: session))
        XCTAssertTrue(Self.hasColour(try XCTUnwrap(filler.inputs.last)), "the second fill sees the first one's repair")
        XCTAssertEqual(filler.inputs.last, wholeInput, "laid where it is on the whole picture")
        XCTAssertEqual(session.neuralStrokes.last?.under, [first])
        XCTAssertEqual(regions.asked.count, 2)
        XCTAssertNotEqual(regions.asked.first.map { [$0.x, $0.y] }, [0, 0], "a region away from the corner")
    }

    func testARedoDoesNotRunWhileAFillIsRunning() async throws {
        let session = try await open()
        let model = tool()
        let first = try added(await model.addStroke(points: farAway, engine: .neural, in: session))
        let filled = filler.inputs.count
        filler.hold()
        let pending = Task { await model.addStroke(points: left, engine: .neural, in: session) }
        try await waitUntil { filler.inputs.count > filled }
        let running = filler.inputs.count
        XCTAssertEqual(model.message(for: session), EditWords.neuralFilling)
        let busy = await model.redoNeuralFill(strokeID: first, in: session)
        XCTAssertEqual(busy, .refused(.busy))
        XCTAssertEqual(model.notice, EditWords.neuralBusy)
        XCTAssertEqual(filler.inputs.count, running, "no second fill was started")
        filler.release()
        _ = try added(await pending.value)
        XCTAssertEqual(session.neuralStrokes.first?.id, first, "the stroke is left as it was")
    }

    func testCancellingARedoLeavesTheStrokeAndAddsNoStep() async throws {
        let session = try await open()
        let model = tool()
        let first = try added(await model.addStroke(points: left, engine: .neural, in: session))
        let moved = session.edit { $0.set(exposure, to: 1) }
        XCTAssertTrue(moved)
        let before = session.neuralStrokes
        let filled = filler.inputs.count
        filler.hold()
        let pending = Task { await model.redoNeuralFill(strokeID: first, in: session) }
        try await waitUntil { filler.inputs.count > filled }
        XCTAssertTrue(model.isFilling)
        model.cancelNeuralFill()
        let result = await pending.value
        XCTAssertEqual(result, .refused(.cancelled))
        filler.release()
        XCTAssertEqual(session.neuralStrokes, before)
        XCTAssertEqual(patches, [first])
        XCTAssertFalse(model.isFilling)
        XCTAssertEqual(model.neuralAttention(in: session)?.status, .stale, "still offered, never redone by itself")
    }
}
