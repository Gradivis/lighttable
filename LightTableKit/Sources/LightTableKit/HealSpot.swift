//
//  HealSpot.swift
//  LightTable
//
//  Heal engine: one of the engine's `spots` as the settings document holds it, read only.
//  Every change goes through the engine's spot commands (`EditSession.perform`), so LightTable never writes this
//  part of `lc:settings` itself. Positions are normalised to the ORIENTED photo before the crop, the straighten and
//  the crop's flips (x by its width, y by its height); `size` is the radius as a fraction of its long edge.
//

import CoreGraphics
import Foundation

public struct HealSpot: Equatable, Sendable {
    public enum Mode: String, Sendable {
        /// Heal with a source the engine picked (it stores the one it picked at add).
        case remove
        case heal
        case clone
        /// Content-aware: rebuilt from patches around it, no source.
        case fill
    }

    public var mode: Mode
    /// One point for a circle spot, more for a brushed one.
    public var points: [CGPoint]
    public var size: Double
    public var feather: Double
    public var opacity: Double
    /// Where the patch is read from, relative to the target, in the same normalised units; nil for a fill.
    public var sourceOffset: CGPoint?

    public var centre: CGPoint? { points.first }
    public var source: CGPoint? {
        guard let centre, let sourceOffset else { return nil }
        return CGPoint(x: centre.x + sourceOffset.x, y: centre.y + sourceOffset.y)
    }

    /// The spots in a settings document, in the engine's order (an index is a position here); empty when it has none
    /// or can't be read. A spot whose mode this build does not know is kept as nil, so indices still match the engine's.
    public static func spots(inSettings document: String) -> [HealSpot?] {
        guard let object = try? JSONSerialization.jsonObject(with: Data(document.utf8)) as? [String: Any],
              let list = object["spots"] as? [[String: Any]] else { return [] }
        return list.map(HealSpot.init(json:))
    }

    private init?(json: [String: Any]) {
        guard let mode = (json["mode"] as? String).flatMap(Mode.init(rawValue:)) else { return nil }
        self.mode = mode
        points = (json["points"] as? [[String: Any]] ?? []).compactMap(Self.point)
        size = json["size"] as? Double ?? 0
        feather = json["feather"] as? Double ?? 0
        opacity = json["opacity"] as? Double ?? 0
        sourceOffset = (json["source_offset"] as? [String: Any]).flatMap(Self.point)
    }

    private static func point(_ json: [String: Any]) -> CGPoint? {
        guard let x = json["x"] as? Double, let y = json["y"] as? Double else { return nil }
        return CGPoint(x: x, y: y)
    }
}
