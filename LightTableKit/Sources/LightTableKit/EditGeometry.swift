//
//  EditGeometry.swift
//  LightTableKit
//
//  E0: where a point of the photo is at each step of the engine's framing, both ways,
//  for the crop, mask and spot tools to come. The steps and formulas are the engine's own (lightcraft 361e3bc):
//  1. source: the decoded photo, its camera orientation applied (the engine's `src_w x src_h`);
//  2. oriented: the user's Rotate and Flip (`orientation`), `Orientation::map` (flip first, then quarter turns
//     clockwise). Masks, spots and the crop are normalised to this image's size;
//  3. straightened: turned by the straighten `angle` (degrees, clockwise positive) about its centre; the crop rectangle
//     (`crop.geometry.rect`, normalised to the oriented size) is axis-aligned here (`CropGeometry::output_to_source`);
//  4. output: the developed picture, the crop rectangle scaled to its size, then the flips (`crop.flip_h`, `flip_v`)
//     on it (`Frame::out_to_oriented`);
//  5. window: a zoomed view's part of the picture drawn at `frame` size (`Frame::window`, LoupeZoom.Region).
//  Lens corrections and perspective (the engine's warp) are not here: they move pixels inside the oriented image, and
//  no tool that needs them exists yet. Points are continuous (an edge is at 0 and at the size, not size - 1).
//

import CoreGraphics
import Foundation

public struct EditGeometry: Equatable, Sendable {
    /// The engine's names (`"orientation"` in the settings), as EXIF's eight.
    public enum Orientation: String, CaseIterable, Sendable {
        case normal = "Normal", flipH = "FlipH", rotate180 = "Rotate180", flipV = "FlipV"
        case transpose = "Transpose", rotate90 = "Rotate90", transverse = "Transverse", rotate270 = "Rotate270"

        /// A horizontal flip first, then this many quarter turns clockwise.
        var parts: (flip: Bool, turns: Int) {
            switch self {
            case .normal: (false, 0)
            case .rotate90: (false, 1)
            case .rotate180: (false, 2)
            case .rotate270: (false, 3)
            case .flipH: (true, 0)
            case .transverse: (true, 1)
            case .flipV: (true, 2)
            case .transpose: (true, 3)
            }
        }

        var swapsAxes: Bool { parts.turns % 2 == 1 }

        var inverse: Orientation {
            switch self {
            case .rotate90: .rotate270
            case .rotate270: .rotate90
            default: self
            }
        }

        /// `Orientation::map`: a point of a `size` grid to the grid this orientation makes of it.
        func map(_ point: CGPoint, in size: CGSize) -> CGPoint {
            var (x, y, w, h) = (point.x, point.y, size.width, size.height)
            if parts.flip { x = w - x }
            for _ in 0..<parts.turns {
                (x, y) = (h - y, x)
                (w, h) = (h, w)
            }
            return CGPoint(x: x, y: y)
        }
    }

    public var source: CGSize
    public var orientation: Orientation
    /// The crop, normalised to the oriented size, in the straightened frame (the whole frame is 0...1).
    public var crop: CGRect
    public var angle: Double
    public var flipH: Bool
    public var flipV: Bool

