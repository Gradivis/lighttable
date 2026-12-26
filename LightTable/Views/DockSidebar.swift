//
//  DockSidebar.swift
//  LightTable
//
//  PNL1: the loupe's two sidebars and the panels docked in them (the Photo
//  panel, Presets, Edit; a Navigator later). A panel alone fills its sidebar; two or more share the height, with a
//  divider between each pair that drags (each held to its minimum). While the reorder switch is on, each panel's header
//  shows a grip: dragging it shows an accent line where the panel would land, in either sidebar (the window half the
//  pointer is in), and lets go there; Esc puts it back. Every header also has a small menu (move to the other sidebar,
//  up, down, fold, reset), so nothing needs a drag. The layout and its rules are PanelLayout.swift; decisions are
// 
//

import SwiftUI

/// A panel drag across the loupe: what is being dragged and where it would land. Frames are measured in global space.
@MainActor @Observable
final class DockDragState {
    private(set) var dragging: DockPanel?
    private(set) var target: DockDrop?
    @ObservationIgnored var frames: [DockPanel: CGRect] = [:]
    /// The window's middle, between the two sidebars: left of it drops on the left.
    @ObservationIgnored var splitX: CGFloat = 0
    @ObservationIgnored private var cancelled = false

    func drag(_ panel: DockPanel, at point: CGPoint, shown: [DockSide: [DockPanel]]) {
        guard !cancelled else { return }
        if dragging != panel { dragging = panel }
        let next = DockDrop.target(at: point, splitX: splitX, shown: shown, frames: frames, dragging: panel)
        if next != target { target = next }
    }

    /// The drop to make on release, nil when the drag was cancelled.
    func end() -> (panel: DockPanel, drop: DockDrop)? {
        defer { dragging = nil; target = nil; cancelled = false }
        guard let dragging, let target else { return nil }
        return (dragging, target)
    }

    func cancel() {
        guard dragging != nil else { return }
        cancelled = true
        dragging = nil
        target = nil
    }
}

/// What a panel's header needs from the dock.
@MainActor
struct DockContext {
    let store: DockLayoutStore
    let drag: DockDragState
    /// The reorder switch is on: the grips show.
    let reordering: Bool
    /// The panels showing in each sidebar now, top to bottom.
    let shown: [DockSide: [DockPanel]]

    func shown(beside panel: DockPanel) -> [DockPanel] {
        store.layout.side(of: panel).flatMap { shown[$0] } ?? []
    }
}

/// The grip: while the reorder switch is on (or its own drag is going), dragging it moves the panel.
struct DockGrip: View {
    let panel: DockPanel
    let context: DockContext

    var body: some View {
        if context.reordering || context.drag.dragging == panel {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 9))
                .foregroundStyle(Color.white.opacity(0.45))
                .frame(width: 12, height: 16)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { context.drag.drag(panel, at: $0.location, shown: context.shown) }
                    .onEnded { _ in
                        guard let move = context.drag.end() else { return }
                        context.store.change(context.store.layout.moving(move.panel, to: move.drop.side, before: move.drop.before))
                    })
                .background { if context.drag.dragging == panel { cancelKey } }
                .hoverMessage(DockWords.gripHelp)
                .accessibilityLabel("\(DockWords.gripHelp): \(panel.title)")
        }
    }

    private var cancelKey: some View {
        Button("") { context.drag.cancel() }
            .keyboardShortcut(.cancelAction)
            .opacity(0)
            .accessibilityHidden(true)
    }
}

/// The header's menu: the same moves as a drag, for the keyboard, VoiceOver and anyone who'd rather not drag.
struct DockMoveMenu: View {
    let panel: DockPanel
    let context: DockContext
    var items: [DockMenuItem] = []

