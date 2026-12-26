//
//  ControlDensity.swift
//  LightTable
//
//  UI1: "slightly larger and rounded buttons and filters and drop-downs; it all feels a bit hard and
//  cramped." Settings › Appearance › Roomier controls switches the chrome's controls between today's look (standard,
//  the default) and a roomier one, so the two can be compared before one becomes the default. The setting is read once at
//  each window's root and handed down the environment; the shared button styles, the filter bars and the top bar read it
//  from there. Sliders and the edit panels' layout are not touched.
//

import SwiftUI

enum ControlDensity: Equatable {
    /// Today's look, value for value: every metric below is the one the views had before UI1.
    case standard
    case roomy

    init(roomy: Bool) { self = roomy ? .roomy : .standard }

    var isRoomy: Bool { self == .roomy }

    /// The size a call site asked for, one step larger when roomy.
    func size(_ base: ControlSize) -> ControlSize {
        guard isRoomy else { return base }
        switch base {
        case .mini: return .small
        case .small: return .regular
        case .regular: return .large
        case .large, .extraLarge: return .extraLarge
        @unknown default: return base
        }
    }

    /// Bordered buttons and menus: the system's shape, or a pill.
    var borderShape: ButtonBorderShape { isRoomy ? .capsule : .automatic }
    /// Drawn buttons, fields and the persona switcher.
    var corner: CGFloat { isRoomy ? 9 : ChromeStyle.corner }
    var controlHeight: CGFloat { isRoomy ? 34 : ChromeStyle.controlHeight }
    /// The primary button's side padding.
    var buttonPadding: CGFloat { isRoomy ? 16 : 12 }
    /// The loupe and crop bars' tool buttons.
    var toolHeight: CGFloat { isRoomy ? 30 : ChromeStyle.controlHeight - 4 }
    var toolPadding: CGFloat { isRoomy ? 11 : 8 }
    /// The gap between filter controls in a row.
    var filterSpacing: CGFloat { isRoomy ? 14 : 10 }
    var chipSpacing: CGFloat { isRoomy ? 8 : 6 }
    var chipHeight: CGFloat { isRoomy ? 30 : 24 }
    var chipPadding: CGFloat { isRoomy ? 14 : 10 }
    /// Home's tag chips: the control corner today, a capsule when roomy.
    var tagChipCorner: CGFloat { isRoomy ? chipHeight / 2 : ChromeStyle.corner }
    /// The top bar's round icon buttons and search field.
    var barButtonSide: CGFloat { isRoomy ? 32 : 28 }
    var fieldHeight: CGFloat { isRoomy ? 34 : 30 }
    /// A fixed control width, widened when roomy so the larger text never truncates.
    func width(_ base: CGFloat) -> CGFloat { isRoomy ? (base * 1.2).rounded() : base }
}

extension EnvironmentValues {
    @Entry var controlDensity: ControlDensity = .standard
}

extension View {
    /// A bordered menu, button, picker or switch at `base` size today, one size up and pill-shaped when roomy.
    func densityControl(_ base: ControlSize = .small) -> some View { modifier(DensityControl(base: base)) }

    /// At a window's root: hands the Appearance setting down to every view in it.
    func controlDensityRoot() -> some View { modifier(ControlDensityRoot()) }
}

private struct DensityControl: ViewModifier {
    let base: ControlSize
    @Environment(\.controlDensity) private var density

    func body(content: Content) -> some View {
        content.controlSize(density.size(base)).buttonBorderShape(density.borderShape)
    }
}

private struct ControlDensityRoot: ViewModifier {
    func body(content: Content) -> some View {
        content.environment(\.controlDensity, AppearanceStore.shared.settings.controlDensity)
    }
}