    public init(source: CGSize, orientation: Orientation = .normal, crop: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1),
                angle: Double = 0, flipH: Bool = false, flipV: Bool = false) {
        self.source = source
        self.orientation = orientation
        self.crop = crop
        self.angle = angle
        self.flipH = flipH
        self.flipV = flipV
    }

    /// The framing a settings document holds, for a photo decoded at `source`. Missing values are the engine's defaults;
    /// nil when the text is not a settings object or names an orientation the engine does not have.
    public init?(settings text: String, source: CGSize) {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return nil }
        let name = object["orientation"] as? String ?? Orientation.normal.rawValue
        guard let orientation = Orientation(rawValue: name) else { return nil }
        let crop = object["crop"] as? [String: Any]
        let geometry = crop?["geometry"] as? [String: Any]
        let rect = geometry?["rect"] as? [String: Any]
        func number(_ key: String, _ fallback: Double) -> Double { (rect?[key] as? NSNumber)?.doubleValue ?? fallback }
        let (x0, y0, x1, y1) = (number("x0", 0), number("y0", 0), number("x1", 1), number("y1", 1))
        self.init(source: source, orientation: orientation, crop: CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0),
                  angle: (geometry?["angle"] as? NSNumber)?.doubleValue ?? 0,
                  flipH: crop?["flip_h"] as? Bool ?? false, flipV: crop?["flip_v"] as? Bool ?? false)
    }

    /// The size after the user's orientation (the engine's `ow x oh`).
    public var oriented: CGSize { orientation.swapsAxes ? CGSize(width: source.height, height: source.width) : source }

    /// The crop rectangle in pixels of the straightened frame.
    public var cropInStraightened: CGRect {
        CGRect(x: crop.minX * oriented.width, y: crop.minY * oriented.height, width: crop.width * oriented.width, height: crop.height * oriented.height)
    }

    // MARK: Source <-> oriented

    public func oriented(fromSource point: CGPoint) -> CGPoint { orientation.map(point, in: source) }
    public func source(fromOriented point: CGPoint) -> CGPoint { orientation.inverse.map(point, in: oriented) }

    public func normalised(fromOriented point: CGPoint) -> CGPoint {
        CGPoint(x: Self.ratio(point.x, oriented.width), y: Self.ratio(point.y, oriented.height))
    }
    public func oriented(fromNormalised point: CGPoint) -> CGPoint { CGPoint(x: point.x * oriented.width, y: point.y * oriented.height) }

    // MARK: Oriented <-> straightened

    public func straightened(fromOriented point: CGPoint) -> CGPoint { turned(point, by: angle) }
    public func oriented(fromStraightened point: CGPoint) -> CGPoint { turned(point, by: -angle) }

    /// `Affine::rotate_about`: about the oriented image's centre, y downwards, so a positive angle is clockwise.
    private func turned(_ point: CGPoint, by degrees: Double) -> CGPoint {
        let (s, c) = (sin(degrees * .pi / 180), cos(degrees * .pi / 180))
        let centre = CGPoint(x: oriented.width / 2, y: oriented.height / 2)
        let (dx, dy) = (point.x - centre.x, point.y - centre.y)
        return CGPoint(x: centre.x + dx * c - dy * s, y: centre.y + dx * s + dy * c)
    }

    // MARK: Straightened <-> output (a developed picture of `size` pixels)

    public func output(fromStraightened point: CGPoint, size: CGSize) -> CGPoint {
        let rect = cropInStraightened
        let unflipped = CGPoint(x: Self.ratio((point.x - rect.minX) * size.width, rect.width),
                                y: Self.ratio((point.y - rect.minY) * size.height, rect.height))
        return flipped(unflipped, size: size)
    }

    public func straightened(fromOutput point: CGPoint, size: CGSize) -> CGPoint {
        let rect = cropInStraightened
        let unflipped = flipped(point, size: size)
        return CGPoint(x: rect.minX + Self.ratio(unflipped.x * rect.width, size.width),
                       y: rect.minY + Self.ratio(unflipped.y * rect.height, size.height))
    }

    /// E0b: an axis with no length (an empty crop, frame or source) puts every point at its start, never at infinity.
    private static func ratio(_ value: CGFloat, _ length: CGFloat) -> CGFloat { length == 0 ? 0 : value / length }

    /// The flips are their own inverse.
    private func flipped(_ point: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(x: flipH ? size.width - point.x : point.x, y: flipV ? size.height - point.y : point.y)
    }

    // MARK: The whole way

    public func output(fromSource point: CGPoint, size: CGSize) -> CGPoint {
        output(fromStraightened: straightened(fromOriented: oriented(fromSource: point)), size: size)
    }

    public func source(fromOutput point: CGPoint, size: CGSize) -> CGPoint {
        source(fromOriented: oriented(fromStraightened: straightened(fromOutput: point, size: size)))
    }

    public func window(fromSource point: CGPoint, zoom: ZoomWindow) -> CGPoint {
        zoom.window(fromFrame: output(fromSource: point, size: zoom.frame))
    }

    public func source(fromWindow point: CGPoint, zoom: ZoomWindow) -> CGPoint {
        source(fromOutput: zoom.frame(fromWindow: point), size: zoom.frame)
    }
}

/// A zoomed view: the developed picture drawn at `frame` pixels, of which `window` is on screen (LoupeZoom.Region).
public struct ZoomWindow: Equatable, Sendable {
    public var frame: CGSize
    public var window: PixelRect

    public init(frame: CGSize, window: PixelRect) {
        self.frame = frame
        self.window = window
    }

    public func frame(fromWindow point: CGPoint) -> CGPoint { CGPoint(x: point.x + CGFloat(window.x), y: point.y + CGFloat(window.y)) }
    public func window(fromFrame point: CGPoint) -> CGPoint { CGPoint(x: point.x - CGFloat(window.x), y: point.y - CGFloat(window.y)) }
}
