//
//  LoupeLayout.swift
//  LightTable
//
//  Layout slice: what the originals loupe's bars hold and in which order, the photo's own
//  facts for the top bar, and the window zoom a double-click on the top bar asks for. The views draw from these, so
//  the order is testable without a window. All wording here is placeholder, for the user to replace.
//

import SwiftUI
import AppKit
import ImageIO
import LightTableKit

/// The photo's own facts, read with ImageIO; every field may be missing. The top bar shows them first.
struct PhotoInfo: Equatable {
    var camera: String?
    var lens: String?
    var shutter: Double?
    var aperture: Double?
    var iso: Int?
    var focalLength: Double?
    /// RAF1: a Fujifilm RAF's film simulation, last on the line.
    var filmSimulation: String?

    /// "Canon EOS 5D Mark III · EF100mm f/2.8L Macro IS USM"; empty when the file says neither.
    var cameraLine: String { [camera, lens].compactMap { $0 }.joined(separator: " · ") }

    /// "100mm · f/3.2 · 1/1600 · ISO 640"; the settings the file gives, in that order.
    var exposureLine: String {
        var parts: [String] = []
        if let focalLength { parts.append(Self.number(focalLength) + "mm") }
        if let aperture { parts.append("f/" + Self.number(aperture)) }
        if let shutter { parts.append(Self.shutterText(shutter)) }
        if let iso { parts.append("ISO \(iso)") }
        return parts.joined(separator: " · ")
    }

    /// Everything the top bar's photo line shows, camera first.
    var line: String { [cameraLine, exposureLine, filmSimulation ?? ""].filter { !$0.isEmpty }.joined(separator: " · ") }

    private static func number(_ value: Double) -> String { String(format: "%g", (value * 10).rounded() / 10) }

    static func shutterText(_ seconds: Double) -> String {
        guard seconds > 0 else { return "" }
        if seconds >= 1 { return number(seconds) + "s" }
        return "1/\(Int((1 / seconds).rounded()))"
    }

    static func read(_ url: URL) -> PhotoInfo {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return PhotoInfo() }
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        func text(_ value: Any?) -> String? {
            (value as? String).map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        var info = PhotoInfo()
        info.camera = text(tiff[kCGImagePropertyTIFFModel])
        info.lens = text(exif[kCGImagePropertyExifLensModel])
        info.shutter = (exif[kCGImagePropertyExifExposureTime] as? NSNumber)?.doubleValue
        info.aperture = (exif[kCGImagePropertyExifFNumber] as? NSNumber)?.doubleValue
        info.iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first?.intValue
        info.focalLength = (exif[kCGImagePropertyExifFocalLength] as? NSNumber)?.doubleValue
        info.filmSimulation = FujiFilmSimulation.name(url)
        return info
    }
}

/// The filmstrip's badges, one corner each, named by a tooltip. (The shoot's selection is not ticked in the strip: a
/// checkmark there means a pick, so it never reads as photos linked.)
enum StripBadge: CaseIterable {
    case picked, edited, copies

    var symbol: String {
        switch self {
        case .picked: "checkmark"
        case .edited: "circle.lefthalf.striped.horizontal"
        case .copies: VersionStripWords.stackSymbol
        }
    }
    var help: String {
        switch self {
        case .picked: "Picked"
        case .edited: "Has edits"
        case .copies: "Main photo with copies"
        }
    }
    var corner: Alignment {
        switch self {
        case .picked: .topLeading
        case .edited: .topTrailing
        case .copies: .bottomTrailing
        }
    }
}

/// What the originals loupe's bars share: the tool rail, the placeholder words and the fixed sizes. The bars' order is
/// drawn in `OriginalLoupe.header` and `footer`; close and the panel toggle keep the top bar's right end (where they were),
/// so nothing a hand has learned moves (docs/UI-STABILITY.md).
enum LoupeBars {
    /// The right-hand tool rail: Develop is live (it shows or hides the editing panel), and so are the tools marked `live`; the rest are greyed and inert.
    struct Tool: Equatable {
        var name: String
        var symbol: String
        var live: Bool
        /// Opens the crop tool (over the editing panel's session) instead of toggling the panel.
        var cropTool = false
        /// Opens the heal tool (the same crop-off picture, spots drawn over it).
        var healTool = false
        /// RE1: opens the Red Eye tool (the same crop-off picture, its eyes drawn over it).
        var redEyeTool = false
        /// Shows or hides the main and copies bar; it makes no copy.
        var duplicateTool = false
        /// Switches reordering on and off for every visible panel (the grips on the left and the right).
        var reorderTool = false
        /// H1: shows the History panel in the dock in place of the Develop panels (opening the dock when it is shut).
        var historyTool = false
        /// Masks step 2B: shows the Masks panel there, the same way.
        var maskTool = false
    }

