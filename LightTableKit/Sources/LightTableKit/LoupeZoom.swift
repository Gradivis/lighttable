//
//  LoupeZoom.swift
//  LightTableKit
//
//  Click to zoom in the originals loupe. Pure geometry and rules, no views, so it is all
//  testable: which tier a picture is in, how far it zooms, where the view looks, and which full-size request may land.
//  The view looks at `focus`, a point of the picture in 0...1 on each axis, so a sharper picture of another size (a
//  crop) keeps the same region in the middle.
//

import CoreGraphics
import Foundation

/// The pointer over the large picture: the magnifier says what a click does (in at fit, back to fit when zoomed). A drag,
/// a picture with nothing to zoom into, or the crop or heal tool (which have their own pointers) leave the plain arrow.
public enum LoupeCursor: Equatable {
    case zoomIn, zoomOut, normal

    public static func of(zoomed: Bool, canZoom: Bool, toolShown: Bool, dragging: Bool) -> LoupeCursor {
        if toolShown || dragging { return .normal }
        if zoomed { return .zoomOut }
        return canZoom ? .zoomIn : .normal
    }
}

public struct LoupeZoom: Equatable {
    /// Which picture a zoom can reach.
    public enum Tier: Equatable {
        /// Only the cached preview is there (offline, missing, unreadable): a modest zoom into it.
        case preview
        /// The file can be read: 1:1 with its own pixels.
        case full
    }

    /// The most a preview is magnified over its fit size, so a small cached picture never looks broken.
    public static let previewLimit: CGFloat = 2

    public var zoomed = false
    /// The point of the picture under the middle of the view, 0...1.
    public var focus = CGPoint(x: 0.5, y: 0.5)

    public init(zoomed: Bool = false, focus: CGPoint = CGPoint(x: 0.5, y: 0.5), level: CGFloat? = nil) {
        self.zoomed = zoomed
        self.focus = focus
        self.level = level
    }

    /// The picture as drawn when it just fits the view.
    public static func fit(_ pixels: CGSize, in view: CGSize) -> CGSize {
        guard pixels.width > 0, pixels.height > 0, view.width > 0, view.height > 0 else { return .zero }
        let scale = min(view.width / pixels.width, view.height / pixels.height)
        return CGSize(width: pixels.width * scale, height: pixels.height * scale)
    }

    /// How many times larger than its fit size the picture is drawn. Full: one picture pixel per screen pixel
    /// (`backing` screen pixels to a point). Preview: at most `previewLimit`, and never past the preview's own pixels.
    /// 1 means there is nothing to zoom into.
    public static func factor(tier: Tier, pixels: CGSize, fit: CGSize, backing: CGFloat) -> CGFloat {
        guard fit.width > 0, backing > 0 else { return 1 }
        let oneToOne = pixels.width / backing / fit.width
        switch tier {
        case .full: return max(1, oneToOne)
        case .preview: return max(1, min(Self.previewLimit, oneToOne))
        }
    }

    public static func canZoom(factor: CGFloat) -> Bool { factor > 1.02 }

    /// Keeps the view inside the picture: no gap shows on an axis the picture is larger than the view on, and the
    /// picture stays centred on an axis it is not.
    public static func clamp(_ focus: CGPoint, zoomedSize size: CGSize, view: CGSize) -> CGPoint {
        func axis(_ value: CGFloat, _ picture: CGFloat, _ viewport: CGFloat) -> CGFloat {
            guard picture > viewport, picture > 0 else { return 0.5 }
            let half = viewport / 2 / picture
            return min(max(value, half), 1 - half)
        }
        return CGPoint(x: axis(focus.x, size.width, view.width), y: axis(focus.y, size.height, view.height))
    }

    public func zoomedSize(fit: CGSize, factor: CGFloat) -> CGSize { CGSize(width: fit.width * factor, height: fit.height * factor) }

    /// Where the zoomed picture's middle sits against the view's middle, for the view to offset it by. Clamped when
    /// drawn, so a window resize or a sharper picture of another size never shows a gap.
    public func offset(fit: CGSize, factor: CGFloat, view: CGSize) -> CGSize {
        let size = zoomedSize(fit: fit, factor: factor)
        let focus = Self.clamp(self.focus, zoomedSize: size, view: view)
        return CGSize(width: -(focus.x - 0.5) * size.width, height: -(focus.y - 0.5) * size.height)
    }

    /// A click at `point`, measured from the middle of the view: zooms in with that spot of the picture staying under
    /// the pointer, or, when already zoomed, returns to fit. A picture with nothing to zoom into ignores the click.
    public mutating func click(at point: CGPoint, fit: CGSize, view: CGSize, factor: CGFloat) {
        if zoomed {
            self = LoupeZoom()
            return
        }
        guard Self.canZoom(factor: factor), fit.width > 0, fit.height > 0 else { return }
        let size = zoomedSize(fit: fit, factor: factor)
        let spot = CGPoint(x: 0.5 + point.x / fit.width, y: 0.5 + point.y / fit.height)
        // Only a click on the picture counts: one in the dark around it does nothing.
        guard (0...1).contains(spot.x), (0...1).contains(spot.y) else { return }
        zoomed = true
        focus = Self.clamp(CGPoint(x: spot.x - point.x / size.width, y: spot.y - point.y / size.height), zoomedSize: size, view: view)
    }

