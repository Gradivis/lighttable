//
//  NeuralComposite.swift
//  LightTable
//
//  Neural slice 3d: the saved neural patches drawn over the developed picture, so they show in the loupe (fit, zoomed
//  tile and full size). Each patch was filled on the crop-off picture (crop off, flips kept) and has a rect in that
//  picture's pixels (`NeuralStroke.basis`). On a crop-off picture it is drawn straight; on the cropped picture its
//  corners go through the crop, straighten and flips (`EditGeometry`) as one affine transform.
//
//  Why no warp is mapped: the engine builds the lens and perspective warp into its `Frame` whether or not the crop is
//  applied (lightcraft `Frame::with_lens`), and the crop, straighten and flips sit after it as one affine
//  (`Frame::out_to_oriented`). So the crop-off picture the patch was made on is already warped, and the cropped
//  picture is an affine of that same warped picture. The one exception is Constrain Crop (`geometry.constrain_crop`):
//  with the crop applied and a warp that moves pixels, the engine shrinks the crop rectangle by itself
//  (`Frame::constrain_to_image`), which `EditGeometry` cannot follow, so that case is refused, never drawn wrong.
//
//  Read-only: patches are read with `NeuralPatchStore.read`; nothing is ever written, deleted or replaced. Nothing
//  full-size is kept after a call: the fit and tile pictures are drawn over in place, and the full-size picture is
//  copied once into the buffer it is returned in.
//

import CoreGraphics
import Foundation
import LightTableKit

enum NeuralComposite {
    /// One saved stroke's patch, as the composite needs it.
    struct Patch: Equatable, Sendable {
        var id: String
        var basis: NeuralStroke.Size
        var rect: PixelRect
        /// The edits under it changed since it was filled (3e shows the badge). Stale patches still draw.
        var stale: Bool
    }

    /// The cropped picture's framing as the settings document holds it.
    struct Framing: Equatable, Sendable {
        var crop = CGRect(x: 0, y: 0, width: 1, height: 1)
        var angle: Double = 0
        var flipH = false
        var flipV = false
        var constrainCrop = false

        init(crop: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1), angle: Double = 0, flipH: Bool = false, flipV: Bool = false,
             constrainCrop: Bool = false) {
            self.crop = crop
            self.angle = angle
            self.flipH = flipH
            self.flipV = flipV
            self.constrainCrop = constrainCrop
        }

