//
//  NeuralBrushPlanner.swift
//  LightTable
//
//  Neural brush, slice 1: turns a painted stroke into the mask and the crop (or crops) a filler is handed.
//  Pure and deterministic: the same stroke on the same picture size always gives the same plan.
//  The numbers come from the LaMa spike.
//

import CoreGraphics
import Foundation

/// Every threshold the neural brush uses, in one place. Lengths are in source pixels.
enum NeuralBrushTuning {
    /// Largest crop edge handed to a filler. The spike's 3x-context crops of about 1700 px (squeezed about 2x into
    /// the 800 px model) failed: C grew a hard dark wedge and B went mottled. 768 to 1024 px matched Photoshop.
    static let maxCropEdge = 1024
    /// Crop edge for each tile of a stroke too long for one crop: the spike's 768 px crop was its cleanest.
    static let tileCropEdge = 768
    /// Smallest crop edge, so a small dab still gets enough surroundings to copy from.
    static let minCropEdge = 512
    /// A crop aims for this many times the stroke's longest side (the spike's rule), within the caps.
    static let contextFactor = 3
    /// Context kept on every side of the mask inside a crop, unless the picture's edge is closer.
    static let minContext = 128
    /// The mask grows past the painted brush by max(growMinimum, growFraction x width), as a heal brush does.
    static let growMinimum = 3.0
    static let growFraction = 0.04
    /// Feather inside the grown mask: growFraction-like share of the width, between 4 and 8 px.
    static let featherMinimum = 4.0
    static let featherMaximum = 8.0
    static let featherFraction = 0.05
    /// Seam fix: the edge colour difference is read on a ring this wide just outside the mask, then spread into
    /// the fill with a blur of max(seamSigmaMinimum, crop edge / seamSigmaDivisor).
    static let seamRing = 3.0
    static let seamSigmaMinimum = 6.0
    static let seamSigmaDivisor = 60.0
    /// Grain is measured on the ring between these distances outside the mask, as high-pass standard deviation.
    static let grainRingInner = 4.0
    static let grainRingOuter = 28.0
    static let highpassSigma = 1.5
    /// Re-grain only when the fill keeps less than this share of the surrounding grain (768 to 1024 px crops
    /// normally keep 80 to 95%, so it rarely fires).
    static let regrainThreshold = 0.8
    /// Seed for re-grain noise; tile n uses seed + n, so a stroke always fills the same way.
    static let seed: UInt64 = 7
}

/// A painted stroke in source pixels: the brush centre path and the brush width (diameter).
struct BrushStroke: Equatable, Sendable {
    var points: [CGPoint]
    var width: Double
}

/// One filler call: the crop it sees and the part of the path whose mask it fills.
struct NeuralBrushTile: Equatable, Sendable {
    var crop: FillRect
    var points: [CGPoint]
}

/// How a stroke will be filled. `path` is the stroke resampled (original vertices kept); the stroke's mask is the
/// path's capsule of `radius`, and the tiles' paths are consecutive runs of it, so their masks union to it exactly.
struct NeuralBrushPlan: Equatable, Sendable {
    var path: [CGPoint]
    var radius: Double
    var feather: Double
    /// The grown mask's bounding rectangle, clamped to the picture: the patch the pipeline returns.
    var strokeRect: FillRect
    var tiles: [NeuralBrushTile]
}

/// Pure planning functions for the neural brush.
enum NeuralBrushPlanner {
    static func grownRadius(width: Double) -> Double {
        width / 2 + max(NeuralBrushTuning.growMinimum, NeuralBrushTuning.growFraction * width)
    }

    static func feather(width: Double) -> Double {
        min(NeuralBrushTuning.featherMaximum, max(NeuralBrushTuning.featherMinimum, NeuralBrushTuning.featherFraction * width))
    }

