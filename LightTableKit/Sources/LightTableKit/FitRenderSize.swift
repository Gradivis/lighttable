//
//  FitRenderSize.swift
//  LightTable
//
//  The size of the loupe's fit picture.
//
//  `longEdge`: the view's longest edge in physical pixels, never under the old fixed 2048 and never over 5120, rounded up
//  to a 256 px step. Q1b2: full screen and the hover preview now use `box` too.
//
//  Q1b: the loupe's own fit picture is made for the view's exact pixels instead (`box`), so it is
//  drawn 1:1 (`nativeRect`) and never resampled again on screen; the closed panel's decode is sized the same way
//  (`fittedEdge`). Both are capped at 5120 on the long edge, as before.
//

import CoreGraphics
import Foundation

public enum FitRenderSize {
    public static let floor = 2048
    public static let cap = 5120
    public static let step = 256
    /// Q1b: how long a view's size must hold before the picture is made again for it, so a window drag (or a panel
    /// sliding) asks once at its end, not once per frame.
    public static let settle: Duration = .milliseconds(250)

    public static func longEdge(view: CGSize, scale: CGFloat) -> Int {
        let backing = scale.isFinite && scale > 0 ? scale : 1
        let points = max(view.width, view.height)
        guard points.isFinite, points > 0 else { return floor }
        let wanted = Int((points * backing / CGFloat(step)).rounded(.up)) * step
        return min(cap, max(floor, wanted))
    }

    /// A render box in physical pixels: the engine fits the photo inside it.
    public struct Box: Hashable, Sendable {
        public var width: Int
        public var height: Int

        public init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }

        public init(square edge: Int) { self.init(width: edge, height: edge) }

        public var longEdge: Int { max(width, height) }
    }

    /// Q1b: the view's own pixels on this display (its backing scale), so the engine's fit picture is exactly the
    /// fitted rect's size. Scaled down as a whole past the 5120 cap; a zero, negative or non-finite view gives the old
    /// square 2048, and a zero, negative or non-finite scale counts as 1.
    public static func box(view: CGSize, scale: CGFloat) -> Box {
        let backing = scale.isFinite && scale > 0 ? scale : 1
        guard view.width.isFinite, view.height.isFinite, view.width > 0, view.height > 0 else { return Box(square: floor) }
        var width = pixels(view.width * backing)
        var height = pixels(view.height * backing)
        let long = max(width, height)
        if long > CGFloat(cap) {
            let shrink = CGFloat(cap) / long
            width = pixels(width * shrink)
            height = pixels(height * shrink)
        }
        return Box(width: max(1, Int(width)), height: max(1, Int(height)))
    }

    /// Q1b: where a picture of `pixels` is drawn at fit in `view` (points) on a `scale` display: at its own pixels,
    /// centred on the pixel grid, when it is (within 2 px) the fitted rect's size, as a picture made for this view is.
    /// Nil for any other picture (a stand-in, a capped render, one from before a resize): that is scaled to fit as before.
    public static func nativeRect(pixels: CGSize, view: CGSize, scale: CGFloat) -> CGRect? {
        guard scale.isFinite, scale > 0, pixels.width >= 1, pixels.height >= 1, pixels.width.isFinite, pixels.height.isFinite,
              view.width.isFinite, view.height.isFinite, view.width > 0, view.height > 0 else { return nil }
        let viewPixels = CGSize(width: view.width * scale, height: view.height * scale)
        let fit = min(viewPixels.width / pixels.width, viewPixels.height / pixels.height)
        let slack: CGFloat = 2
        guard abs(pixels.width * fit - pixels.width) <= slack, abs(pixels.height * fit - pixels.height) <= slack,
              pixels.width <= viewPixels.width + 1, pixels.height <= viewPixels.height + 1 else { return nil }
        return CGRect(x: ((viewPixels.width - pixels.width) / 2).rounded(.down) / scale,
                      y: ((viewPixels.height - pixels.height) / 2).rounded(.down) / scale,
                      width: pixels.width / scale, height: pixels.height / scale)
    }

    /// Q1b: the long edge to decode a picture of `pixels` (as shown, turned by its orientation) at, so it fills `box` at
    /// fit: never past its own pixels (no upscaling) and never past the cap. Unknown pixels give the box's long edge.
    public static func fittedEdge(pixels: CGSize, box: Box) -> Int {
        let long = min(box.longEdge, cap)
        guard pixels.width.isFinite, pixels.height.isFinite, pixels.width >= 1, pixels.height >= 1 else { return max(1, long) }
        let fit = min(1, CGFloat(box.width) / pixels.width, CGFloat(box.height) / pixels.height)
        return max(1, min(cap, Int(self.pixels(max(pixels.width, pixels.height) * fit))))
    }

    /// Whole pixels, so a point size times its scale that lands a hair under a whole number is not a pixel short.
    private static func pixels(_ value: CGFloat) -> CGFloat { (value + 0.001).rounded(.down) }
}
