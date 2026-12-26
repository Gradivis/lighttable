//
//  Motion.swift
//  LightTable
//
//  How the window moves between screens (alpha 31), as one rule for every screen: a short ease-in-out cross-fade,
//  and when the change goes deeper (Home into a gallery, Clients into a client page) or back out, the screen coming
//  in drifts a few points from the side it belongs to, as a pushed page does. Sideways changes (between Home and
//  Clients, from one gallery to the next, a gallery's sections, another persona) only cross-fade. Reduce Motion
//  keeps the cross-fade and drops the drift; the off-screen checks get no animation at all. The SwiftUI side is
//  `Theme.screenAnimation` and `Theme.screenTransition`.
//

import CoreGraphics
import LightTableKit

enum Motion {
    /// One duration for every screen, section, loupe and disclosure change.
    /// SK1: the active skin's (standard 0.22).
    static var duration: Double { ActiveSkin.current[.duration] }
    /// How far, in points, the incoming screen drifts as it fades in (standard 12).
    static var drift: CGFloat { CGFloat(ActiveSkin.current[.drift]) }

    enum Style: Equatable {
        /// No animation: a change shows at once.
        case instant
        /// Opacity only.
        case fade
        /// Opacity, with the incoming screen drifting in on a deeper or shallower change.
        case drift
    }

    /// `checking` is an off-screen window (`--check-navigation`): with no display clock an animation there never ends,
    /// so the screen it leaves would stay in the view tree and the next step would find two.
    static func style(reduceMotion: Bool, checking: Bool) -> Style {
        if checking { return .instant }
        return reduceMotion ? .fade : .drift
    }

    enum Direction: Equatable {
        /// Into something: the new screen comes from the trailing side.
        case deeper
        /// Back out: the new screen comes from the leading side.
        case shallower
        case across
    }

    /// How far into the window a screen is: the picker, then a persona's Home and Clients, then a client, then a
    /// gallery (opened from Home or from its client's page).
    static func depth(_ screen: Screen) -> Int {
        switch screen {
        case .personas: 0
        case .home, .galleries, .clients, .collages, .vault: 1
        case .client, .photoshoot: 2
        case .gallery: 3
        }
    }

    /// The same for Back and Forward as for a click: it follows where the window goes, not which button took it there.
    static func direction(from old: Screen?, to new: Screen) -> Direction {
        guard let old else { return .across }
        let from = depth(old), to = depth(new)
        if to > from { return .deeper }
        if to < from { return .shallower }
        return .across
    }

    /// The incoming screen's starting offset, in points along x (0 for none).
    static func offset(_ style: Style, _ direction: Direction) -> CGFloat {
        guard style == .drift else { return 0 }
        switch direction {
        case .deeper: return drift
        case .shallower: return -drift
        case .across: return 0
        }
    }
}
