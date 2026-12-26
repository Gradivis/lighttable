import Observation
import SwiftUI

/// Live drag-to-reorder for a vertical list: the grip is dragged, the row follows the pointer, the rows it passes slide
/// out of the way, and the move is committed on release (Esc puts everything back). One state per list; the decision of
/// where the row belongs, and which row edge carries the accent insertion line, is `ReorderSlot`.
@MainActor @Observable
final class LiveReorderState {
    struct Active: Equatable {
        let id: String
        let ids: [String]
        let from: Int
        var offset: CGFloat
        var target: Int
    }

    private(set) var active: Active?
    @ObservationIgnored var heights: [String: CGFloat] = [:]
    @ObservationIgnored private var cancelled = false

    var isDragging: Bool { active != nil }

    func drag(id: String, ids: [String], offset: CGFloat) {
        guard !cancelled else { return }
        if active == nil {
            guard let from = ids.firstIndex(of: id) else { return }
            active = Active(id: id, ids: ids, from: from, offset: 0, target: from)
        }
        guard var current = active else { return }
        current.offset = offset
        current.target = ReorderSlot.target(forOffset: offset, rowHeights: current.ids.map { heights[$0] ?? 0 }, from: current.from)
        active = current
    }

    /// The edge of this row that shows the insertion line, nil for every row but the one the drop lands beside.
    func lineEdge(for id: String) -> ReorderSlot.Edge? {
        guard let current = active, let index = current.ids.firstIndex(of: id) else { return nil }
        return ReorderSlot.lineEdge(index: index, from: current.from, target: current.target)
    }

    /// The move to make on release, nil when the row went nowhere or the drag was cancelled.
    func end() -> (from: Int, to: Int)? {
        defer { active = nil; cancelled = false }
        guard let current = active, current.target != current.from else { return nil }
        return (current.from, current.target)
    }

    func cancel() {
        guard active != nil else { return }
        cancelled = true
        active = nil
    }

    /// How far a row is drawn from its place: the dragged one follows the pointer, its neighbours step aside.
    func shift(for id: String) -> CGFloat {
        guard let current = active, let index = current.ids.firstIndex(of: id) else { return 0 }
        if id == current.id { return current.offset }
        let height = heights[current.id] ?? 0
        if current.from < current.target, index > current.from, index <= current.target { return -height }
        if current.from > current.target, index >= current.target, index < current.from { return height }
        return 0
    }
}

/// Put on each row of a reorderable list: measures it, moves it with the drag and lifts the dragged one above the rest.
struct LiveReorderRow: ViewModifier {
    let state: LiveReorderState
    let id: String
    /// False leaves the row alone (a copy of it elsewhere, or the reorder switch off).
    var enabled = true

    func body(content: Content) -> some View {
        let dragged = enabled && state.active?.id == id
        let shift = enabled ? state.shift(for: id) : 0
        let edge = enabled ? state.lineEdge(for: id) : nil
        content
            // Enabled is part of the measured value: turning the reorder switch on changes no height, so measuring the
            // height alone never reported the rows and every one counted as zero high.
            .onGeometryChange(for: CGFloat?.self, of: { enabled ? $0.size.height : nil },
                              action: { if let height = $0 { state.heights[id] = height } })
            .overlay(alignment: edge == .bottom ? .bottom : .top) {
                if edge != nil {
                    Rectangle().fill(Color.accentColor).frame(height: ChromeStyle.insertionLineHeight)
                        .offset(y: edge == .bottom ? ChromeStyle.insertionLineHeight : -ChromeStyle.insertionLineHeight)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .offset(y: shift)
            .zIndex(dragged ? 1 : 0)
            .animation(dragged ? nil : .snappy(duration: 0.15), value: shift)
            .background { if dragged { cancelKey } }
    }

    private var cancelKey: some View {
        Button("") { state.cancel() }
            .keyboardShortcut(.cancelAction)
            .opacity(0)
            .accessibilityHidden(true)
    }
}

/// Put on the grip: dragging it moves its row; `commit` gets the old and new index on release.
struct LiveReorderGrip: ViewModifier {
    let state: LiveReorderState
    let id: String
    let ids: [String]
    let commit: (_ from: Int, _ to: Int) -> Void

    func body(content: Content) -> some View {
        content.gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { state.drag(id: id, ids: ids, offset: $0.translation.height) }
            .onEnded { _ in if let move = state.end() { commit(move.from, move.to) } })
    }
}

extension View {
    func liveReorderRow(_ state: LiveReorderState, id: String, enabled: Bool = true) -> some View {
        modifier(LiveReorderRow(state: state, id: id, enabled: enabled))
    }

    func liveReorderGrip(_ state: LiveReorderState, id: String, ids: [String],
                         commit: @escaping (_ from: Int, _ to: Int) -> Void) -> some View {
        modifier(LiveReorderGrip(state: state, id: id, ids: ids, commit: commit))
    }
}
