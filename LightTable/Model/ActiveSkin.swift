//
//  ActiveSkin.swift
//  LightTable
//
//  SK1: the skin the app draws with. `ChromeStyle`, `GlitchStarStyle`, `Motion` and `Theme` read their numbers and
//  colours from it, so a view reading one redraws when the skin changes. No file access here (`AppearanceStore` chooses
//  and loads the skin), so tests can read the constants without touching the person's settings.
//

import LightTableKit
import Observation

@Observable
final class ActiveSkin: @unchecked Sendable {
    static let shared = ActiveSkin()

    var skin = Skin.standard
    /// The file in the Skins folder it came from; nil for the built-in standard skin.
    var fileName: String?

    static var current: Skin { shared.skin }
}