    var body: some View {
        let layout = context.store.layout
        let side = layout.side(of: panel) ?? .right
        let beside = context.shown(beside: panel)
        let at = beside.firstIndex(of: panel)
        Menu {
            if !items.isEmpty {
                ForEach(items) { item in Button(item.title) { Task { await item.run() } } }
                Divider()
            }
            Button(DockWords.moveTo(side.other)) { change(layout.moving(panel, to: side.other, before: nil)) }
            Button(DockWords.moveUp) { change(layout.movingUp(panel, among: beside)) }
                .disabled(at == nil || at == 0)
            Button(DockWords.moveDown) { change(layout.movingDown(panel, among: beside)) }
                .disabled(at == nil || at == beside.count - 1)
            if panel.collapsible {
                Button(layout.collapsed.contains(panel) ? DockWords.expand : DockWords.collapse) { change(layout.togglingCollapse(panel)) }
            }
            Divider()
            Button(DockWords.reset) { change(.standard) }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 10, weight: .semibold))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .focusable(false)
        .foregroundStyle(Color.white.opacity(0.6))
        .hoverMessage(DockWords.menuHelp)
        .accessibilityLabel("\(DockWords.menuHelp): \(panel.title)")
    }

    private func change(_ layout: PanelLayout) { context.store.change(layout) }
}

/// A docked panel: for a boxed one (Photo, Presets) a rounded box with its header (grip, fold, title, menu) over the
/// content, which folds away to the header; the Edit panel brings its own title row. Each reports its frame for drops
/// and dims while it is being dragged.
struct DockPanelFrame<Content: View>: View {
    let panel: DockPanel
    let context: DockContext
    /// ED1: the Presets box's one line under its title, the last Preset clicked anywhere.
    var settings: UISettings = .shared
    /// FB-PRESETLINE: the Preset last applied to the photo on screen (the session's), for the Presets box's second line.
    var appliedPreset: String?
    /// P0-FIX: a clicked Preset's apply is still out, so the Last Preset line says so instead of naming it early.
    var applyingPreset = false
    /// RST1: the panel's own items at the top of its header menu.
    var menu: [DockMenuItem] = []
    @ViewBuilder let content: Content

    private var collapsed: Bool { context.store.layout.collapsed.contains(panel) }

    var body: some View {
        framed
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }, action: { context.drag.frames[panel] = $0 })
            .opacity(context.drag.dragging == panel ? 0.5 : 1)
    }

    @ViewBuilder
    private var framed: some View {
        if panel.boxed {
            VStack(alignment: .leading, spacing: EditPanel.presetsTitleSpacing) {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    // ED1: always its height while open, empty until a Preset has been clicked, so nothing below moves.
                    if panel == .presets, !collapsed {
                        // FB-PRESETLINE: the photo's own line is also always its height, so moving between photos with and
                        // without a Preset moves nothing below.
                        note(EditWords.lastPresetNote(settings.lastPreset, applying: applyingPreset))
                        note(EditWords.appliedPresetNote(appliedPreset))
                    }
                }
                if !collapsed { content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) }
            }
            .padding(EditPanel.presetsBoxPadding)
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.panelRule(0.15)))
        } else {
            content
        }
    }

    private func note(_ line: String) -> some View {
        Text(line)
            .font(.system(size: 10)).foregroundStyle(Color.white.opacity(0.5))
            .lineLimit(1).truncationMode(.tail)
            // Under the title's first letter: past the chevron, and past the grip while it shows.
            .padding(.leading, context.reordering ? 30 : 14)
            .frame(height: EditPanel.lastPresetNoteHeight, alignment: .leading)
    }

    private var header: some View {
        HStack(spacing: 4) {
            DockGrip(panel: panel, context: context)
            Button { context.store.change(context.store.layout.togglingCollapse(panel)) } label: {
                HStack(spacing: 4) {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down").font(.system(size: 9, weight: .semibold)).frame(width: 10)
                    Text(panel.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .hoverMessage(DockWords.foldHelp(collapsed: collapsed))
            .accessibilityLabel(panel.title)
            .accessibilityValue(collapsed ? DockWords.expand : DockWords.collapse)
            DockMoveMenu(panel: panel, context: context, items: menu)
        }
        .frame(height: EditPanel.presetsTitleHeight)
    }
}

/// The space between two panels; where there is an open panel on both sides it drags to share the height.
struct DockDivider: View {
    let above: DockPanel
    let panels: [DockPanel]
    let available: CGFloat
    let store: DockLayoutStore
    @State private var start: PanelLayout?
    @State private var hovering = false

    var body: some View {
        if store.layout.resizePair(below: above, in: panels) != nil {
            let lit = hovering || start != nil
            ZStack {
                Color.clear.contentShape(Rectangle())
                Rectangle().fill(Color.white.opacity(lit ? 0.5 : 0)).frame(height: lit ? 3 : 1)
            }
            .frame(height: PanelLayout.gap)
            .onHover { hovering = $0 }
            .pointerStyle(.rowResize)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    let from = start ?? store.layout
                    start = from
                    store.layout = from.resized(below: above, in: panels, by: drag.translation.height, available: available)
                }
                .onEnded { _ in
                    start = nil
                    store.save()
                })
            .hoverMessage(DockWords.dividerHelp)
            .accessibilityHidden(true)
        } else {
            Color.clear.frame(height: PanelLayout.gap)
        }
    }
}

