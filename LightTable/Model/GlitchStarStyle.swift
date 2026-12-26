import Foundation
import LightTableKit

/// The RGB glitch look of a star: two ghost copies split off the main star. Pure numbers so tests can see them.
enum GlitchStarStyle {
    struct Ghost: Equatable {
        let dx: CGFloat
        let dy: CGFloat
        let opacity: Double
    }

    /// SK1: from the active skin; the standard skin's are the values below.
    static var offsetFraction: CGFloat { CGFloat(ActiveSkin.current[.glitchOffsetFraction]) }
    /// The chromatic edge of a selected control: magenta #ff2a6d shifted left, cyan
    /// #05d9e8 shifted right, horizontal only, about 0.6 strong.
    static var ghostOpacity: Double { ActiveSkin.current[.ghostOpacity] }
    static var magentaRGB: (r: Double, g: Double, b: Double) { rgb(.glitchMagenta) }
    static var cyanRGB: (r: Double, g: Double, b: Double) { rgb(.glitchCyan) }

    private static func rgb(_ role: Skin.ColourRole) -> (r: Double, g: Double, b: Double) {
        let c = ActiveSkin.current[role].dark
        return (c.red, c.green, c.blue)
    }

    /// Magenta ghost first, cyan ghost second. An empty star stays quiet: no ghosts.
    /// `intensity` is the Appearance setting: 1 is the look above, 0 has no ghosts, more is stronger.
    static func ghosts(filled: Bool, size: CGFloat, intensity: Double = 1) -> [Ghost] {
        guard filled, intensity > 0 else { return [] }
        let step = size * offsetFraction * intensity
        let opacity = min(1, ghostOpacity * intensity)
        return [
            Ghost(dx: -step, dy: 0, opacity: opacity),
            Ghost(dx: step, dy: 0, opacity: opacity),
        ]
    }
}
