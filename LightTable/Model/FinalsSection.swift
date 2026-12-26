//
//  FinalsSection.swift
//  LightTable
//
//  207-B (GENERAL CHANGES p.5): the Finals view's Originals/Edits switch becomes a Finals /
//  Historical Edits / Collages / Videos switch, each with its count in brackets. And the list of finals waiting for
//  "Sync latest finals to gallery/licensing site". Pure words and rules; the view only draws them.
//

import AppKit
import Foundation
import ImageIO

enum FinalsSection: String, CaseIterable, Hashable {
    case finals, historical, collages, videos

    var title: String {
        switch self {
        case .finals: "Finals"
        case .historical: "Historical Edits"
        case .collages: "Collages"
        case .videos: "Videos"
        }
    }

    var symbol: String {
        switch self {
        case .finals: "photo.stack"
        case .historical: "clock.arrow.circlepath"
        case .collages: "square.grid.2x2"
        case .videos: "film"
        }
    }

    /// "Videos (3)".
    func label(count: Int) -> String { "\(title) (\(count.formatted()))" }

    var help: String {
        switch self {
        case .finals: "The files in this photoshoot's Finals folder"
        case .historical: "Old finals kept apart from the current ones"
        case .collages: "The collages made from this photoshoot's finals"
        case .videos: "The finished videos in this photoshoot's Videos folder"
        }
    }
}

/// A Historical Edits file's preview tile image: a small ImageIO thumbnail, read once off the main thread; nothing is written.
enum HistoricalPreview {
    static func thumbnail(_ url: URL, maxPixels: Int = 480) async -> NSImage? {
        await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceThumbnailMaxPixelSize: maxPixels]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { NSImage(cgImage: $0, size: .zero) }
        }.value
    }
}
