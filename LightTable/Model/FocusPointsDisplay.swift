//
//  FocusPointsDisplay.swift
//  LightTable
//
//  FP1: the originals loupe's Focus Points, the camera's AF areas drawn over the photo. The
//  reading is FocusPoints (Kit); this decides which framing the picture on screen has, so the boxes land where the camera
//  aimed, or are not drawn at all when that framing is not known. The switch is kept in preferences.json's `ui` map.
//

import Foundation
import LightTableKit

/// The framing of the picture the loupe shows, for the boxes.
enum FocusPointsFrame: Equatable, Sendable {
    /// Not drawn: a stand-in, a print layer or a preset preview, or edits whose crop LightTable can't follow.
    case hidden
    /// The photo as the camera framed it (turned upright, uncropped).
    case camera
    /// Through these LightCraft settings (orientation, straighten, crop, flips).
    case edited(String)
}

/// What a sidecar says about framing, read off the main thread with the focus points.
struct FocusPointsSidecar: Equatable, Sendable {
    var settings: String?
    /// Lightroom's own crop (`crs:HasCrop` True), which a developed preview may carry and `settings` does not describe.
    var lightroomCrop = false

    init(settings: String? = nil, lightroomCrop: Bool = false) {
        self.settings = settings
        self.lightroomCrop = lightroomCrop
    }

    init(reader: SidecarReader?) {
        self.init(settings: reader?.lcSettings, lightroomCrop: reader?.crsCrop["HasCrop"]?.lowercased() == "true")
    }

    static func read(for original: URL) -> FocusPointsSidecar {
        FocusPointsSidecar(reader: SidecarReader.sidecar(of: original).flatMap(SidecarReader.read))
    }
}

/// One original's focus points as loaded, with its sidecar.
struct FocusPointsLoad: Sendable {
    var key: String
    var points: FocusPoints?
    var sidecar: FocusPointsSidecar

    static func read(_ file: URL, key: String) -> FocusPointsLoad {
        FocusPointsLoad(key: key, points: FocusPoints.read(file), sidecar: .read(for: file))
    }

    /// Manual focus, or a file the camera wrote no focus data in (or one LightTable can't read it from).
    var noData: Bool { points?.areas.isEmpty ?? true }
}

enum FocusPointsDisplay {
    static let preferencesKey = "focusPoints"

    /// - Parameters:
    ///   - sessionDocument: the open edit's settings (the engine render is drawn through them).
    ///   - overlaid: a print layer or a preset preview is on screen instead of the edit itself.
    ///   - versionDocument: VC1d, the document of the version 2+ the photo shows (its developed preview is drawn through
    ///     it, not through the sidecar's version 1); nil for version 1.
    static func frame(look: OriginalLoupeModel.Look, source: OriginalLoupeModel.Source, sessionDocument: String?,
                      sidecar: FocusPointsSidecar, overlaid: Bool, versionDocument: String? = nil) -> FocusPointsFrame {
        switch look {
        case .standIn: return .hidden
        case .engineRender: return overlaid ? .hidden : sessionDocument.map(FocusPointsFrame.edited) ?? .camera
        case .source:
            switch source {
            case .original: return .camera
            case .developed:
                if let settings = versionDocument ?? sidecar.settings { return .edited(settings) }
                return sidecar.lightroomCrop ? .hidden : .camera
            case .developing, .offline, .missing: return .hidden
            }
        }
    }

    /// The rail's word: what the switch does, or, while it is on, that this photo has nothing to show.
    static func railName(on: Bool, load: FocusPointsLoad?) -> String {
        on && load?.noData == true ? FocusPointsWords.noData : FocusPointsWords.railName
    }

    static func help(on: Bool, load: FocusPointsLoad?) -> String {
        guard on else { return FocusPointsWords.offHelp }
        guard let load else { return FocusPointsWords.onHelp }
        if load.noData { return FocusPointsWords.noDataHelp }
        return load.points?.isLiveView == true ? FocusPointsWords.liveViewHelp : FocusPointsWords.onHelp
    }
}

// PLACEHOLDER WORDING: The user to change.
enum FocusPointsWords {
    static let railName = "Focus Points"
    static let noData = "No focus data"
    static let liveView = "Live View"
    static let offHelp = "Show where the camera focused: filled boxes were in focus, outlined ones were chosen but not in focus."
    static let onHelp = "Focus Points are on: filled boxes were in focus, outlined ones were chosen but not in focus. Click to hide them."
    static let liveViewHelp = "Shot in Live View: the box is the area the camera focused on, not a measure of sharpness. Click to hide it."
    static let noDataHelp = "No focus data: focused by hand, or the camera recorded none (Canon CR2 and Fujifilm RAF only). Click to turn Focus Points off."
}
