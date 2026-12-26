import SwiftUI

/// The flat button for the loupe and crop tool bars: a hairline outline, a raised fill on hover or press, the small
/// chrome radius. Replaces the glass buttons; the accent stays for the active state only (the caller adds the glitch cue).
struct ToolButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { ToolBody(configuration: configuration) }

    struct ToolBody: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @Environment(\.controlDensity) private var density
        @State private var hovering = false

        var body: some View {
            configuration.label
                .padding(.horizontal, density.toolPadding)
                .frame(minHeight: density.toolHeight)
                .background(fill, in: shape)
                .overlay(shape.strokeBorder(Theme.loupeRule()))
                .opacity(enabled ? 1 : 0.45)
                .contentShape(shape)
                .onHover { hovering = $0 }
                .animation(Theme.quick, value: hovering)
        }

        private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: density.corner, style: .continuous) }

        private var fill: Color {
            if configuration.isPressed { return Theme.loupeRule(0.18) }
            return Theme.loupeRule(hovering && enabled ? 0.12 : 0.05)
        }
    }
}

extension ButtonStyle where Self == ToolButtonStyle {
    static var tool: ToolButtonStyle { ToolButtonStyle() }
}

/// The circular dark-glass button of the top bar and the loupe header (Darkroom): a hairline ring, a raised fill on hover
/// or press, and the RGB glitch edge while pressed or `active`. `onLoupe` takes the always-dark loupe's white rules; off, the
/// rules and fill follow the window like the rest of the top bar. The label sets the size (never below 28 pt).
struct RoundToolButtonStyle: ButtonStyle {
    var onLoupe = false
    var active = false

    func makeBody(configuration: Configuration) -> some View { RoundBody(configuration: configuration, onLoupe: onLoupe, active: active) }

    struct RoundBody: View {
        let configuration: Configuration
        let onLoupe: Bool
        let active: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(fill, in: Circle())
                .overlay(Circle().strokeBorder(rule))
                .glitchHighlight(active || (configuration.isPressed && enabled), cornerRadius: 100)
                .contentShape(Circle())
                .onHover { hovering = $0 }
                .animation(Theme.quick, value: hovering)
        }

        private var rule: Color { onLoupe ? Theme.loupeRule() : Theme.hairline }

        private var fill: Color {
            if onLoupe {
                if configuration.isPressed { return Theme.loupeRule(0.18) }
                return Theme.loupeRule(hovering && enabled ? 0.12 : 0.05)
            }
            if configuration.isPressed { return Theme.pressed }
            return hovering && enabled ? Theme.raised : Theme.raised.opacity(0.5)
        }
    }
}

extension View {
    /// A flat dark panel with a hairline: the bar behind overlay controls, in place of glass or material.
    func toolPanel() -> some View {
        background(Theme.loupeBar, in: RoundedRectangle(cornerRadius: ChromeStyle.corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: ChromeStyle.corner, style: .continuous).strokeBorder(Theme.loupeRule()))
    }
}

/// 208-D1: a toggle that looks like a button and, while on, shows its icon and text in the glitch
/// (accent) colour, the background left as it is, so it is plain at a glance which view options are pressed.
struct GlitchToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            configuration.label.foregroundStyle(configuration.isOn ? Theme.accent : Color.primary)
        }
        .buttonStyle(.bordered)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

extension ToggleStyle where Self == GlitchToggleStyle {
    static var glitchButton: GlitchToggleStyle { GlitchToggleStyle() }
}
