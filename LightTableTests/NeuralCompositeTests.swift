import XCTest
import LightTableKit

//
//  Neural slice 3d: the saved patches drawn over the developed picture, from the loupe's side: the render queue's
//  picture, the crop-off and cropped framings, a zoomed tile, a missing file, a stale stroke, the Constrain Crop
//  refusal, and what a full-size call costs in memory. Synthetic pixels only; the one file test writes in a temp folder.
//

@MainActor
final class NeuralCompositeTests: XCTestCase {
    private let comp3dSidecar = URL(fileURLWithPath: "/nonexistent/comp3d/photo.xmp")
    private let comp3dID = "6f1d2c3b-0000-4000-8000-000000000001"

    /// A checkerboard patch (red and blue), so a fill is visible and never smoothed away.
    private func comp3dChecker(_ w: Int, _ h: Int, alpha: UInt8 = 255) -> NeuralPatch {
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let o = (y * w + x) * 4
                let red = (x + y) % 2 == 0
                rgba[o] = red ? 220 : 10
                rgba[o + 1] = 30
                rgba[o + 2] = red ? 10 : 230
                rgba[o + 3] = alpha
            }
        }
        return NeuralPatch(width: w, height: h, rgba: rgba)
    }

    private func comp3dGrey(_ w: Int, _ h: Int, requestID: UInt64 = 0) -> RenderedImage {
        var rgba = Data(repeating: 128, count: w * h * 4)
        rgba.withUnsafeMutableBytes { raw in
            for i in stride(from: 3, to: raw.count, by: 4) { raw[i] = 255 }
        }
        return RenderedImage(width: w, height: h, stride: w * 4, rgba: rgba, requestID: requestID)
    }

    private func comp3dPixel(_ image: RenderedImage, _ x: Int, _ y: Int) -> [UInt8] {
        let o = y * image.stride + x * 4
        return Array(image.rgba[o..<(o + 4)])
    }

    private func comp3dLayer(rect: PixelRect, basis: NeuralStroke.Size = .init(w: 100, h: 80), framing: NeuralComposite.Framing? = .init(),
                             stale: Bool = false, id: String? = nil) -> NeuralComposite.Layer {
        NeuralComposite.Layer(sidecar: comp3dSidecar, patches: [.init(id: id ?? comp3dID, basis: basis, rect: rect, stale: stale)], framing: framing)
    }

    // MARK: Crop-off picture: straight

    func testOnTheCropOffPictureAPatchDrawsStraightAtItsRect() {
        var image = comp3dGrey(100, 80)
        let patch = comp3dChecker(4, 4)
        let report = NeuralComposite.apply(comp3dLayer(rect: PixelRect(x: 10, y: 20, width: 4, height: 4)), to: &image,
                                           target: .init(frame: CGSize(width: 100, height: 80), cropOff: true), read: { _, _ in patch })
        XCTAssertEqual(report.drawn, [comp3dID])
        XCTAssertEqual(comp3dPixel(image, 10, 20), [220, 30, 10, 255], "the patch's first pixel lands on the rect's corner")
        XCTAssertEqual(comp3dPixel(image, 11, 20), [10, 30, 230, 255], "and the checkerboard is not smoothed")
        XCTAssertEqual(comp3dPixel(image, 13, 23), [220, 30, 10, 255])
        XCTAssertEqual(comp3dPixel(image, 9, 20), [128, 128, 128, 255], "nothing outside the rect")
        XCTAssertEqual(comp3dPixel(image, 14, 24), [128, 128, 128, 255])
    }

    func testHalfAlphaIsStraightAlphaOver() {
        var image = comp3dGrey(100, 80)
        let patch = comp3dChecker(2, 2, alpha: 128)
        NeuralComposite.apply(comp3dLayer(rect: PixelRect(x: 0, y: 0, width: 2, height: 2)), to: &image,
                              target: .init(frame: CGSize(width: 100, height: 80), cropOff: true), read: { _, _ in patch })
        let a = 128.0 / 255
        let want = [220 * a + 128 * (1 - a), 30 * a + 128 * (1 - a), 10 * a + 128 * (1 - a)].map { UInt8($0.rounded()) }
        XCTAssertEqual(Array(comp3dPixel(image, 0, 0).prefix(3)), want, "colour * alpha + under * (1 - alpha), not premultiplied twice")
        XCTAssertEqual(comp3dPixel(image, 0, 0)[3], 255, "the picture stays opaque")
    }

    func testOnAFitCropOffPictureThePatchIsScaledToTheFit() {
        let layer = comp3dLayer(rect: PixelRect(x: 10, y: 20, width: 4, height: 4))
        let target = NeuralComposite.Target(frame: CGSize(width: 50, height: 40), cropOff: true)
        let placed = NeuralComposite.placement(of: layer.patches[0], width: 4, height: 4, framing: layer.framing, target: target)
        XCTAssertEqual(CGPoint.zero.applying(placed), CGPoint(x: 5, y: 10))
        XCTAssertEqual(CGPoint(x: 4, y: 4).applying(placed), CGPoint(x: 7, y: 12))
    }

    // MARK: Cropped picture: through EditGeometry

    func testOnTheCroppedPictureTheCornersGoThroughCropStraightenAndFlips() {
        let framing = NeuralComposite.Framing(crop: CGRect(x: 0.2, y: 0.25, width: 0.5, height: 0.5), angle: 7, flipH: true, flipV: false)
        let layer = comp3dLayer(rect: PixelRect(x: 30, y: 20, width: 8, height: 6), framing: framing)
        let size = CGSize(width: 60, height: 48)
        let target = NeuralComposite.Target(frame: size, cropOff: false)
        let placed = NeuralComposite.placement(of: layer.patches[0], width: 8, height: 6, framing: framing, target: target)
        let g = EditGeometry(source: CGSize(width: 100, height: 80), crop: framing.crop, angle: 7, flipH: true)
        func expected(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            // The crop-off picture keeps the flip: unflip it to the oriented frame, then the engine's own way to the output.
            g.output(fromStraightened: g.straightened(fromOriented: CGPoint(x: 100 - x, y: y)), size: size)
        }
        for (corner, basis) in [(CGPoint(x: 0, y: 0), (30.0, 20.0)), (CGPoint(x: 8, y: 0), (38.0, 20.0)),
                                (CGPoint(x: 0, y: 6), (30.0, 26.0)), (CGPoint(x: 8, y: 6), (38.0, 26.0)), (CGPoint(x: 4, y: 3), (34.0, 23.0))] {
            let got = corner.applying(placed), want = expected(basis.0, basis.1)
            XCTAssertEqual(got.x, want.x, accuracy: 1e-9, "\(corner)")
            XCTAssertEqual(got.y, want.y, accuracy: 1e-9, "\(corner): the whole chain is one affine, so the fourth corner and the centre agree too")
        }
    }

    func testACroppedPictureIsDrawnOverAtTheMappedPlace() {
        let framing = NeuralComposite.Framing(crop: CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5))
        var image = comp3dGrey(50, 40)
        let patch = comp3dChecker(4, 4)
        let report = NeuralComposite.apply(comp3dLayer(rect: PixelRect(x: 60, y: 50, width: 4, height: 4), framing: framing), to: &image,
                                           target: .init(frame: CGSize(width: 50, height: 40), cropOff: false), read: { _, _ in patch })
        XCTAssertEqual(report.drawn, [comp3dID])
        XCTAssertEqual(comp3dPixel(image, 10, 10), [220, 30, 10, 255], "(60, 50) of the crop-off picture is (10, 10) of the crop")
        XCTAssertEqual(comp3dPixel(image, 11, 10), [10, 30, 230, 255])
    }

    func testAZoomedTileIsTheWindowOfItsFrame() {
        var image = comp3dGrey(20, 20)
        let patch = comp3dChecker(4, 4)
        let target = NeuralComposite.Target(frame: CGSize(width: 100, height: 80), window: PixelRect(x: 5, y: 15, width: 20, height: 20), cropOff: false)
        NeuralComposite.apply(comp3dLayer(rect: PixelRect(x: 10, y: 20, width: 4, height: 4)), to: &image, target: target, read: { _, _ in patch })
        XCTAssertEqual(comp3dPixel(image, 5, 5), [220, 30, 10, 255], "the frame's (10, 20) is the tile's (5, 5)")
        XCTAssertEqual(comp3dPixel(image, 4, 5), [128, 128, 128, 255])
    }

    // MARK: Missing, stale, refused

    func testAMissingPatchDrawsNothingAndDoesNotCrash() {
        var image = comp3dGrey(100, 80)
        let before = image
        let report = NeuralComposite.apply(comp3dLayer(rect: PixelRect(x: 10, y: 20, width: 4, height: 4)), to: &image,
                                           target: .init(frame: CGSize(width: 100, height: 80), cropOff: false))
        XCTAssertEqual(report.missing, [comp3dID], "no file at the sidecar's patch folder")
        XCTAssertEqual(report.drawn, [])
        XCTAssertEqual(image, before)
    }

    func testAStaleStrokeStillDrawsAndIsFlaggedInTheData() throws {
        let document = #"{"crop":{"geometry":{"rect":{"x0":0,"y0":0,"x1":1,"y1":1}}}}"#
        let state = EditState(document: document, controls: EditSettings())
        let model = NeuralStroke.Model(id: "comp3d", version: "1", adapter: "none")
        let fresh = NeuralSettingsHash.hash(of: state, engineVersion: PreviewKey.engineVersion)
        let strokes = [
            NeuralStroke(id: comp3dID, points: [[0.1, 0.1]], size: 0.05, feather: 0.5, model: model, basis: .init(w: 100, h: 80),
                         rect: [10, 20, 4, 4], settingsHash: "made-over-older-edits", created: "2026-11-28T00:00:00Z"),
            NeuralStroke(id: "6f1d2c3b-0000-4000-8000-000000000002", points: [[0.5, 0.5]], size: 0.05, feather: 0.5, model: model,
                         basis: .init(w: 100, h: 80), rect: [50, 50, 4, 4], settingsHash: fresh, created: "2026-11-28T00:00:00Z"),
        ]
        let layer = try XCTUnwrap(NeuralComposite.layer(strokes: strokes, state: state, sidecar: comp3dSidecar))
        XCTAssertEqual(layer.patches.map(\.stale), [true, false])
        var image = comp3dGrey(100, 80)
        let patch = comp3dChecker(4, 4)
        let report = NeuralComposite.apply(layer, to: &image, target: .init(frame: CGSize(width: 100, height: 80), cropOff: false), read: { _, _ in patch })
        XCTAssertEqual(report.drawn.count, 2, "a stale patch still draws")
        XCTAssertEqual(report.stale, [comp3dID])
        XCTAssertNil(NeuralComposite.layer(strokes: [], state: state, sidecar: comp3dSidecar), "no strokes, no layer")
    }

    func testAWarpWithoutConstrainCropIsDrawnBecauseTheCropOffPictureIsAlreadyWarped() throws {
        let text = #"{"geometry":{"vertical":20,"rotate":2},"optics":{"distortion":30},"crop":{"geometry":{"rect":{"x0":0.1,"y0":0.1,"x1":0.9,"y1":0.9},"angle":3}}}"#
        let framing = try XCTUnwrap(NeuralComposite.Framing(settings: text))
        XCTAssertFalse(framing.constrainCrop)
        XCTAssertEqual(framing.angle, 3)
        XCTAssertEqual(framing.crop.minX, 0.1, accuracy: 1e-12)
        let layer = comp3dLayer(rect: PixelRect(x: 10, y: 20, width: 4, height: 4), framing: framing)
        XCTAssertNil(layer.refusal(for: .init(frame: CGSize(width: 80, height: 64), cropOff: false)))
    }

    func testConstrainCropRefusesTheCroppedPictureOnly() throws {
        let text = #"{"geometry":{"vertical":20,"constrain_crop":true}}"#
        let framing = try XCTUnwrap(NeuralComposite.Framing(settings: text))
        XCTAssertTrue(framing.constrainCrop)
        let layer = comp3dLayer(rect: PixelRect(x: 10, y: 20, width: 4, height: 4), framing: framing)
        let patch = comp3dChecker(4, 4)
        var cropped = comp3dGrey(100, 80)
        let before = cropped
        let refused = NeuralComposite.apply(layer, to: &cropped, target: .init(frame: CGSize(width: 100, height: 80), cropOff: false), read: { _, _ in patch })
        XCTAssertEqual(refused.refusal, .constrainedCrop)
        XCTAssertEqual(cropped, before, "nothing drawn where the engine moves the crop by itself")
        var cropOff = comp3dGrey(100, 80)
        let drawn = NeuralComposite.apply(layer, to: &cropOff, target: .init(frame: CGSize(width: 100, height: 80), cropOff: true), read: { _, _ in patch })
        XCTAssertNil(drawn.refusal, "the crop-off picture has no crop to constrain")
        XCTAssertEqual(drawn.drawn, [comp3dID])
    }

    func testNoDocumentRefusesTheCroppedPicture() {
        let layer = comp3dLayer(rect: PixelRect(x: 10, y: 20, width: 4, height: 4), framing: nil)
        XCTAssertEqual(layer.refusal(for: .init(frame: CGSize(width: 10, height: 10), cropOff: false)), .noFraming)
        XCTAssertNil(layer.refusal(for: .init(frame: CGSize(width: 10, height: 10), cropOff: true)))
    }

    // MARK: The render queue

    func testTheStrokeIDsArePartOfTheJobKey() {
        let one = comp3dLayer(rect: PixelRect(x: 10, y: 20, width: 4, height: 4))
        let other = comp3dLayer(rect: PixelRect(x: 10, y: 20, width: 4, height: 4), id: "6f1d2c3b-0000-4000-8000-000000000009")
        XCTAssertNotEqual(EditRenderQueue.Job(arguments: [], overlay: one), EditRenderQueue.Job(arguments: [], overlay: other))
        XCTAssertNotEqual(EditRenderQueue.Job(arguments: [], overlay: one), EditRenderQueue.Job(arguments: [], overlay: nil), "undoing the last stroke")
        XCTAssertEqual(EditRenderQueue.Job(arguments: [], overlay: one), EditRenderQueue.Job(arguments: [], overlay: one))
    }

    func testTheQueueDrawsTheSavedPatchBeforeThePictureIsReturned() async throws {
        let folder = FileManager.default.testTemporaryDirectory.appendingPathComponent("comp3d-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sidecar = folder.appendingPathComponent("photo.xmp")
        try NeuralPatchStore.write(comp3dChecker(4, 4), id: comp3dID, sidecar: sidecar)
        var layer = comp3dLayer(rect: PixelRect(x: 10, y: 20, width: 4, height: 4))
        layer.sidecar = sidecar
        let queue = EditRenderQueue { _, requestID in Self.comp3dGreyOffMain(100, 80, requestID: requestID) }
        let outcome = await queue.submit(EditRenderQueue.Job(arguments: [], cropTool: true, overlay: layer))
        guard case let .picture(picture) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(comp3dPixel(picture, 10, 20), [220, 30, 10, 255])
        XCTAssertEqual(comp3dPixel(picture, 11, 20), [10, 30, 230, 255])
        let zoomed = EditRenderQueue.Job(arguments: [], region: LoupeZoom.Region(frameWidth: 100, frameHeight: 80, window: PixelRect(x: 5, y: 15, width: 20, height: 20)),
                                         overlay: layer)
        XCTAssertEqual(zoomed.target(for: comp3dGrey(20, 20)), .init(frame: CGSize(width: 100, height: 80), window: PixelRect(x: 5, y: 15, width: 20, height: 20), cropOff: false))
    }

    private nonisolated static func comp3dGreyOffMain(_ w: Int, _ h: Int, requestID: UInt64) -> RenderedImage {
        var rgba = Data(repeating: 128, count: w * h * 4)
        rgba.withUnsafeMutableBytes { raw in
            for i in stride(from: 3, to: raw.count, by: 4) { raw[i] = 255 }
        }
        return RenderedImage(width: w, height: h, stride: w * 4, rgba: rgba, requestID: requestID)
    }

    // MARK: Cost (proof 2)

    private func comp3dFootprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }

    /// A 5760 x 3840 picture (about 88.5 MB) drawn over in place: the call allocates only the patch, and nothing full-size
    /// is left behind. The CGImage (full-size) path copies once into the picture it returns, and keeps nothing else.
    func testAFullSizeCompositeAllocatesOnlyThePatchAndKeepsNoFullSizeBuffer() {
        let (w, h) = (5760, 3840)
        let full = w * h * 4
        let patch = comp3dChecker(256, 256)
        let layer = comp3dLayer(rect: PixelRect(x: 1000, y: 1000, width: 256, height: 256), basis: .init(w: w, h: h))
        let target = NeuralComposite.Target(frame: CGSize(width: w, height: h), cropOff: true)
        var image = comp3dGrey(w, h)
        let before = comp3dFootprint()
        let report = NeuralComposite.apply(layer, to: &image, target: target, read: { _, _ in patch })
        let after = comp3dFootprint()
        XCTAssertEqual(report.drawn, [comp3dID])
        XCTAssertEqual(report.extraBytes, 256 * 256 * 4, "only the decoded patch")
        XCTAssertLessThan(after - before, 16 << 20, "drawn in place: no copy of the \(full >> 20) MB picture (grew \((after - before) >> 20) MB)")
        print("comp3d in place: picture \(full) bytes, extra by report \(report.extraBytes), footprint growth \(after - before)")

        var cgReport = NeuralComposite.Report()
        let settled: Int
        do {
            let source = EditPanel.image(image)!
            let start = comp3dFootprint()
            autoreleasepool {
                let (drawn, report) = NeuralComposite.apply(layer, to: source, cropOff: true, read: { _, _ in patch })
                cgReport = report
                XCTAssertEqual(drawn.width, w)
            }
            settled = comp3dFootprint() - start
        }
        XCTAssertEqual(cgReport.extraBytes, full + 256 * 256 * 4, "one full-size copy while converting, plus the patch")
        // Not asserted: whether the OS has taken the freed copy back by now is not something phys_footprint promises. The
        // composite stores nothing, so the copy lives only as long as the picture it returns.
        print("comp3d full size: peak extra by report \(cgReport.extraBytes), left after the call \(settled)")
        let untouched = NeuralComposite.apply(nil, to: EditPanel.image(image)!, cropOff: true)
        XCTAssertEqual(untouched.report, NeuralComposite.Report(), "no strokes: the engine's picture as it is, nothing allocated")
    }
}
