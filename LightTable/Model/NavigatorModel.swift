//
//  NavigatorModel.swift
//  LightTable
//
//  NAV1: the Navigator panel's logic, with no views so it is tested without a window (NavigatorModelTests). The loupe owns
//  the zoom (LoupeZoom); this only maps the small picture's pointer to a focus, a zoom to the rectangle drawn on it, and
//  a typed level to a magnification., "Navigator".
//

import AppKit
import CoreGraphics
import Foundation
import LightTableKit

/// What the loupe is asked to do to its zoom, by the bottom bar, the Space key and the Navigator.
enum LoupeZoomAsk: Equatable {
    case fit
    case oneToOne
    /// The picture covers the whole view (the shorter side fits, the longer one runs off).
    case fill
    /// A level in times the fit size.
    case magnify(CGFloat)
    /// The point of the picture (0...1) to put in the middle of the view; only moves a zoomed picture.
    case focus(CGPoint)
}

/// What the loupe publishes for the panel: the picture on screen and where the view is looking at it.
struct LoupeNavigatorInfo {
    var key: String
    var image: NSImage
    var zoom: LoupeZoom
    var fit: CGSize
    var view: CGSize
    /// How many times the fit size the picture is drawn now, and the most it goes (`LoupeZoom.factor`).
    var magnification: CGFloat
    var limit: CGFloat
    /// The magnification at which one picture pixel is one screen pixel, for a typed percentage.
    var hundredPercent: CGFloat

    var region: CGRect {
        NavigatorModel.region(zoomed: zoom.zoomed, focus: zoom.focus, fit: fit, magnification: magnification, view: view)
    }
}

extension LoupeNavigatorInfo: Equatable {
    static func == (a: LoupeNavigatorInfo, b: LoupeNavigatorInfo) -> Bool {
        a.key == b.key && a.image === b.image && a.zoom == b.zoom && a.fit == b.fit && a.view == b.view
            && a.magnification == b.magnification && a.limit == b.limit && a.hundredPercent == b.hundredPercent
    }
}

// PLACEHOLDER WORDING: The user to change.
enum NavigatorWords {
    static let fit = "Fit"
    static let fill = "Fill"
    static let oneToOne = "100%"
    static let fitHelp = "Show the whole photo"
    static let fillHelp = "Zoom until the photo covers the whole view"
    static let oneToOneHelp = "Zoom to the photo's own pixels"
    static let levelHelp = "The zoom level: type a percentage, or Fit, Fill, 1:1, then press Return"
    static let pictureHelp = "Click or drag to move the zoomed view"
    static let empty = "No photo to show"

    static var all: [String] { [fit, fill, oneToOne, fitHelp, fillHelp, oneToOneHelp, levelHelp, pictureHelp, empty] }
}

enum NavigatorModel {
    /// The picture drawn as large as fits `box`, centred.
    static func imageRect(image: CGSize, in box: CGSize) -> CGRect {
        let size = LoupeZoom.fit(image, in: box)
        return CGRect(x: (box.width - size.width) / 2, y: (box.height - size.height) / 2, width: size.width, height: size.height)
    }

    /// A point in the panel as a point of the picture, 0...1 on each axis, held inside it.
    static func normalized(_ point: CGPoint, in rect: CGRect) -> CGPoint {
        guard rect.width > 0, rect.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        return CGPoint(x: min(max((point.x - rect.minX) / rect.width, 0), 1), y: min(max((point.y - rect.minY) / rect.height, 0), 1))
    }

    /// The part of the picture the view shows, 0...1 on each axis: all of it at fit, else the view's share of the zoomed
    /// picture around the (clamped) focus. The same clamp the loupe draws with, so the two never disagree.
    static func region(zoomed: Bool, focus: CGPoint, fit: CGSize, magnification: CGFloat, view: CGSize) -> CGRect {
        guard zoomed, fit.width > 0, fit.height > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let size = CGSize(width: fit.width * magnification, height: fit.height * magnification)
        let middle = LoupeZoom.clamp(focus, zoomedSize: size, view: view)
        let width = min(1, view.width / size.width), height = min(1, view.height / size.height)
        return CGRect(x: middle.x - width / 2, y: middle.y - height / 2, width: width, height: height)
    }

    /// How a drag holds the rectangle: grabbed inside it, it keeps its place under the pointer (the offset from the pointer
    /// to its middle); a press outside it puts the middle where the pointer is.
    static func grab(at point: CGPoint, region: CGRect) -> CGSize {
        region.contains(point) ? CGSize(width: region.midX - point.x, height: region.midY - point.y) : .zero
    }

    /// The point of the picture to centre the view on for a pointer at `point` (0...1) held with `grab`.
    static func focus(at point: CGPoint, grab: CGSize) -> CGPoint {
        CGPoint(x: min(max(point.x + grab.width, 0), 1), y: min(max(point.y + grab.height, 0), 1))
    }

    /// Fill: the magnification at which the picture covers the whole view, held to what the picture can reach.
    static func fillMagnification(fit: CGSize, view: CGSize, limit: CGFloat) -> CGFloat {
        guard fit.width > 0, fit.height > 0 else { return 1 }
        return min(max(view.width / fit.width, view.height / fit.height, 1), max(limit, 1))
    }

    /// What the zoom field holds when typed into: a percentage of the picture's own pixels ("150", "150%"), or the words
    /// the readout itself uses. nil for anything else.
    enum Entry: Equatable {
        case fit, fill, oneToOne
        case percent(Double)
    }

    static let percentRange: ClosedRange<Double> = 1...1600

    static func entry(_ text: String) -> Entry? {
        let word = text.trimmingCharacters(in: .whitespaces).lowercased()
        switch word {
        case "fit": return .fit
        case "fill": return .fill
        case "1:1": return .oneToOne
        default: break
        }
        let digits = word.hasSuffix("%") ? String(word.dropLast()).trimmingCharacters(in: .whitespaces) : word
        guard let value = Double(digits), value.isFinite, value > 0 else { return nil }
        return .percent(min(max(value, percentRange.lowerBound), percentRange.upperBound))
    }

    /// The loupe's ask for what was typed.
    static func ask(for entry: Entry, info: LoupeNavigatorInfo) -> LoupeZoomAsk {
        switch entry {
        case .fit: .fit
        case .fill: .fill
        case .oneToOne: .oneToOne
        case let .percent(percent): .magnify(CGFloat(percent / 100) * info.hundredPercent)
        }
    }
}