    /// A drag moves the picture with the pointer, so the view looks the other way.
    public mutating func pan(by delta: CGSize, fit: CGSize, view: CGSize, factor: CGFloat) {
        guard zoomed else { return }
        let size = zoomedSize(fit: fit, factor: factor)
        guard size.width > 0, size.height > 0 else { return }
        focus = Self.clamp(CGPoint(x: focus.x - delta.width / size.width, y: focus.y - delta.height / size.height), zoomedSize: size, view: view)
    }

    /// Back to fit (another original, or the loupe closing).
    public mutating func reset() { self = LoupeZoom() }

    // MARK: Levels between fit and 1:1

    /// A level chosen by scroll, pinch or the zoom readout's neighbours, in times the fit size. nil while zoomed means
    /// "as far as it goes" (1:1 for a full picture): what a click gives, and what the limit becomes if the window or the
    /// picture's known size changes.
    public var level: CGFloat?

    /// How many times the fit size the picture is drawn now (`limit` is the most: `factor`).
    public func magnification(limit: CGFloat) -> CGFloat {
        guard zoomed else { return 1 }
        return min(max(level ?? limit, 1), max(limit, 1))
    }

    /// Zoom to `target` times the fit size (clamped between fit and `limit`) with the spot of the picture under `point`
    /// (from the middle of the view) staying under it. At or below fit it is fit; at the limit it is the click's state.
    public mutating func zoom(toward target: CGFloat, at point: CGPoint, fit: CGSize, view: CGSize, limit: CGFloat) {
        guard Self.canZoom(factor: limit), fit.width > 0, fit.height > 0 else { return }
        let target = min(target, limit)
        // Only exactly fit (or less) is fit: a tiny scroll step still counts, so steps under a tenth of a point add up.
        guard target > 1 else {
            reset()
            return
        }
        let before = zoomedSize(fit: fit, factor: magnification(limit: limit))
        let middle = zoomed ? focus : CGPoint(x: 0.5, y: 0.5)
        let spot = CGPoint(x: min(max(middle.x + point.x / before.width, 0), 1), y: min(max(middle.y + point.y / before.height, 0), 1))
        let size = zoomedSize(fit: fit, factor: target)
        zoomed = true
        level = target >= limit - 1e-6 ? nil : target
        focus = Self.clamp(CGPoint(x: spot.x - point.x / size.width, y: spot.y - point.y / size.height), zoomedSize: size, view: view)
    }

    /// The Click 1:1 button: all the way in, about the middle of the view (the pointer is on the button, not the picture).
    public mutating func oneToOne(fit: CGSize, view: CGSize, limit: CGFloat) {
        zoom(toward: limit, at: .zero, fit: fit, view: view, limit: limit)
    }

    /// Two-finger scroll up (a negative `delta`, in points of a precise scroll) zooms in, down (positive) zooms out; reversed
    /// at the user's request, 2026-11-29. e^(0.01 a point), so equal and opposite scrolls undo each other, and the ends hold
    /// at fit and at `limit`.
    public static func scrolled(_ current: CGFloat, by delta: CGFloat, limit: CGFloat) -> CGFloat {
        min(max(current * exp(-delta * 0.01), 1), max(limit, 1))
    }

    /// The zoom bar's text and whether there is anything to zoom into.
    public struct Readout: Equatable {
        public var text = "Fit"
        public var canZoom = false

        public init(text: String = "Fit", canZoom: Bool = false) {
            self.text = text
            self.canZoom = canZoom
        }

        public static func of(zoom: LoupeZoom, limit: CGFloat, fit: CGSize, pixels: CGSize, backing: CGFloat) -> Readout {
            Readout(text: LoupeZoom.readout(zoomed: zoom.zoomed, magnification: zoom.magnification(limit: limit), fit: fit, pixels: pixels, backing: backing),
                    canZoom: LoupeZoom.canZoom(factor: limit))
        }
    }

    /// The zoom bar's text: "Fit", "1:1" at the picture's own pixels, else the share of them on screen ("50%").
    public static func readout(zoomed: Bool, magnification: CGFloat, fit: CGSize, pixels: CGSize, backing: CGFloat) -> String {
        guard zoomed, pixels.width > 0 else { return "Fit" }
        let percent = Double(magnification * fit.width * backing / pixels.width) * 100
        return abs(percent - 100) < 0.5 ? "1:1" : "\(Int(percent.rounded()))%"
    }

    // MARK: Region renders (S3b-2)

    /// What a zoomed view asks the engine for: the frame (the picture as drawn at this zoom, in screen pixels) and the
    /// window of it on screen.
    public struct Region: Equatable, Hashable, Sendable {
        public var frameWidth: Int
        public var frameHeight: Int
        public var window: PixelRect

