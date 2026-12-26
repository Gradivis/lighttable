import SwiftUI

/// A star with a chromatic channel split when filled; an empty star is a quiet outline.
struct GlitchStar: View {
    let filled: Bool
    let size: CGFloat
    let colour: Color

    private var ghosts: [GlitchStarStyle.Ghost] { GlitchStarStyle.ghosts(filled: filled, size: size, intensity: AppearanceStore.shared.settings.effectiveGlitchIntensity) }

    var body: some View {
        ZStack {
            if ghosts.count == 2 {
                ghost(ghosts[0], tint: Self.colour(GlitchStarStyle.magentaRGB))
                ghost(ghosts[1], tint: Self.colour(GlitchStarStyle.cyanRGB))
            }
            star.foregroundStyle(colour)
        }
    }

    private static func colour(_ rgb: (r: Double, g: Double, b: Double)) -> Color {
        Color(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b)
    }

    private var star: some View {
        Image(systemName: filled ? "star.fill" : "star")
            .font(.system(size: size, weight: .medium))
    }

    private func ghost(_ ghost: GlitchStarStyle.Ghost, tint: Color) -> some View {
        star
            .foregroundStyle(tint.opacity(ghost.opacity))
            .blendMode(.plusLighter)
            .offset(x: ghost.dx, y: ghost.dy)
    }
}
