//
//  HealOverlay.swift
//  LightTable
//
//  Heal tool slice: the heal tool drawn over the loupe's crop-off picture (HealFrame holds the maths, HealToolModel the
//  pointer and the commands). Spots are circles; the selected one also shows its source circle and a thin line to it.
//  Everything is an overlay on the picture's own area and every control is always there, dimmed when it does not apply,
//  so nothing moves when the tool opens or a spot is selected (docs/UI-STABILITY.md). All wording is PLACEHOLDER (EditWords).
//

import LightTableKit
import SwiftUI

struct HealOverlay: View {
    let session: EditSession
    let tool: HealToolModel
    /// The crop-off picture's size and where it is drawn in this view; nil until that picture is on screen.
    let picture: CGSize?
    let imageRect: CGRect?
    /// HEAL-UX Q5: `picture` is the loupe's cropped, straightened picture, not the crop-off one.
    var cropped = false

    @State private var grabbed = false
    /// The pointer over the picture, for the brush-size ring.
    @State private var hover: CGPoint?

    var body: some View {
        let state = HealToolState.of(session)
        let ready = state == .ready
        let selected = tool.selection(in: session)
        let spots = session.spots
        ZStack {
            if ready, let picture, let imageRect, let frame = frame(picture, imageRect) {
                neuralCanvas(frame, selected: tool.strokeSelection(in: session))
                spotCanvas(frame, spots: spots, selected: selected)
                brushCanvas(frame)
                Color.clear
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        if case .active(let at) = phase { hover = at } else { hover = nil }
                    }
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { value in dragged(value, in: frame) }
                        .onEnded { value in released(value, in: frame) })
                    .contextMenu { deleteMenu(frame) }
                    .accessibilityLabel(EditWords.healCanvasHelp)
            }
            topBar(state: state)
            bottomBar(ready: ready && !tool.removingAll, selected: selected, count: spots.count)
        }
        // An undo or redo that changed the spots drops a selection that would now sit on another spot.
        .onChange(of: spots) { tool.reconcile(in: session) }
        // The overlay can be replaced mid-drag (the picture swaps), and then no mouse-up arrives: end the drag where it is.
        .onDisappear {
            grabbed = false
            tool.focusLost()
        }
    }

    private func frame(_ picture: CGSize, _ imageRect: CGRect) -> HealFrame? {
        let framing = session.framing(source: picture)
        return cropped ? HealFrame(framing: framing, cropped: picture, in: imageRect) : HealFrame(framing: framing, picture: picture, in: imageRect)
    }

    /// The line for the cap or the last refusal (always its place, empty when there is nothing to say).
    private func topBar(state: HealToolState) -> some View {
        let line = state.message ?? tool.message(for: session)
        return VStack {
            HStack(alignment: .top, spacing: 8) {
                Text(line ?? " ").font(.system(size: 11)).foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.black.opacity(line == nil ? 0 : 0.55), in: RoundedRectangle(cornerRadius: 6))
                    .lineLimit(2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(line == nil)
                Spacer(minLength: 0)
                NeuralStatusStrip(session: session, tool: tool)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
    }

    /// The right-click menu: Delete for the spot or neural stroke under the pointer (nothing elsewhere), the Delete key's path.
    @ViewBuilder
    private func deleteMenu(_ frame: HealFrame) -> some View {
        if let at = hover, let target = tool.target(at: at, frame: frame, in: session) {
            Button(EditWords.healDelete) { Task { await tool.delete(target, in: session) } }
        }
    }

    /// The brush, mode, size, feather, opacity, Next source and Remove All Healing: always here, dimmed when they do not apply (never removed).
    private func bottomBar(ready: Bool, selected: Int?, count: Int) -> some View {
        GlassBar(spacing: 10) {
            brushControls(ready: ready)
            // No segment is lit for a Fill spot (not offered here); picking one turns it into that mode.
                Picker(EditWords.healMode, selection: Binding<HealMode?>(get: { tool.shownMode }, set: { mode in
                    if let mode { tool.setMode(mode, in: session) }
                })) {
                    ForEach(HealMode.allCases, id: \.self) { mode in Text(mode.words).tag(Optional(mode)) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 170)
                .disabled(!ready)
                .accessibilityLabel(EditWords.healMode)
                .hoverMessage(EditWords.healModeHelp)
                slider(EditWords.healSize, EditWords.healSizeHelp, ready: ready, range: HealToolModel.sizeRange,
                       scale: HealToolModel.sizeScale, shown: HealToolModel.sizeText(tool.size),
                       value: Binding(get: { tool.size }, set: { tool.setSize($0, in: session) }))
                slider(EditWords.healFeather, EditWords.healFeatherHelp, ready: ready, range: 0...100,
                       value: Binding(get: { tool.feather }, set: { tool.setFeather($0, in: session) }))
                slider(EditWords.healOpacity, EditWords.healOpacityHelp, ready: ready, range: 0...100,
                       value: Binding(get: { tool.opacity }, set: { tool.setOpacity($0, in: session) }))
                Button(EditWords.healNextSource) { Task { _ = await tool.nextSource(in: session) } }
                    .buttonStyle(.glass)
                    .disabled(!ready || selected == nil)
                    .accessibilityLabel(EditWords.healNextSource)
                    .hoverMessage(EditWords.healNextSourceHelp)
            removeAllButton(enabled: ready && (count > 0 || !session.neuralStrokes.isEmpty) && !tool.removingAll)
        }
    }

    /// Quiet, never the accent colour (HealRemoveAllLook): light text and a faint fill when it can be pressed.
    private func removeAllButton(enabled: Bool) -> some View {
        let look = HealRemoveAllLook.of(enabled: enabled)
        return Button(action: removeAll) {
            Text(EditWords.healRemoveAll).font(.system(size: 12)).lineLimit(1).fixedSize()
                .foregroundStyle(.white.opacity(look.textOpacity))
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(.white.opacity(look.fillOpacity), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(EditWords.healRemoveAll)
        .hoverMessage(EditWords.healRemoveAllHelp)
    }

    /// The engine for the next brushed stroke (a drag over empty picture; Q3, 2026-12-10: no separate Brush switch).
    private func brushControls(ready: Bool) -> some View {
        HStack(spacing: 6) {
            Picker(EditWords.brushEngine, selection: Binding(get: { tool.brushEngine }, set: { tool.setBrushEngine($0) })) {
                Text(EditWords.brushClassic).tag(BrushEngine.classic)
                Text(EditWords.brushNeural).tag(BrushEngine.neural)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 120)
            .disabled(!ready)
            .accessibilityLabel(EditWords.brushEngine)
            .hoverMessage(EditWords.brushEngineHelp)
        }
    }

    private func slider(_ title: String, _ help: String, ready: Bool, range: ClosedRange<Double>, scale: SliderScale = .linear,
                        shown: String? = nil, value: Binding<Double>) -> some View {
        HStack(spacing: 4) {
            Text(title).font(.system(size: 11)).foregroundStyle(.white.opacity(0.85))
            BasicTrackSlider(label: title, range: range, scale: scale, value: value,
                             began: { tool.beginAdjust(in: session) }, ended: { tool.endAdjust() })
            // THUMB1: the wider handle insets the track; 96 keeps about the old track length.
            .frame(width: 96)
            .disabled(!ready)
            .accessibilityLabel(title)
            .hoverMessage(help)
            if let shown {
                // A fixed width, so the bar never moves as the number changes (UI-STABILITY).
                Text(shown).font(.system(size: 11).monospacedDigit()).foregroundStyle(.white.opacity(0.85))
                    .frame(width: 40, alignment: .trailing)
                    .opacity(ready ? 1 : 0.4)
                    .accessibilityHidden(true)
            }
        }
    }

    private func removeAll() {
        Task {
            let message = EditWords.healRemoveAllWithStrokes(session.neuralWriteRefusal == nil ? session.neuralStrokes.count : 0)
            guard await EditPrompt.ask(EditWords.healRemoveAllTitle, message, EditWords.healRemoveAllButton) else { return }
            _ = await tool.removeAll(in: session)
        }
    }

    private func dragged(_ value: DragGesture.Value, in frame: HealFrame) {
        if !grabbed {
            grabbed = true
            tool.pointerDown(at: value.startLocation, frame: frame, in: session)
        }
        tool.pointerMoved(to: value.location, frame: frame, in: session)
    }

    private func released(_ value: DragGesture.Value, in frame: HealFrame) {
        grabbed = false
        tool.pointerMoved(to: value.location, frame: frame, in: session)
        tool.pointerUp(frame: frame, in: session)
    }

    /// A stroke's polyline in white over black, as wide as the brush; a single point draws nothing here (its circle does).
    private func strokePath(_ points: [CGPoint], in frame: HealFrame) -> Path {
        var path = Path()
        for (i, point) in points.enumerated() {
            let at = frame.screen(fromSpot: point)
            if i == 0 { path.move(to: at) } else { path.addLine(to: at) }
        }
        return path
    }

    /// The stroke being painted and the brush-size ring at the pointer.
    private func brushCanvas(_ frame: HealFrame) -> some View {
        let live = tool.stroke?.points ?? []
        let ring = frame.ring(size: tool.size, feather: tool.feather)
        let r = ring.outer
        let at = hover
        let landing = tool.landing.values.map { (points: $0.points, radius: frame.ring(size: $0.size, feather: 0).outer) }
        return Canvas { context, _ in
            // HEAL-UX-f: a stroke let go of stays, tinted as LB2's brushes paint, until its fill lands.
            for stroke in landing {
                var path = strokePath(stroke.points, in: frame)
                if stroke.points.count == 1 { let p = frame.screen(fromSpot: stroke.points[0]); path.addLine(to: p) }
                context.stroke(path, with: .color(Color(red: 0.95, green: 0.8, blue: 0.3).opacity(0.4)),
                               style: StrokeStyle(lineWidth: 2 * stroke.radius, lineCap: .round, lineJoin: .round))
            }
            if live.count > 1 {
                let path = strokePath(live, in: frame)
                let style = StrokeStyle(lineWidth: 2 * r, lineCap: .round, lineJoin: .round)
                context.stroke(path, with: .color(.white.opacity(0.25)), style: style)
                context.stroke(path, with: .color(.yellow), lineWidth: 1.5)
            }
            // HEAL-UX-a: the next spot's size and its feather's inner edge, in click mode too (as LB2's brush ring).
            if let at {
                for (radius, opacity) in [(r, 1.0), (ring.inner, 0.5)] {
                    let box = CGRect(x: at.x - radius, y: at.y - radius, width: 2 * radius, height: 2 * radius)
                    context.stroke(Path(ellipseIn: box), with: .color(.black.opacity(0.6 * opacity)), lineWidth: 2.5)
                    context.stroke(Path(ellipseIn: box), with: .color(.white.opacity(opacity)), lineWidth: 1)
                }
            }
        }
        .allowsHitTesting(false)
    }

    /// The neural strokes' paths, thin, so one can be clicked to select it; the selected one in yellow.
    private func neuralCanvas(_ frame: HealFrame, selected: String?) -> some View {
        let strokes = session.neuralStrokes
        return Canvas { context, _ in
            for stroke in strokes {
                let points = stroke.points.compactMap { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil }
                guard points.count > 1 else { continue }
                let on = stroke.id == selected
                let path = strokePath(points, in: frame)
                context.stroke(path, with: .color(.black.opacity(0.5)), lineWidth: on ? 3 : 2)
                context.stroke(path, with: .color(on ? .yellow : .white.opacity(0.6)), style: StrokeStyle(lineWidth: on ? 1.5 : 1, dash: on ? [] : [4, 3]))
            }
        }
        .allowsHitTesting(false)
    }

    private func spotCanvas(_ frame: HealFrame, spots: [HealSpot?], selected: Int?) -> some View {
        Canvas { context, _ in
            for (index, spot) in spots.enumerated() {
                guard let spot, let centre = spot.centre else { continue }
                let on = index == selected
                let at = frame.screen(fromSpot: centre)
                if spot.points.count > 1 {
                    let path = strokePath(spot.points, in: frame)
                    context.stroke(path, with: .color(.black.opacity(0.6)), lineWidth: on ? 3 : 2)
                    context.stroke(path, with: .color(on ? .yellow : .white.opacity(0.9)), lineWidth: on ? 1.5 : 1)
                }
                let r = max(frame.radius(of: spot.size), 3)
                context.stroke(Path(ellipseIn: CGRect(x: at.x - r, y: at.y - r, width: 2 * r, height: 2 * r)),
                               with: .color(.black.opacity(0.6)), lineWidth: on ? 3 : 2)
                context.stroke(Path(ellipseIn: CGRect(x: at.x - r, y: at.y - r, width: 2 * r, height: 2 * r)),
                               with: .color(on ? .yellow : .white.opacity(0.9)), lineWidth: on ? 1.5 : 1)
                guard on else { continue }
                let inner = r * (1 - 0.8 * spot.feather / 100)
                context.stroke(Path(ellipseIn: CGRect(x: at.x - inner, y: at.y - inner, width: 2 * inner, height: 2 * inner)),
                               with: .color(.white.opacity(0.5)), style: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                guard let source = spot.source else { continue }
                let from = frame.screen(fromSpot: source)
                var line = Path()
                line.move(to: at)
                line.addLine(to: from)
                context.stroke(line, with: .color(.black.opacity(0.6)), lineWidth: 2)
                context.stroke(line, with: .color(.white.opacity(0.8)), lineWidth: 0.75)
                let box = CGRect(x: from.x - r, y: from.y - r, width: 2 * r, height: 2 * r)
                context.stroke(Path(ellipseIn: box), with: .color(.black.opacity(0.6)), style: StrokeStyle(lineWidth: 2.5, dash: [5, 4]))
                context.stroke(Path(ellipseIn: box), with: .color(.cyan), style: StrokeStyle(lineWidth: 1.25, dash: [5, 4]))
            }
        }
        .allowsHitTesting(false)
    }
}