        /// Nil when the text is not a settings document.
        init?(settings text: String) {
            guard let geometry = EditGeometry(settings: text, source: CGSize(width: 1, height: 1)),
                  let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return nil }
            let constrain = (object["geometry"] as? [String: Any])?["constrain_crop"] as? Bool ?? false
            self.init(crop: geometry.crop, angle: geometry.angle, flipH: geometry.flipH, flipV: geometry.flipV, constrainCrop: constrain)
        }

        /// The framing over a crop-off picture of `basis` pixels: that picture is the oriented (and warped) photo, so
        /// the user's orientation is already in it.
        func geometry(basis: CGSize) -> EditGeometry {
            EditGeometry(source: basis, crop: crop, angle: angle, flipH: flipH, flipV: flipV)
        }
    }

    /// What a render carries of the neural layer: which strokes, where their patches are, and the framing.
    struct Layer: Equatable, Sendable {
        var sidecar: URL
        var patches: [Patch]
        /// Nil when there is no settings document (the CLI path).
        var framing: Framing?

        var strokeIDs: [String] { patches.map(\.id) }

        /// Why nothing is drawn on a picture of `target`, or nil when the layer can be drawn.
        func refusal(for target: Target) -> Refusal? {
            if target.cropOff { return nil }
            guard let framing else { return .noFraming }
            return framing.constrainCrop ? .constrainedCrop : nil
        }
    }

    enum Refusal: String, Equatable, Sendable {
        /// No settings document, so the crop the picture was made with is not known.
        case noFraming
        /// Constrain Crop is on: with a warp the engine moves the crop by itself, so a patch would land in the wrong place.
        case constrainedCrop
    }

    /// The picture drawn over: `frame` is the whole picture's size, `window` the part of it the buffer holds (a zoomed
    /// tile), `cropOff` whether it is the crop-off picture.
    typealias Target = RenderTarget

    /// What one call did: the strokes drawn, the ones whose patch file is missing or unreadable, the stale ones among
    /// those drawn, why nothing was drawn, and the bytes the call allocated beyond the picture it was given.
    struct Report: Equatable, Sendable {
        var drawn: [String] = []
        var missing: [String] = []
        var stale: [String] = []
        var refusal: Refusal?
        var extraBytes = 0
    }

    typealias Reader = (_ id: String, _ sidecar: URL) -> NeuralPatch?

    static func storeRead(_ id: String, _ sidecar: URL) -> NeuralPatch? { NeuralPatchStore.read(id: id, sidecar: sidecar) }

    // MARK: Which strokes

    /// The session's strokes as a layer, nil when it has none. A stroke whose rect is not four numbers is left out.
    @MainActor
    static func layer(of session: EditSession) -> Layer? {
        layer(strokes: session.neuralStrokes, state: session.history.current, sidecar: session.patchSidecar)
    }

    static func layer(strokes: [NeuralStroke], state: EditState, sidecar: URL, engineVersion: String = PreviewKey.engineVersion) -> Layer? {
        let patches = strokes.compactMap { stroke -> Patch? in
            guard stroke.rect.count == 4 else { return nil }
            let rect = PixelRect(x: stroke.rect[0], y: stroke.rect[1], width: stroke.rect[2], height: stroke.rect[3])
            let current = NeuralSettingsHash.hash(of: state, engineVersion: engineVersion, under: stroke.under)
            return Patch(id: stroke.id, basis: stroke.basis, rect: rect, stale: stroke.isStale(against: current))
        }
        guard !patches.isEmpty else { return nil }
        return Layer(sidecar: sidecar, patches: patches, framing: state.document.flatMap(Framing.init(settings:)))
    }

    // MARK: Where

    /// A point of the crop-off picture the patch was made on (`basis` pixels) in the target buffer's pixels.
    static func point(fromBasis point: CGPoint, basis: CGSize, framing: Framing?, target: Target) -> CGPoint {
        let placed: CGPoint
        if target.cropOff {
            placed = CGPoint(x: ratio(point.x * target.frame.width, basis.width), y: ratio(point.y * target.frame.height, basis.height))
        } else {
            let framing = framing ?? Framing()
            // The crop-off picture keeps the flips; the oriented frame has none.
            let oriented = CGPoint(x: framing.flipH ? basis.width - point.x : point.x, y: framing.flipV ? basis.height - point.y : point.y)
            let geometry = framing.geometry(basis: basis)
            placed = geometry.output(fromStraightened: geometry.straightened(fromOriented: oriented), size: target.frame)
        }
        guard let window = target.window else { return placed }
        return CGPoint(x: placed.x - CGFloat(window.x), y: placed.y - CGFloat(window.y))
    }

    /// The affine from a `width` x `height` patch image's pixels to the target buffer's, through three of its rect's corners.
    static func placement(of patch: Patch, width: Int, height: Int, framing: Framing?, target: Target) -> CGAffineTransform {
        let basis = CGSize(width: patch.basis.w, height: patch.basis.h)
        let r = patch.rect
        let corners = [CGPoint(x: r.x, y: r.y), CGPoint(x: r.x + r.width, y: r.y), CGPoint(x: r.x, y: r.y + r.height)]
            .map { point(fromBasis: $0, basis: basis, framing: framing, target: target) }
        let (w, h) = (CGFloat(max(width, 1)), CGFloat(max(height, 1)))
        return CGAffineTransform(a: (corners[1].x - corners[0].x) / w, b: (corners[1].y - corners[0].y) / w,
                                 c: (corners[2].x - corners[0].x) / h, d: (corners[2].y - corners[0].y) / h,
                                 tx: corners[0].x, ty: corners[0].y)
    }

    private static func ratio(_ value: CGFloat, _ length: CGFloat) -> CGFloat { length == 0 ? 0 : value / length }

    // MARK: Drawing

    /// Draws the layer's patches, oldest first, over `image` in place (straight-alpha over). A refused layer or a
    /// missing patch draws nothing for it.
    @discardableResult
    static func apply(_ layer: Layer?, to image: inout RenderedImage, target: Target, read: Reader = storeRead) -> Report {
        var report = Report()
        guard let layer else { return report }
        if let refusal = layer.refusal(for: target) {
            report.refusal = refusal
            return report
        }
        for patch in layer.patches {
            guard let pixels = read(patch.id, layer.sidecar), pixels.width > 0, pixels.height > 0,
                  pixels.rgba.count >= pixels.width * pixels.height * 4 else {
                report.missing.append(patch.id)
                continue
            }
            report.extraBytes = max(report.extraBytes, pixels.rgba.count)
            let placed = placement(of: patch, width: pixels.width, height: pixels.height, framing: layer.framing, target: target)
            guard draw(pixels, placed: placed, into: &image) else { continue }
            report.drawn.append(patch.id)
            if patch.stale { report.stale.append(patch.id) }
        }
        return report
    }

    /// The full-size picture with the layer drawn over it. The same image (nothing allocated) when there is nothing to
    /// draw; otherwise one copy of it, in which the patches are drawn and which the result holds.
    static func apply(_ layer: Layer?, to image: CGImage, cropOff: Bool, read: Reader = storeRead) -> (image: CGImage, report: Report) {
        guard let layer, !layer.patches.isEmpty else { return (image, Report()) }
        let target = Target(frame: CGSize(width: image.width, height: image.height), cropOff: cropOff)
        if let refusal = layer.refusal(for: target) { return (image, Report(refusal: refusal)) }
        guard var copy = rendered(image) else { return (image, Report()) }
        var report = apply(layer, to: &copy, target: target, read: read)
        guard !report.drawn.isEmpty, let drawn = EditPanel.image(copy) else { return (image, report) }
        report.extraBytes += copy.rgba.count
        return (drawn, report)
    }

    /// `image` as the engine's RGBA (premultiplied, alpha last).
    static func rendered(_ image: CGImage) -> RenderedImage? {
        let (w, h) = (image.width, image.height)
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var data = Data(count: w * h * 4)
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? RenderedImage(width: w, height: h, stride: w * 4, rgba: data, requestID: 0) : nil
    }

    /// Straight-alpha over of `patch` placed by `placed`, bilinear with the colour weighted by alpha so no dark fringe
    /// shows at a feathered edge. Only the patch's bounding box in the target is visited. False when it lands outside.
    static func draw(_ patch: NeuralPatch, placed: CGAffineTransform, into image: inout RenderedImage) -> Bool {
        let det = placed.a * placed.d - placed.b * placed.c
        guard det != 0, det.isFinite else { return false }
        let inverse = placed.inverted()
        let box = CGRect(x: 0, y: 0, width: patch.width, height: patch.height).applying(placed)
        let x0 = max(0, Int(box.minX.rounded(.down))), x1 = min(image.width, Int(box.maxX.rounded(.up)))
        let y0 = max(0, Int(box.minY.rounded(.down))), y1 = min(image.height, Int(box.maxY.rounded(.up)))
        guard x0 < x1, y0 < y1, image.rgba.count >= image.stride * image.height else { return false }
        let (pw, ph, stride) = (patch.width, patch.height, image.stride)
        patch.rgba.withUnsafeBufferPointer { src in
            image.rgba.withUnsafeMutableBytes { raw in
                let dst = raw.bindMemory(to: UInt8.self)
                for y in y0..<y1 {
                    for x in x0..<x1 {
                        let p = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5).applying(inverse)
                        let fx = p.x - 0.5, fy = p.y - 0.5
                        let ix = Int(fx.rounded(.down)), iy = Int(fy.rounded(.down))
                        let tx = fx - Double(ix), ty = fy - Double(iy)
                        var (r, g, b, a) = (0.0, 0.0, 0.0, 0.0)
                        func take(_ sx: Int, _ sy: Int, _ weight: Double) {
                            guard weight > 0, sx >= 0, sy >= 0, sx < pw, sy < ph else { return }
                            let o = (sy * pw + sx) * 4
                            let w = Double(src[o + 3]) / 255 * weight
                            r += Double(src[o]) * w
                            g += Double(src[o + 1]) * w
                            b += Double(src[o + 2]) * w
                            a += w
                        }
                        take(ix, iy, (1 - tx) * (1 - ty))
                        take(ix + 1, iy, tx * (1 - ty))
                        take(ix, iy + 1, (1 - tx) * ty)
                        take(ix + 1, iy + 1, tx * ty)
                        guard a > 0 else { continue }
                        let d = y * stride + x * 4
                        let keep = 1 - min(a, 1)
                        dst[d] = UInt8(clamping: Int((r + Double(dst[d]) * keep).rounded()))
                        dst[d + 1] = UInt8(clamping: Int((g + Double(dst[d + 1]) * keep).rounded()))
                        dst[d + 2] = UInt8(clamping: Int((b + Double(dst[d + 2]) * keep).rounded()))
                        dst[d + 3] = UInt8(clamping: Int((min(a, 1) * 255 + Double(dst[d + 3]) * keep).rounded()))
                    }
                }
            }
        }
        return true
    }
}

/// Kit seam S1: the saved strokes are what the kit's render queue draws over a picture.
extension NeuralComposite.Layer: RenderOverlay {
    func draw(on picture: inout RenderedImage, target: RenderTarget) {
        NeuralComposite.apply(self, to: &picture, target: target)
    }
}

extension EditRenderQueue.Job {
    /// The session's edits as they are now, with its neural strokes drawn over the picture.
    @MainActor
    static func of(_ session: EditSession, drafts: Bool, region: LoupeZoom.Region? = nil, cropTool: Bool = false,
                   fitEdge: Int = EditPanel.renderLongEdge, fitBox: FitRenderSize.Box? = nil) -> Self {
        of(session, drafts: drafts, region: region, cropTool: cropTool, fitEdge: fitEdge, fitBox: fitBox,
           overlay: NeuralComposite.layer(of: session))
    }
}
