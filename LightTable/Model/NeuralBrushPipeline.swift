//
//  NeuralBrushPipeline.swift
//  LightTable
//
//  Neural brush, slice 1: one stroke in, one filled patch out. Plans the crops, calls the filler tile by tile in
//  painting order (each tile sees the fills before it), blends each fill in, and returns only the pixels under the
//  stroke's bounding rectangle. The source picture is never changed; later slices cache the patch and composite it.
//

import CoreGraphics
import Foundation
import LightTableKit

/// A filled stroke as a layer: 8-bit sRGB RGBA, rows top to bottom, no padding, NOT premultiplied. Alpha is the
/// feathered blend weight (255 well inside the mask, 0 outside it), so laying it over the source with
/// `source * (1 - a) + rgb * a` gives back the blended pixels.
struct NeuralPatch: Equatable, Sendable {
    let width: Int
    let height: Int
    var rgba: [UInt8]

    init(width: Int, height: Int, rgba: [UInt8]) {
        precondition(width >= 0 && height >= 0 && rgba.count == width * height * 4, "NeuralPatch size does not match its bytes")
        self.width = width
        self.height = height
        self.rgba = rgba
    }
}

/// Fills a brush stroke with any InpaintFiller.
enum NeuralBrushPipeline {
    /// The filled pixels for `stroke` on `image`, covering exactly `rect` (the grown mask's bounding rectangle,
    /// clamped to the picture). Pixels in the patch outside the grown mask are the source's own bytes.
    static func fillStroke(image: PixelCrop, stroke: BrushStroke, filler: any InpaintFiller) async throws -> (patch: PixelCrop, rect: CGRect) {
        let run = try await fill(image: image, stroke: stroke, filler: filler, coverage: false)
        return (run.canvas.cropped(to: run.patchRect), run.rect)
    }

    /// The same fill as `fillStroke`, as a layer with its coverage in alpha (see NeuralPatch), over the same `rect`.
    /// Where tiles overlap, their layers are stacked the way the tiles were blended, one over the next.
    /// HEAL-UX-i2: `image` may be only a region of the `frame`-sized picture, its top left at `origin`, as long as it holds
    /// the plan's `area`; the stroke and the rect are in the whole frame's pixels.
    static func fillStrokeWithCoverage(image: PixelCrop, origin: (x: Int, y: Int) = (0, 0), frame: NeuralStroke.Size? = nil,
                                       stroke: BrushStroke, filler: any InpaintFiller) async throws -> (patch: NeuralPatch, rect: CGRect) {
        let run = try await fill(image: image, origin: origin, frame: frame, stroke: stroke, filler: filler, coverage: true)
        let p = run.patchRect, areaWidth = run.canvas.width
        var rgba = [UInt8](repeating: 0, count: p.width * p.height * 4)
        for row in 0..<p.height {
            for col in 0..<p.width {
                let i = (p.y + row) * areaWidth + p.x + col, o = (row * p.width + col) * 4
                for c in 0..<3 { rgba[o + c] = BrushBlend.byte(run.layer[c][i]) }
                rgba[o + 3] = BrushBlend.byte(run.cover[i] * 255)
            }
        }
        return (NeuralPatch(width: p.width, height: p.height, rgba: rgba), run.rect)
    }

    private struct Run {
        var canvas: PixelCrop
        var layer: BrushBlend.Planes
        var cover: [Float]
        var patchRect: FillRect
        var rect: CGRect
    }

    /// The part of the picture a plan reads: its stroke's rectangle and every tile's crop.
    static func area(of plan: NeuralBrushPlan) -> FillRect { plan.tiles.reduce(plan.strokeRect) { $0.union($1.crop) } }

    private static func fill(image: PixelCrop, origin: (x: Int, y: Int) = (0, 0), frame: NeuralStroke.Size? = nil, stroke: BrushStroke,
                             filler: any InpaintFiller, coverage: Bool) async throws -> Run {
        let (w, h) = frame.map { ($0.w, $0.h) } ?? (image.width, image.height)
        let plan = try NeuralBrushPlanner.plan(stroke, imageWidth: w, imageHeight: h, cap: filler.maxCropEdge)
        let area = area(of: plan)
        let inImage = FillRect(x: area.x - origin.x, y: area.y - origin.y, width: area.width, height: area.height)
        guard inImage.x >= 0, inImage.y >= 0, inImage.maxX <= image.width, inImage.maxY <= image.height else { throw InpaintFillError.badFillSize }
        var canvas = image.cropped(to: inImage)
        var layer = coverage ? BrushBlend.planes(canvas) : []
        var cover = [Float](repeating: 0, count: coverage ? area.width * area.height : 0)
        for (index, tile) in plan.tiles.enumerated() {
            try Task.checkCancellation()
            let mask = NeuralBrushPlanner.mask(points: tile.points, radius: plan.radius, in: tile.crop)
            guard !mask.isEmpty else { continue }
            let local = FillRect(x: tile.crop.x - area.x, y: tile.crop.y - area.y, width: tile.crop.width, height: tile.crop.height)
            let crop = canvas.cropped(to: local)
            let filled = try await filler.fill(crop, mask: mask)
            guard filled.width == crop.width, filled.height == crop.height else { throw InpaintFillError.badFillSize }
            try Task.checkCancellation()
            let seed = NeuralBrushTuning.seed &+ UInt64(index)
            if coverage {
                // One layer per tile: blending it is exactly what compose does, so the canvas is the same as without coverage.
                guard let layered = BrushBlend.layer(original: crop, fill: filled, mask: mask, feather: plan.feather, seed: seed) else { continue }
                canvas.paste(BrushBlend.blended(crop, layer: layered, mask: mask), atX: local.x, y: local.y)
                stack(layered.fill, alpha: layered.alpha, width: local.width, height: local.height, atX: local.x, y: local.y,
                      onto: &layer, cover: &cover, areaWidth: area.width)
            } else {
                let blended = BrushBlend.compose(original: crop, fill: filled, mask: mask, feather: plan.feather, seed: seed)
                canvas.paste(blended, atX: local.x, y: local.y)
            }
        }
        let patchRect = FillRect(x: plan.strokeRect.x - area.x, y: plan.strokeRect.y - area.y,
                                  width: plan.strokeRect.width, height: plan.strokeRect.height)
        return Run(canvas: canvas, layer: layer, cover: cover, patchRect: patchRect, rect: plan.strokeRect.cgRect)
    }

    /// Straight-alpha "over": the tile's layer (fill `f`, weight `alpha`) laid on top of the layer so far.
    private static func stack(_ f: BrushBlend.Planes, alpha: [Float], width w: Int, height h: Int, atX x: Int, y: Int,
                              onto layer: inout BrushBlend.Planes, cover: inout [Float], areaWidth: Int) {
        for row in 0..<h {
            for col in 0..<w {
                let t = row * w + col, a = alpha[t]
                guard a > 0 else { continue }
                let i = (y + row) * areaWidth + x + col
                let below = cover[i] * (1 - a), total = below + a
                for c in 0..<3 { layer[c][i] = (layer[c][i] * below + f[c][t] * a) / total }
                cover[i] = total
            }
        }
    }
}
