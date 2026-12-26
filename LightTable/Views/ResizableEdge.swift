import SwiftUI

/// Reports the window's width for a view that sits at the window's right edge (its right edge in window coordinates).
struct WindowWidthReader: ViewModifier {
    @Binding var width: CGFloat

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).maxX }, action: { width = $0 })
    }
}

/// A right-docked panel whose leading edge drags: 240 pt up to half the window, remembered per scene under `key`.
struct ResizableEdge: ViewModifier {
    @SceneStorage private var stored: Double
    @State private var windowWidth: CGFloat = 2000
    @State private var dragStart: Double?
    @State private var hovering = false

    init(key: String) {
        _stored = SceneStorage(wrappedValue: Double(EditPanel.width), key)
    }

    func body(content: Content) -> some View {
        content
            .frame(width: EditPanel.clamped(CGFloat(stored), window: windowWidth))
            .modifier(WindowWidthReader(width: $windowWidth))
            .overlay(alignment: .leading) { handle }
    }

    private var handle: some View {
        PanelEdgeLine(lit: hovering || dragStart != nil, alignment: .leading)
            .onHover { hovering = $0 }
            .pointerStyle(.columnResize)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    let start = dragStart ?? stored
                    dragStart = start
                    stored = Double(EditPanel.dragged(from: CGFloat(start), translation: drag.translation.width, window: windowWidth))
                }
                .onEnded { _ in dragStart = nil })
    }
}

/// A resizable panel's drag strip: a 1 pt hairline always, a thicker brighter one under the pointer and while dragging.
/// The line is drawn, not a clear strip, so the edge can be seen and takes the pointer over the panel's scroll view.
struct PanelEdgeLine: View {
    let lit: Bool
    let alignment: Alignment

    var body: some View {
        ZStack(alignment: alignment) {
            Color.clear.contentShape(Rectangle())
            Rectangle().fill(Color.white.opacity(lit ? 0.5 : 0.18)).frame(width: lit ? 3 : 1)
        }
        .frame(width: 6)
    }
}
