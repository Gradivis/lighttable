//
//  LightroomCrop.swift
//  LightTableKit
//
//  #2687 (docs/CROP-PLAN.md): the embedded engine reads a Lightroom crop from `crs:` as stored (its corners as the
//  rectangle's edges, its angle as LightCraft's), while its own Lightroom catalog import maps it (lightcraft 361e3bc,
//  crates/engine/src/lightroom_catalog.rs `catalog_crop`). This is that mapping, for a photo in the Normal orientation
//  only (the orientation cases are not verified here and stay refused). Temporary: remove it when the engine pin reads
//  `crs:` crops itself, or the crop is turned twice (the canary is EditGeometryEngineTests).
//

import Foundation

public enum LightroomCrop {
    /// A crop as `crop.geometry` holds it: the rectangle's edges (normalised) and the straighten angle (degrees).
    public struct Geometry: Equatable, Sendable {
        public var x0: Double, y0: Double, x1: Double, y1: Double, angle: Double

        public init(x0: Double, y0: Double, x1: Double, y1: Double, angle: Double) {
            (self.x0, self.y0, self.x1, self.y1, self.angle) = (x0, y0, x1, y1, angle)
        }
    }

    /// Lightroom's crop (its top-left and bottom-right corners on the stored image, normalised to it, and its angle)
    /// in LightCraft's frame, for a stored image of `aspect` (width / height) shown in the Normal orientation: the
    /// angle turns the other way, and the rectangle is the corners' bounding box once turned about the image centre.
    public static func normal(_ lightroom: Geometry, aspect: Double) -> Geometry {
        guard lightroom.angle != 0 else { return lightroom }
        let w = aspect.isFinite && aspect > 0 ? aspect : 1
        let angle = -lightroom.angle
        let (s, c) = (sin(angle * .pi / 180), cos(angle * .pi / 180))
        func turned(_ x: Double, _ y: Double) -> (x: Double, y: Double) {
            let (dx, dy) = (x - w / 2, y - 0.5)
            return (dx * c - dy * s + w / 2, dx * s + dy * c + 0.5)
        }
        let (a, b) = (turned(lightroom.x0 * w, lightroom.y0), turned(lightroom.x1 * w, lightroom.y1))
        return Geometry(x0: min(a.x, b.x) / w, y0: min(a.y, b.y), x1: max(a.x, b.x) / w, y1: max(a.y, b.y), angle: angle)
    }
}
