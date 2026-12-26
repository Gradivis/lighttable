import LightTableKit
import SwiftUI

/// What the views drawn off screen in the tests take from Theme.swift and OriginalLoupe.swift, which bring the
/// whole app with them. Looks only, nothing here changes a size; if either ever joins the test target, delete its part.
enum Theme {
    static let accent = Color.teal
    static let panelDivider = Color.teal
    static let warning = Color.orange
    static let raised = Color.gray
    enum TypeScale {
        static let sheetTitle = Font.system(size: 17, weight: .semibold)
        static let headline = Font.system(size: 13, weight: .semibold)
        static let caption = Font.system(size: 11)
    }
    static func panelRule(_ opacity: Double = ChromeStyle.hairlineOpacity) -> Color { Color.white.opacity(opacity) }
    static func loupeRule(_ opacity: Double = ChromeStyle.hairlineOpacity) -> Color { Color.white.opacity(opacity) }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.padding(.horizontal, 12).frame(minHeight: 28).background(Theme.accent)
    }
}

struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View { content }
}

struct Thumbnail: View {
    let url: URL
    var fill = false
    var keepsShown = false
    var hidden: Bool?
    var body: some View { Theme.raised }
}

extension View {
    func navigationTag(_ name: String) -> some View { self }
    func publicBlur(hidden: Bool) -> some View { self }
}

extension LoupeCursor {
    var style: PointerStyle { .default }
}