        public init(frameWidth: Int, frameHeight: Int, window: PixelRect) {
            self.frameWidth = frameWidth
            self.frameHeight = frameHeight
            self.window = window
        }
    }

    /// The part of the zoomed picture on screen, in pixels of the frame drawn at `backing` pixels a point; nil at fit
    /// or when nothing of the picture shows.
    public func region(fit: CGSize, factor: CGFloat, view: CGSize, backing: CGFloat) -> Region? {
        guard zoomed, backing > 0 else { return nil }
        let size = zoomedSize(fit: fit, factor: factor)
        let frame = (width: Int((size.width * backing).rounded()), height: Int((size.height * backing).rounded()))
        guard frame.width > 0, frame.height > 0 else { return nil }
        let shift = offset(fit: fit, factor: factor, view: view)
        let origin = CGPoint(x: (view.width - size.width) / 2 + shift.width, y: (view.height - size.height) / 2 + shift.height)
        let visible = CGRect(origin: .zero, size: view).intersection(CGRect(origin: origin, size: size))
        guard !visible.isNull, visible.width > 0, visible.height > 0 else { return nil }
        let x0 = max(0, Int(((visible.minX - origin.x) * backing).rounded(.down)))
        let y0 = max(0, Int(((visible.minY - origin.y) * backing).rounded(.down)))
        let x1 = min(frame.width, Int(((visible.maxX - origin.x) * backing).rounded(.up)))
        let y1 = min(frame.height, Int(((visible.maxY - origin.y) * backing).rounded(.up)))
        guard x1 > x0, y1 > y0 else { return nil }
        return Region(frameWidth: frame.width, frameHeight: frame.height, window: PixelRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
    }

    /// Where a region render's picture sits in its frame: at its window, or over the whole frame when the engine gave
    /// that instead (a window it can't render alone, or one that was all of it).
    public static func placement(width: Int, height: Int, for region: Region) -> PixelRect {
        width > region.window.width || height > region.window.height
            ? PixelRect(x: 0, y: 0, width: width, height: height)
            : PixelRect(x: region.window.x, y: region.window.y, width: width, height: height)
    }

    /// How long to wait before asking for `region`'s window. A scroll or a pinch moves it many times a second, so only one
    /// that holds still is asked for. SPEED-DRAG: the window last asked for (`asked`) is not moving, so an edit in it is
    /// asked for at once; waiting there too, a drag of any control showed nothing at 1:1 until it stopped.
    public static func settle(_ region: Region, after asked: Region?) -> Duration {
        region == asked ? .zero : .milliseconds(100)
    }

    /// Whether a kept window (of original `key`, frame `frame`, made from edits `revision`) is drawn: only over this
    /// original at this zoom, and only for the edits on screen, except while a control moves, when the last one stays
    /// until the newer lands (a drag goes on drawing its last draft). Once it stops, a window of older edits (a newer
    /// render that failed or was refused) is hidden and the soft picture shows.
    public static func showsTile(key: String, frame: Region, revision: Int?, over region: Region?, of current: String,
                          revision now: Int?, interacting: Bool) -> Bool {
        guard let region, key == current, frame.frameWidth == region.frameWidth, frame.frameHeight == region.frameHeight else { return false }
        return revision == now || interacting
    }
}

/// Which full-size picture may land: only the one asked for last, for the original still on screen.
public struct FullSizeRequests {
    public private(set) var number: UInt64 = 0
    public private(set) var key: String?

    public init() {}

    /// A new ask supersedes every earlier one.
    public mutating func begin(for key: String) -> UInt64 {
        number += 1
        self.key = key
        return number
    }

    /// A zoom back to fit, or another original, withdraws the ask.
    public mutating func cancel() { number += 1; key = nil }

    public func accepts(_ request: UInt64, for key: String, current: String) -> Bool {
        request == number && self.key == key && key == current
    }
}

/// Every letter shortcut of the Originals loupe and grid, id to key, in this one table so they can be remapped later
/// (as Photoshop, C opens the crop tool, X swaps the crop shape while the tool is open, and Flag keeps
/// its own key otherwise). Two ids may share a key when they never apply at the same time.
public enum LoupeShortcut: String, CaseIterable, Sendable {
    case pick, unpick, flag, editingPanel, cropTool, swapCropShape, healTool, magnifier, fullScreen

    public static let keys: [LoupeShortcut: String] = [
        .magnifier: "l",
        .fullScreen: "f",
        .pick: "p",
        .unpick: "u",
        .flag: "x",
        .editingPanel: "e",
        .cropTool: "c",
        .swapCropShape: "x",
        .healTool: "j",
    ]

    public var key: String { Self.keys[self, default: ""] }

    /// What a letter does in the Originals loupe: with the crop tool open its own keys come first.
    public static func inLoupe(_ characters: String, cropToolOpen: Bool) -> LoupeShortcut? {
        let key = characters.lowercased()
        if cropToolOpen, key == swapCropShape.key { return .swapCropShape }
        return [editingPanel, cropTool, healTool, magnifier, fullScreen, pick, unpick, flag].first { $0.key == key }
    }
}
