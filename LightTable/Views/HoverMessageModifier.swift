//
//  HoverMessageModifier.swift
//  LightTable
//
//  TIP1: `.hoverMessage("text")` is a native macOS tooltip everywhere. Hover text no longer goes to the
//  loupe's bottom bar: it is the last place the eye looks. The bar keeps its other content.
//
//  TIP2: SwiftUI's own `.help` showed no tooltips on the user's Mac (2026-12-07), so `.help` with a String is taken
//  over here (it shadows SwiftUI's) and also lays an AppKit `toolTip` behind the view. `.help` stays for VoiceOver.
//

import AppKit
import SwiftUI

extension EnvironmentValues {
    /// S5: the editor (edit panel, Presets, crop and heal tools) writes nothing to the bottom bar's line; swapping the
    /// key hints for help text as the pointer moved made the bar flicker. Since TIP1 nothing
    /// writes hover text to the bar anywhere: tooltips replace it, so this flag changes nothing.
    @Entry var hoverMessagesMuted = false
    /// Only a photo is on show: no tooltip of a control behind it may appear over it.
    @Entry var toolTipsHidden = false
}

extension View {
    func help(_ text: String) -> some View {
        help(Text(verbatim: text)).background(AppKitToolTip(text: text))
    }

    func hoverMessage(_ text: String) -> some View { help(text) }

    func hoverMessagesMuted() -> some View { environment(\.hoverMessagesMuted, true) }
}

/// Behind the view, so a child's own tooltip lies over its container's; it never takes a click.
private struct AppKitToolTip: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> ToolTipView { ToolTipView() }

    func updateNSView(_ view: ToolTipView, context: Context) {
        let wanted = text.isEmpty || context.environment.toolTipsHidden ? nil : text
        if view.toolTip != wanted { view.toolTip = wanted }
    }

    final class ToolTipView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
    }
}
