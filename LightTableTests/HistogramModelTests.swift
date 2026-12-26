//
//  HistogramModelTests.swift
//  LightTableTests
//
//  HIST1: the Histogram panel's logic. Binning and luma on known pixels, the one scale with the end bins left out,
//  sampling that never averages a clipped edge away, the latest picture winning while one is counted, and the panel in
//  the dock: its default place, its switch, older layouts gaining it, the file. Synthetic pictures only; nothing on disk
//  but unique temporary folders, nothing deleted.
//

import CoreGraphics
import LightTableKit
import XCTest

@MainActor
final class HistogramModelTests: XCTestCase {
    private func picture(width: Int, height: Int = 1, _ fill: (CGContext) -> Void) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        fill(context)
        return context.makeImage()!
    }

    private func flat(width: Int, red: CGFloat, green: CGFloat, blue: CGFloat) -> CGImage {
        picture(width: width) { context in
            context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: 1))
        }
    }

    // MARK: Counting

    func testEachChannelAndLumaCountTheirPixelsAndThePaddingIsSkipped() {
        // Two rows of two pixels, each row padded to 12 bytes with 9s that must never be counted.
        let bytes: [UInt8] = [255, 0, 0, 255, 0, 0, 0, 255, 9, 9, 9, 9,
                              255, 255, 255, 255, 10, 20, 30, 255, 9, 9, 9, 9]
        let histogram = bytes.withUnsafeBytes { Histogram(rgba: $0, width: 2, height: 2, stride: 12) }
        XCTAssertEqual(histogram.red[255], 2)
        XCTAssertEqual(histogram.red[0], 1)
        XCTAssertEqual(histogram.red[10], 1)
        XCTAssertEqual(histogram.red[9], 0, "the padding is not a pixel")
        XCTAssertEqual(histogram.green[0], 2)
        XCTAssertEqual(histogram.blue[30], 1)
        XCTAssertEqual(histogram.luma[255], 1, "white is the top bin")
        XCTAssertEqual(histogram.luma[0], 1, "black the bottom one")
        XCTAssertEqual(histogram.luma[54], 1, "pure red is Rec. 709's 0.2126")
        XCTAssertEqual(histogram.luma[19], 1, "10, 20, 30")
        for channel in Histogram.Channel.allCases {
            XCTAssertEqual(histogram.counts(channel).count, Histogram.bins)
            XCTAssertEqual(histogram.counts(channel).reduce(0, +), 4, "\(channel): every pixel once")
        }
    }

    // MARK: The scale

    func testTheEndBinsDoNotSetTheScaleAndAreHeldToTheTop() {
        var histogram = [UInt8]().withUnsafeBytes { Histogram(rgba: $0, width: 0, height: 0, stride: 0) }
        histogram.red[255] = 1000
        histogram.red[100] = 50
        histogram.green[0] = 400
        histogram.blue[128] = 100
        XCTAssertEqual(histogram.peak, 100, "the tallest inner bin of any channel")
        XCTAssertEqual(histogram.heights(.red)[100], 0.5, "the channels share one scale")
        XCTAssertEqual(histogram.heights(.red)[255], 1, "a clipped highlight is held to the top")
        XCTAssertEqual(histogram.heights(.green)[0], 1, "and a clipped shadow")
        XCTAssertEqual(histogram.heights(.blue)[128], 1)
        XCTAssertEqual(histogram.heights(.luma), [Double](repeating: 0, count: Histogram.bins))
    }

    func testOnlyEndBinsOrNothingStillDraw() {
        var histogram = [UInt8]().withUnsafeBytes { Histogram(rgba: $0, width: 0, height: 0, stride: 0) }
        XCTAssertEqual(histogram.peak, 0)
        XCTAssertEqual(histogram.heights(.red), [Double](repeating: 0, count: Histogram.bins), "nothing counted: flat")
        histogram.luma[0] = 30
        histogram.luma[255] = 60
        XCTAssertEqual(histogram.heights(.luma)[255], 1, "black and white only: the ends set the scale")
        XCTAssertEqual(histogram.heights(.luma)[0], 0.5)
    }

    // MARK: Sampling

    func testALargePictureIsSampledSmallWithoutAveragingAnEdge() throws {
        // 1000 x 10, the left half black and the right white: sampled to 512 x 5, every sample is one or the other.
        let image = picture(width: 1000, height: 10) { context in
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 500, height: 10))
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 500, y: 0, width: 500, height: 10))
        }
        let histogram = try XCTUnwrap(Histogram.sampled(image))
        XCTAssertEqual(histogram.luma.reduce(0, +), 512 * 5)
        XCTAssertEqual(histogram.luma[0] + histogram.luma[255], 512 * 5, "no grey from a blend at the edge")
        XCTAssertEqual(histogram.luma[0], 512 * 5 / 2, "half of each")
    }

    func testAnSRGBPictureKeepsItsValues() throws {
        let histogram = try XCTUnwrap(Histogram.sampled(flat(width: 7, red: 200 / 255, green: 100 / 255, blue: 50 / 255)))
        XCTAssertEqual(histogram.red[200], 7)
        XCTAssertEqual(histogram.green[100], 7)
        XCTAssertEqual(histogram.blue[50], 7)
    }

    // MARK: Latest wins

    func testPicturesSentTogetherAreCountedOnceTheLatest() async {
        let widths = Widths()
        let model = HistogramModel { image in widths.add(image.width); return Histogram.sampled(image) }
        let last = flat(width: 3, red: 1, green: 0, blue: 0)
        model.show(flat(width: 1, red: 0, green: 0, blue: 0))
        model.show(flat(width: 2, red: 0, green: 1, blue: 0))
        model.show(last)
        await model.settled()
        XCTAssertEqual(widths.all, [3])
        XCTAssertEqual(model.histogram, Histogram.sampled(last))
    }

    func testWhileOneIsCountedOnlyTheNewestWaits() async {
        let widths = Widths()
        let started = expectation(description: "the first is being counted")
        let (gate, open) = AsyncStream<Void>.makeStream()
        let model = HistogramModel { image in
            widths.add(image.width)
            if image.width == 1 {
                started.fulfill()
                for await _ in gate { break }
            }
            return Histogram.sampled(image)
        }
        let last = flat(width: 3, red: 0, green: 0, blue: 1)
        model.show(flat(width: 1, red: 0, green: 0, blue: 0))
        await fulfillment(of: [started], timeout: 10)
        model.show(flat(width: 2, red: 0, green: 1, blue: 0))
        model.show(last)
        open.yield()
        await model.settled()
        XCTAssertEqual(widths.all, [1, 3], "the middle one was replaced, never counted")
        XCTAssertEqual(model.histogram, Histogram.sampled(last))
    }

    func testNoPictureClearsThePanelAndALateCountIsDropped() async {
        let started = expectation(description: "counting")
        let (gate, open) = AsyncStream<Void>.makeStream()
        let model = HistogramModel { image in
            started.fulfill()
            for await _ in gate { break }
            return Histogram.sampled(image)
        }
        model.show(flat(width: 2, red: 1, green: 1, blue: 1))
        await fulfillment(of: [started], timeout: 10)
        model.show(nil)
        open.yield()
        await model.settled()
        XCTAssertNil(model.histogram, "the photo went while it was counted")
    }

    // MARK: The dock

    func testTheDefaultLayoutPutsTheHistogramOpenAtTheTopOfTheRight() {
        let layout = PanelLayout.spread
        XCTAssertEqual(layout.right, [.histogram, .vectorscope, .presets, .edit])
        XCTAssertFalse(layout.collapsed.contains(.histogram), "its switch starts off, so it is not folded too")
        XCTAssertEqual(layout.shown(.right, photoOpen: true, editorOpen: true), [.presets, .edit], "off until its switch is on")
        XCTAssertEqual(layout.shown(.right, photoOpen: false, editorOpen: true, histogramOpen: true), [.histogram, .presets, .edit])
        XCTAssertEqual(layout.shown(.right, photoOpen: false, editorOpen: false, histogramOpen: true), [.histogram], "it needs no other panel")
        XCTAssertEqual(layout.shown(.left, photoOpen: true, editorOpen: false, navigatorOpen: true, histogramOpen: true), [.photo, .navigator])
        XCTAssertEqual(DockPanel.histogram.title, "Histogram")
        XCTAssertTrue(DockPanel.histogram.collapsible)
        XCTAssertTrue(DockPanel.histogram.boxed)
        let heights = layout.heights([.histogram, .presets, .edit], available: 900)
        XCTAssertEqual(heights[.histogram], DockPanel.histogram.defaultHeight)
        XCTAssertEqual(heights[.presets], EditPanel.presetsBoxHeight, "Presets keeps its box")
    }

    func testALayoutFromBeforeTheHistogramGainsItAboveItsNextDefaultPanel() throws {
        let old = try XCTUnwrap(PanelLayout(json: ["version": 1, "arrangement": 2, "left": ["photo", "navigator"], "right": ["presets", "edit"],
                                                   "collapsed": ["navigator"]] as [String: Any]))
        XCTAssertEqual(old, .spread, "Edit stays the last one, taking the rest")
        let moved = try XCTUnwrap(PanelLayout(json: ["arrangement": 2, "left": ["photo", "navigator", "presets"], "right": ["edit"]] as [String: Any]))
        XCTAssertEqual(moved.right, [.histogram, .vectorscope, .edit])
        let alone = try XCTUnwrap(PanelLayout(json: ["arrangement": 2, "left": ["photo", "presets", "edit"], "right": [String]()] as [String: Any]))
        XCTAssertEqual(alone.right, [.navigator, .histogram, .vectorscope], "nothing after them on that side: the foot")
    }

    func testALayoutNamingTheHistogramKeepsItsPlaceAndItRoundTrips() throws {
        var layout = PanelLayout.spread.moving(.histogram, to: .left, before: .navigator).togglingCollapse(.histogram)
        layout.heights[.histogram] = 180
        let back = try XCTUnwrap(PanelLayout(json: layout.json))
        XCTAssertEqual(back, layout)
        XCTAssertEqual(back.left, [.photo, .histogram, .navigator])
        XCTAssertEqual(back.right, [.vectorscope, .presets, .edit])
        XCTAssertEqual(back.heights[.histogram], 180)
        XCTAssertTrue(back.collapsed.contains(.histogram))
    }

    // MARK: Zones (FB2-HIST)

    func testTheFiveZonesRunDarkestToBrightestAcrossTheWholeWidth() {
        XCTAssertEqual(HistogramZone.allCases.map(\.controlID),
                       ["light.blacks", "light.shadows", "light.exposure", "light.highlights", "light.whites"])
        XCTAssertEqual(HistogramZone.allCases.first?.span.lowerBound, 0)
        XCTAssertEqual(HistogramZone.allCases.last?.span.upperBound, 1)
        for (left, right) in zip(HistogramZone.allCases, HistogramZone.allCases.dropFirst()) {
            XCTAssertEqual(left.span.upperBound, right.span.lowerBound, "no gap and no overlap between \(left) and \(right)")
        }
        XCTAssertEqual(HistogramZone.at(0), .blacks)
        XCTAssertEqual(HistogramZone.at(0.2), .shadows)
        XCTAssertEqual(HistogramZone.at(0.5), .exposure)
        XCTAssertEqual(HistogramZone.at(0.8), .highlights)
        XCTAssertEqual(HistogramZone.at(1), .whites)
        XCTAssertEqual(HistogramZone.at(0.35), .exposure, "a shared edge belongs to the zone on its right")
        XCTAssertEqual(HistogramZone.at(-3), .blacks, "a point past an end is held to it")
        XCTAssertEqual(HistogramZone.at(7), .whites)
    }

    func testADragTakesTheWholeWidthFromTheCentreToOneEndHeldToTheRange() {
        let exposure = Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0,
                               step: 0.01, decimals: 2, track: "centered")
        XCTAssertEqual(HistogramZone.dragged(exposure, from: 0, translation: 100, width: 200), 2.5)
        XCTAssertEqual(HistogramZone.dragged(exposure, from: 1, translation: -40, width: 200), 0)
        XCTAssertEqual(HistogramZone.dragged(exposure, from: 4, translation: 300, width: 200), 5, "held to the range")
        XCTAssertEqual(HistogramZone.dragged(exposure, from: 0, translation: 1, width: 300), 0.02, "held to the decimals")
        XCTAssertEqual(HistogramZone.dragged(exposure, from: 1.5, translation: 50, width: 0), 1.5, "no width moves nothing")
    }

    private func toneSession() async throws -> EditSession {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "LightTableKit/Tests/LightTableKitTests/Fixtures/controls-0.22.0.json")
        let catalogue = try ControlCatalogue.decode(Data(contentsOf: url))
        let folder = FileManager.default.testTemporaryDirectory
            .appending(path: "LightTableHistogramZones/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let raw = folder.appending(path: "IMG.CR2")
        try Data("fake raw".utf8).write(to: raw)
        let environment = EditSession.Environment(settings: { _, _ in "{}" }, base: { _ in [:] }, idle: .seconds(600))
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: environment) { true }
        return try XCTUnwrap(opened)
    }

    func testADragAcrossAZoneMovesItsSliderAsOneUndoStepAndADoubleClickResetsIt() async throws {
        let session = try await toneSession()
        let shadows = try XCTUnwrap(session.catalogue["light.shadows"])
        XCTAssertEqual(HistogramZoneDrag.label(.shadows, session: session), "Shadows 0")

        let drag = try XCTUnwrap(HistogramZoneDrag(.shadows, session: session))
        drag.move(20, width: 200, session: session)
        XCTAssertTrue(session.interacting, "the loupe renders drafts while the zone is dragged, as for the slider")
        drag.move(50, width: 200, session: session)
        drag.end(session: session)
        XCTAssertFalse(session.interacting)
        XCTAssertEqual(session.edits.value(shadows), 25, "each move is measured from where the drag began")
        XCTAssertEqual(HistogramZoneDrag.label(.shadows, session: session), "Shadows 25")

        let second = try XCTUnwrap(HistogramZoneDrag(.shadows, session: session))
        second.move(-20, width: 200, session: session)
        second.end(session: session)
        XCTAssertEqual(session.edits.value(shadows), 15, "a second drag starts from the value the first left")

        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.edits.value(shadows), 25, "one undo takes back the whole second drag")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.edits.value(shadows), 0)
        XCTAssertFalse(session.canUndo)
        XCTAssertTrue(session.redo())

        let exposure = try XCTUnwrap(session.catalogue["light.exposure"])
        session.edit { $0.set(exposure, to: 1.2) }
        HistogramZoneDrag.reset(.shadows, session: session)
        XCTAssertTrue(session.edits.isAtDefault(shadows), "a double-click resets the zone's own slider")
        XCTAssertEqual(session.edits.value(exposure), 1.2, "and no other")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.edits.value(shadows), 25, "the reset is one undo step")
    }

    func testTheWordsNameTheHistogram() {
        XCTAssertTrue(DockWords.all.contains("Histogram"))
        XCTAssertEqual(HistogramWords.all.count, Set(HistogramWords.all).count, "no two words alike")
    }
}

/// The widths a counter was handed, from whichever thread it ran on.
private final class Widths: @unchecked Sendable {
    private let lock = NSLock()
    private var widths: [Int] = []

    func add(_ width: Int) { lock.withLock { widths.append(width) } }
    var all: [Int] { lock.withLock { widths } }
}