    static let rail: [Tool] = [
        Tool(name: "Develop", symbol: "slider.horizontal.3", live: true),
        Tool(name: "Crop", symbol: "crop", live: true, cropTool: true),
        Tool(name: "Retouch", symbol: "bandage", live: true, healTool: true),
        Tool(name: "Red Eye", symbol: "eye", live: true, redEyeTool: true),
        Tool(name: VersionStripWords.duplicatePhoto, symbol: VersionStripWords.stackSymbol, live: true, duplicateTool: true),
        Tool(name: "Masks", symbol: "circle.dashed", live: true, maskTool: true),
        Tool(name: "Presets", symbol: "square.stack", live: false),
        Tool(name: "History", symbol: "clock", live: true, historyTool: true),
    ]

    /// 208-E: Arrange panels sits alone at the foot of the rail, where Export used to be.
    static let arrange = Tool(name: "Arrange panels", symbol: "slider.horizontal.below.square.filled.and.square", live: true, reorderTool: true)

    /// 208-E1: decision mode keeps only Develop and History above Focus points, Soft Proof and Export.
    static let decisionRail: [Tool] = rail.filter { $0.name == "Develop" || $0.historyTool }

    /// 208-E1: the loupe opens with the editor panels (when left shown) everywhere but decision mode.
    static func opensWithEditor(deciding: Bool) -> Bool { !deciding }

    /// 208-E1: the before/after button is not in decision mode.
    static func showsBeforeAfter(deciding: Bool) -> Bool { !deciding }

    static func tools(deciding: Bool) -> [Tool] { deciding ? decisionRail : rail }

    /// E2: the rail's last icon (Export Photo…), drawn apart from `rail` at its foot so the tools above never move.
    static let exportSymbol = "photo.badge.arrow.down"

    static let comingLater = "Coming later"
    // PLACEHOLDER WORDING: The user to change.
    static let zoomHelp = "Zoom level. Scroll up or down, or pinch, to zoom at the pointer; hold Option to scroll the photo instead."

    /// Heights and widths of the bars, fixed so nothing moves between photos or views.
    static let barHeight: CGFloat = 56
    static let bottomBarHeight: CGFloat = 44
    /// FILMH1: the strip's height until the user drags it (UISettings keeps the dragged one); double-click on the handle returns here.
    static let filmstripHeight: CGFloat = 76
    static let filmstripMinHeight: CGFloat = 56
    static let filmstripMaxHeight: CGFloat = 200
    static func clampedFilmstripHeight(_ height: Double) -> Double {
        height.isFinite ? min(max(height, Double(filmstripMinHeight)), Double(filmstripMaxHeight)) : Double(filmstripHeight)
    }

    /// The tiles fill the strip less its 6 pt padding above and below, in the 80 x 64 shape they have at 76 pt.
    static func filmstripTileSize(forHeight height: Double) -> CGSize {
        let tile = clampedFilmstripHeight(height) - 12
        return CGSize(width: tile * 1.25, height: tile)
    }

    /// The strip's badges grow and shrink with the tile (1 at the standard height).
    static func filmstripMarkScale(forHeight height: Double) -> CGFloat {
        filmstripTileSize(forHeight: height).height / 64
    }
    static let railWidth: CGFloat = 48
    /// The right-hand tool rail shows each tool's name under its icon, so it is wider than the left rail.
    static let toolRailWidth: CGFloat = 66
    static let toolRailButtonHeight: CGFloat = 46

    /// UI polish: the filmstrip rests dimmed and comes up to full when the pointer is over it.
    static let filmstripRestingOpacity = 0.5
    static let filmstripFadeSeconds = 0.15
    static func filmstripOpacity(hovered: Bool) -> Double { hovered ? 1 : filmstripRestingOpacity }

    /// "7 of 232", at the end of the photo's line.
    static func position(_ index: Int, of count: Int) -> String { "\(index + 1) of \(count)" }
}

protocol WindowZooming: AnyObject {
    func zoom(_ sender: Any?)
}

extension NSWindow: WindowZooming {}

/// A double-click on the top bar zooms the window to full size (standard zoom, not full screen).
enum WindowZoom {
    @discardableResult
    static func doubleClick(clickCount: Int, window: (any WindowZooming)?) -> Bool {
        guard clickCount == 2, let window else { return false }
        window.zoom(nil)
        return true
    }
}
