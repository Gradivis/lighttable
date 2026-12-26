import SwiftUI

/// Edit panel header styling (Darkroom baseline): flat, small, medium weight, no chips. Style only; behaviour stays with the caller.
extension View {
    func panelTitleStyle() -> some View {
        font(.system(size: ChromeStyle.panelTitleSize, weight: .medium))
    }

    func sectionTitleStyle() -> some View {
        font(.system(size: ChromeStyle.sectionTitleSize, weight: .medium))
    }

    /// A group's heading inside a panel: smaller than the open section's title, with the same ghost split.
    func groupHeading(_ title: String) -> some View {
        GlitchTitle(title: title, size: ChromeStyle.groupHeadingSize, glitched: true)
            .foregroundStyle(Color.white.opacity(ChromeStyle.groupHeadingOpacity))
    }

    /// The editing panel's on/off settings: a small switch in the accent.
    func panelSwitch() -> some View {
        toggleStyle(.switch).tint(Theme.accent).densityControl(.mini)
    }

    /// TITLE1: an editing panel section's title, larger with the RGB ghost split while the section is open.
    func sectionTitle(_ title: String, expanded: Bool) -> some View {
        GlitchTitle(title: title, size: expanded ? ChromeStyle.expandedSectionTitleSize : ChromeStyle.sectionTitleSize, glitched: expanded)
    }

    /// Reset as quiet text: no bordered or filled chip.
    func quietResetStyle() -> some View {
        buttonStyle(.plain)
            .font(.system(size: ChromeStyle.resetSize, weight: .regular))
            .foregroundStyle(Color.white.opacity(ChromeStyle.resetOpacity))
    }
}

/// TITLE1: the glitch is GlitchStar's own (`GlitchStarStyle.ghosts`: a magenta copy nudged left and a cyan one right,
/// horizontal only), drawn on the open title's text and following the Appearance strength. It never animates.
struct GlitchTitle: View {
    let title: String
    let size: CGFloat
    let glitched: Bool
    /// 208-D4: the page and editor titles use the same split at a larger size.
    var weight: Font.Weight = .medium

    var body: some View {
        let ghosts = glitched ? GlitchStarStyle.ghosts(filled: true, size: size, intensity: AppearanceStore.shared.settings.effectiveGlitchIntensity) : []
        ZStack(alignment: .leading) {
            if ghosts.count == 2 {
                ghost(ghosts[0], size: size, rgb: GlitchStarStyle.magentaRGB)
                ghost(ghosts[1], size: size, rgb: GlitchStarStyle.cyanRGB)
            }
            text(size)
        }
    }

    private func text(_ size: CGFloat) -> some View {
        Text(title).font(.system(size: size, weight: weight)).lineLimit(1)
    }

    private func ghost(_ ghost: GlitchStarStyle.Ghost, size: CGFloat, rgb: (r: Double, g: Double, b: Double)) -> some View {
        text(size)
            .foregroundStyle(Color(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b).opacity(ghost.opacity))
            .blendMode(.plusLighter)
            .offset(x: ghost.dx, y: ghost.dy)
            .accessibilityHidden(true)
    }
}
