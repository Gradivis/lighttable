import SwiftUI

/// The RGB glitch edge of a selected tool: a magenta outline nudged left and a cyan one nudged
/// right, horizontal only, added over the lit button's rounded rectangle. The palette is `GlitchStarStyle`'s.
struct GlitchHighlight: ViewModifier {
    let active: Bool
    var cornerRadius: CGFloat = 6

    var lineWidth: CGFloat = 1.5
    var nudge: CGFloat = 1.5

    func body(content: Content) -> some View {
        let look = AppearanceStore.shared.settings
        return content.overlay {
            if active, look.showsGlitch {
                ZStack {
                    edge(GlitchStarStyle.magentaRGB, dx: -nudge * look.ghostScale, opacity: look.ghostOpacity)
                    edge(GlitchStarStyle.cyanRGB, dx: nudge * look.ghostScale, opacity: look.ghostOpacity)
                }
                .allowsHitTesting(false)
            }
        }
    }

    private func edge(_ rgb: (r: Double, g: Double, b: Double), dx: CGFloat, opacity: Double) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .strokeBorder(Color(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b), lineWidth: lineWidth)
            .opacity(opacity)
            .blendMode(.plusLighter)
            .offset(x: dx)
    }
}

extension View {
    func glitchHighlight(_ active: Bool, cornerRadius: CGFloat = 6) -> some View {
        modifier(GlitchHighlight(active: active, cornerRadius: cornerRadius))
    }

    /// A main button's edge: drawn when Settings' Glitchy Buttons is on, or `always`; never on a disabled button.
    func glitchyButton(always: Bool = false, cornerRadius: CGFloat = 6) -> some View {
        modifier(GlitchyButton(always: always, cornerRadius: cornerRadius))
    }
}

private struct GlitchyButton: ViewModifier {
    let always: Bool
    let cornerRadius: CGFloat
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        content.glitchHighlight(enabled && (always || AppearanceStore.shared.settings.glitchyButtons), cornerRadius: cornerRadius)
    }
}
