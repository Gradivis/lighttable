import SwiftUI

/// A frosted-glass bar with a thin RGB glitch edge pinned to the bottom centre of its parent: the controls sit in one row, and scroll sideways when the window is too narrow for them.
struct GlassBar<Content: View>: View {
    private let spacing: CGFloat
    private let content: Content

    init(spacing: CGFloat = 8, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        VStack {
            Spacer(minLength: 0)
            ViewThatFits(in: .horizontal) {
                row
                ScrollView(.horizontal, showsIndicators: false) { row }
            }
            .controlSize(.small)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: ChromeStyle.corner, style: .continuous))
            .modifier(GlitchHighlight(active: true, cornerRadius: ChromeStyle.corner,
                                         lineWidth: ChromeStyle.glassEdgeLineWidth, nudge: ChromeStyle.glassEdgeNudge))
        }
        .padding(8)
    }

    private var row: some View {
        HStack(spacing: spacing) { content }
    }
}