    /// The bounding rectangle of the capsule of `radius` around `points`, not clamped to any picture.
    static func bounds(of points: [CGPoint], radius: Double) -> FillRect {
        let xs = points.map { Double($0.x) }, ys = points.map { Double($0.y) }
        let x0 = Int((xs.min()! - radius).rounded(.down)), y0 = Int((ys.min()! - radius).rounded(.down))
        let x1 = Int((xs.max()! + radius).rounded(.up)), y1 = Int((ys.max()! + radius).rounded(.up))
        return FillRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// The mask of the capsule of `radius` around `points`, rasterised over `rect` (picture coordinates): 255 where
    /// a pixel's centre is within `radius` of the path, 0 elsewhere.
    static func mask(points: [CGPoint], radius: Double, in rect: FillRect) -> MaskCrop {
        var coverage = [UInt8](repeating: 0, count: max(0, rect.width * rect.height))
        guard !points.isEmpty, !rect.isEmpty else { return MaskCrop(width: max(0, rect.width), height: max(0, rect.height), coverage: coverage) }
        let segments = points.count == 1 ? [(points[0], points[0])] : Array(zip(points, points.dropFirst()))
        let r2 = radius * radius
        for (a, b) in segments {
            let ax = Double(a.x), ay = Double(a.y), vx = Double(b.x) - ax, vy = Double(b.y) - ay
            let length2 = vx * vx + vy * vy
            guard let box = bounds(of: [a, b], radius: radius).intersection(rect) else { continue }
            for y in box.y..<box.maxY {
                let py = Double(y) + 0.5
                for x in box.x..<box.maxX {
                    let px = Double(x) + 0.5
                    let t = length2 == 0 ? 0 : min(1, max(0, ((px - ax) * vx + (py - ay) * vy) / length2))
                    let dx = px - (ax + t * vx), dy = py - (ay + t * vy)
                    if dx * dx + dy * dy <= r2 { coverage[(y - rect.y) * rect.width + (x - rect.x)] = 255 }
                }
            }
        }
        return MaskCrop(width: rect.width, height: rect.height, coverage: coverage)
    }

    /// `points` with extra points on every segment so no two neighbours are more than `step` apart.
    static func resampled(_ points: [CGPoint], step: Double) -> [CGPoint] {
        guard var previous = points.first else { return [] }
        var out = [previous]
        for point in points.dropFirst() {
            let dx = Double(point.x - previous.x), dy = Double(point.y - previous.y)
            let pieces = max(1, Int((hypot(dx, dy) / step).rounded(.up)))
            for i in 1..<pieces {
                let t = Double(i) / Double(pieces)
                out.append(CGPoint(x: Double(previous.x) + t * dx, y: Double(previous.y) + t * dy))
            }
            out.append(point)
            previous = point
        }
        return out
    }

    /// A crop around `box` (already clamped to the picture): contextFactor x its longest side, at least
    /// minCropEdge and box + 2 x minContext, at most `edgeCap`; shrunk to the picture where it is smaller, then
    /// moved inside the picture while still containing the box.
    static func cropRect(around box: FillRect, side: Int, edgeCap: Int, imageWidth: Int, imageHeight: Int) -> FillRect {
        let wanted = max(NeuralBrushTuning.minCropEdge, NeuralBrushTuning.contextFactor * side, side + 2 * NeuralBrushTuning.minContext)
        let edge = min(edgeCap, wanted)
        let width = min(edge, imageWidth), height = min(edge, imageHeight)
        func place(start: Int, length: Int, size: Int, limit: Int) -> Int {
            var origin = min(max(start + length / 2 - size / 2, 0), limit - size)
            origin = min(origin, start)
            return max(origin, start + length - size)
        }
        return FillRect(x: place(start: box.x, length: box.width, size: width, limit: imageWidth),
                         y: place(start: box.y, length: box.height, size: height, limit: imageHeight),
                         width: width, height: height)
    }

    /// The plan for `stroke` on a picture of the given size, with crops no larger than `cap`. One crop when the
    /// grown mask plus context fits under `cap`; otherwise tiles along the path in painting order.
    static func plan(_ stroke: BrushStroke, imageWidth: Int, imageHeight: Int, cap: Int = NeuralBrushTuning.maxCropEdge) throws -> NeuralBrushPlan {
        guard !stroke.points.isEmpty, stroke.width > 0, imageWidth > 0, imageHeight > 0 else { throw InpaintFillError.emptyStroke }
        let radius = grownRadius(width: stroke.width)
        let step = max(1, radius / 2)
        let path = resampled(stroke.points, step: step)
        let image = FillRect(x: 0, y: 0, width: imageWidth, height: imageHeight)
        let whole = bounds(of: path, radius: radius)
        guard let strokeRect = whole.intersection(image) else { throw InpaintFillError.emptyStroke }
        let context = 2 * NeuralBrushTuning.minContext
        func side(_ rect: FillRect) -> Int { max(rect.width, rect.height) }

        var runs: [[CGPoint]]
        var edgeCap = cap
        if side(whole) + context <= cap {
            runs = [path]
        } else {
            edgeCap = min(cap, NeuralBrushTuning.tileCropEdge)
            // + 2: bounds() rounds each end outwards by up to a pixel.
            let needed = Int((2 * radius + step).rounded(.up)) + 2
            if needed + context > edgeCap { edgeCap = cap }
            guard needed + context <= edgeCap else { throw InpaintFillError.strokeTooWide }
            let maxSide = edgeCap - context
            runs = []
            var current = [path[0]]
            for point in path.dropFirst() {
                if side(bounds(of: current + [point], radius: radius)) <= maxSide {
                    current.append(point)
                } else {
                    runs.append(current)
                    current = [current.last!, point]
                }
            }
            runs.append(current)
        }

        let tiles: [NeuralBrushTile] = runs.compactMap { run in
            let box = bounds(of: run, radius: radius)
            guard let clamped = box.intersection(image) else { return nil }
            let crop = cropRect(around: clamped, side: side(box), edgeCap: edgeCap, imageWidth: imageWidth, imageHeight: imageHeight)
            return NeuralBrushTile(crop: crop, points: run)
        }
        return NeuralBrushPlan(path: path, radius: radius, feather: feather(width: stroke.width), strokeRect: strokeRect, tiles: tiles)
    }
}
