//
//  PanelReorderViews.swift
//  LightTable
//
//  Reorderable edit panel (PanelOrder.swift): the handle and the drop row the inspector wraps around a section's heading
//  and around each control while the reorder switch is on. Kept as small views of their own so the inspector's bodies
//  stay short for the compiler.
//

import SwiftUI

/// The grip shown beside a control or a section while reordering: dragging it moves its row live (see LiveReorder.swift).
struct ReorderHandle: View {
    let state: LiveReorderState
    let id: String
    let ids: [String]
    let help: String
    let name: String
    let moved: (_ from: Int, _ to: Int) -> Void

    var body: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 9))
            .foregroundStyle(Color.white.opacity(0.45))
            .liveReorderGrip(state, id: id, ids: ids, commit: moved)
            .hoverMessage(help)
            .accessibilityLabel("\(help): \(name)")
    }
}

/// A row that shows a `ReorderHandle` beside its content while reordering. The caller puts `liveReorderRow` on whatever
/// should move with the drag (this row, or the whole section it heads).
struct ReorderRow<Content: View>: View {
    let reordering: Bool
    let state: LiveReorderState
    let id: String
    let ids: [String]
    let help: String
    let name: String
    let moved: (_ from: Int, _ to: Int) -> Void
    let content: Content

    init(reordering: Bool, state: LiveReorderState, id: String, ids: [String], help: String, name: String,
         moved: @escaping (_ from: Int, _ to: Int) -> Void, @ViewBuilder content: () -> Content) {
        self.reordering = reordering
        self.state = state
        self.id = id
        self.ids = ids
        self.help = help
        self.name = name
        self.moved = moved
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 4) {
            if reordering { ReorderHandle(state: state, id: id, ids: ids, help: help, name: name, moved: moved) }
            content
        }
    }
}