/// One sidebar: its shown panels top to bottom, sharing the height, with the drop line while a panel is dragged here.
struct DockSidebar<Content: View>: View {
    let side: DockSide
    let panels: [DockPanel]
    let context: DockContext
    @ViewBuilder let content: (DockPanel) -> Content

    static var padding: CGFloat { 12 }

    var body: some View {
        GeometryReader { geometry in
            let available = geometry.size.height - Self.padding * 2
            let heights = context.store.layout.heights(panels, available: available)
            // SCROLL1: when the panels' minimums are taller than the window, the sidebar scrolls (either side, the same way).
            ScrollView(.vertical) {
            VStack(spacing: 0) {
                ForEach(Array(panels.enumerated()), id: \.element) { index, panel in
                    if index > 0 { DockDivider(above: panels[index - 1], panels: panels, available: available, store: context.store) }
                    content(panel)
                        // Nothing draws over the next panel, whatever its content asks for.
                        .frame(height: max(heights[panel] ?? 0, 0), alignment: .top)
                        .clipped()
                        .overlay(alignment: .top) { if lineAbove(panel) { line(offset: -PanelLayout.gap / 2) } }
                        .overlay(alignment: .bottom) { if index == panels.count - 1, lineAtFoot { line(offset: PanelLayout.gap / 2) } }
                }
                Spacer(minLength: 0)
            }
            .padding(Self.padding)
            .frame(maxWidth: .infinity, alignment: .top)
            .frame(minHeight: geometry.size.height, alignment: .top)
            .panelScrollers()
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.automatic)
        }
        .foregroundStyle(.white)
        .frame(maxHeight: .infinity)
        .navigationTag(side == .left ? "originalLoupe.leftSidebar" : "originalLoupe.rightSidebar")
    }

    private func lineAbove(_ panel: DockPanel) -> Bool {
        guard let target = context.drag.target, target.side == side else { return false }
        return target.before == panel
    }

    private var lineAtFoot: Bool {
        guard let target = context.drag.target, target.side == side else { return false }
        return target.before == nil
    }

    private func line(offset: CGFloat) -> some View {
        Rectangle().fill(Color.accentColor).frame(height: ChromeStyle.insertionLineHeight)
            .offset(y: offset)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// While a panel is dragged towards a side whose sidebar is hidden: an accent edge on that side of the picture.
struct DockEdgeHint: View {
    let side: DockSide

    var body: some View {
        Rectangle().fill(Color.accentColor.opacity(0.8)).frame(width: 4)
            .frame(maxHeight: .infinity)
            .frame(maxWidth: .infinity, alignment: side == .left ? .leading : .trailing)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
