//
//  SuperLoupe.swift
//  LightTable
//
//  Zoom slice: the lens that follows the pointer over a zoomed picture. On unless switched off
//  in Settings › Editor Features; a stored value that is missing or not a yes/no means on. The views bind
//  UISettings.superLoupe (SET1: preferences.json's `ui` map, default true there too); this type is the tested statement
//  of the rule.
//

import CoreGraphics
import Foundation
import LightTableKit

struct SuperLoupePreference {
    static let key = "LightTable.superLoupe"

    var load: () throws -> Any?
    var save: (Bool) throws -> Void

    /// On unless it was switched off: a missing, unreadable or unrecognised stored value means on.
    var on: Bool { ((try? load()) ?? nil) as? Bool ?? true }

    func set(_ on: Bool) { try? save(on) }
}

enum SuperLoupe {
    /// PLACEHOLDER sizes: the lens' diameter in points and how many times it magnifies what is drawn under it.
    static let diameter: CGFloat = 160
    static let magnification: CGFloat = 3

    /// The part of the drawn picture (in its own points, origin top left) the lens shows for a pointer at `cursor`: a
    /// `lens / magnification` square about the pointer, moved inward at the picture's edges (never shrunk or past them).
    /// An axis shorter than that square is shown whole.
    static func source(cursor: CGPoint, in picture: CGSize, lens: CGFloat, magnification: CGFloat) -> CGRect {
        let side = lens / max(magnification, 0.001)
        func axis(_ cursor: CGFloat, _ length: CGFloat) -> (CGFloat, CGFloat) {
            guard length > side else { return (0, max(length, 0)) }
            return (min(max(cursor - side / 2, 0), length - side), side)
        }
        let (x, width) = axis(cursor.x, picture.width)
        let (y, height) = axis(cursor.y, picture.height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// BUG-LOUPE: where a sharp tile (rendered for `frameWidth` pixels across the whole picture, at `at`) sits over the
    /// picture drawn `drawnWidth` points wide, in the picture's points. The loupe and the lens both draw it there.
    static func tileRect(_ at: PixelRect, frameWidth: Int, drawnWidth: CGFloat) -> CGRect {
        let scale = CGFloat(frameWidth) / max(drawnWidth, 1)
        return CGRect(x: CGFloat(at.x) / scale, y: CGFloat(at.y) / scale, width: CGFloat(at.width) / scale, height: CGFloat(at.height) / scale)
    }

    /// The lens is a super-zoom: it shows only over a zoomed picture under an idle pointer, never during a drag or pan,
    /// and never over the crop or heal tool, which need the picture as it is.
    static func isVisible(zoomed: Bool, pointerInside: Bool, dragging: Bool, toolShown: Bool) -> Bool {
        zoomed && pointerInside && !dragging && !toolShown
    }
}

/// PLACEHOLDER WORDING: The user to change.
enum SuperLoupeWords {
    static let switchLabel = "Show a magnifier at the pointer"
    static let help = "A round magnifier follows the pointer over a photo in the loupe. It magnifies the picture already on screen, so it is as sharp as the zoom level. On by default; switch it off here."
}
