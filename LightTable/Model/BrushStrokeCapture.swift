//
//  BrushStrokeCapture.swift
//  LightTable
//
//  Neural brush, slice 2a: the spot healing brush's stroke and engine choice. The overlay hands each pointer position,
//  already normalised to the oriented photo through `HealFrame.spot(fromScreen:)`, to a capture; the capture's points
//  are the stroke sent to the engine (`points`, several for a brushed stroke). Not
//  `BrushStroke` (NeuralBrushPlanner.swift): that one is in source pixels with a width, for the neural filler.
//

import CoreGraphics
import Foundation

/// A stroke being painted, as normalised points: thinned to a spacing of a quarter of the brush radius, capped, the first
/// and last points always kept, and a press that never moved a one-point dab. Pure and deterministic.
struct BrushStrokeCapture: Equatable, Sendable {
    /// Points closer than this share of the brush radius to the last one kept are dropped (the newest is still the end).
    static let spacingFraction = 0.25
    /// The most points a stroke sends; a longer one is thinned evenly.
    static let maxPoints = 400

    /// The brush radius, a fraction of the oriented photo's long edge (as `HealToolModel.size`).
    let size: Double
    /// The oriented photo's size: a normalised x and y are different distances on a non-square photo.
    let picture: CGSize
    private var kept: [CGPoint] = []
    private var latest: CGPoint?

    init(size: Double, picture: CGSize) {
        self.size = size
        self.picture = picture
    }

    /// The spacing between kept points, in long edges.
    var minimumSpacing: Double { size * Self.spacingFraction }

    mutating func add(_ point: CGPoint) {
        latest = point
        guard let last = kept.last else { return kept.append(point) }
        // Floating point: a point one spacing away to the last bit still counts as a spacing away.
        if distance(last, point) >= minimumSpacing * (1 - 1e-9) { kept.append(point) }
    }

    /// The polyline: the kept points, then the newest one if it was not kept, capped at `maxPoints`.
    var points: [CGPoint] {
        var all = kept
        if let latest, latest != all.last { all.append(latest) }
        guard all.count > Self.maxPoints else { return all }
        let last = Double(all.count - 1)
        return (0..<Self.maxPoints).map { all[Int((Double($0) * last / Double(Self.maxPoints - 1)).rounded())] }
    }

    /// A press that never moved: one point.
    var isDab: Bool { points.count == 1 }

    /// The path grown by the brush radius on each axis, normalised; `.null` before the first point.
    var bounds: CGRect {
        let path = points
        guard !path.isEmpty else { return .null }
        let long = max(picture.width, picture.height)
        let (rx, ry) = (CGFloat(size) * long / picture.width, CGFloat(size) * long / picture.height)
        let xs = path.map(\.x), ys = path.map(\.y)
        return CGRect(x: xs.min()! - rx, y: ys.min()! - ry, width: xs.max()! - xs.min()! + 2 * rx, height: ys.max()! - ys.min()! + 2 * ry)
    }

    /// The distance between two normalised points, in long edges.
    private func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
        let long = max(picture.width, picture.height)
        return Double(hypot((b.x - a.x) * picture.width / long, (b.y - a.y) * picture.height / long))
    }
}

/// Which filler a brush stroke uses, chosen per stroke: Classic is the engine's fill spot (PatchMatch, CPU, no source),
/// Neural is LaMa on Core ML (NeuralBrushPipeline.swift). The last used one is the next default; Neural before any.
enum BrushEngine: String, CaseIterable, Sendable {
    case classic, neural

    static let preferencesKey = "brushLastEngine"

    static func lastUsed(in store: PreferencesStore) -> BrushEngine {
        store.string(preferencesKey).flatMap(BrushEngine.init(rawValue:)) ?? .neural
    }

    func remember(in store: PreferencesStore) { store.set(rawValue, forKey: Self.preferencesKey) }
}

/// Why a brush stroke added nothing.
enum BrushStrokeRefusal: Error, Equatable, Sendable {
    /// The photo holds `HealToolModel.maxSpots` spots; the line comes from the count, as for a click.
    case cap
    /// Remove all is running.
    case busy
    case noPoints
    /// The engine refused or failed; the tool's line says so (`EditWords.healCouldNot`).
    case failed
    /// Neural slice 3c: the neural brush is switched off (a test feature until 3f).
    case neuralOff
    /// The photo's neural strokes can't be changed (`EditSession.neuralWriteRefusal`).
    case neuralLocked
    /// The neural model is not installed.
    case modelMissing
    /// The fill was stopped (Undo, closing the tool, stepping, closing the photo) before it finished.
    case cancelled
}

/// What a brush stroke did.
enum BrushStrokeResult: Equatable, Sendable {
    /// The stroke is the spot at this index, now selected.
    case added(Int)
    case refused(BrushStrokeRefusal)
    /// Neural slice 3c: the stroke was filled and added as the neural stroke with this id.
    case neuralAdded(String)
}
