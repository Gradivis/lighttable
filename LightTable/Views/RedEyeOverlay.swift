//
//  RedEyeOverlay.swift
//  LightTable
//
//  RE1: the Red Eye tool drawn over the loupe's crop-off picture, as HealOverlay is (HealFrame holds the maths,
//  RedEyeToolModel the pointer and the commands). Each eye is its ellipse; the selected one in yellow. Every control is
//  always there, dimmed when it does not apply, so nothing moves (docs/UI-STABILITY.md). Wording is PLACEHOLDER (EditWords).
//

import LightTableKit
import SwiftUI

struct RedEyeOverlay: View {
    let session: EditSession
    let tool: RedEyeToolModel
    /// The crop-off picture's size and where it is drawn in this view; nil until that picture is on screen.
    let picture: CGSize?
    let imageRect: CGRect?

    @State private var pressed = false
    @State private var hover: CGPoint?

    var body: some View {
        let ready = HealToolState.of(session) == .ready
        let eyes = session.redEyes
        let selected = tool.selection(in: session)
        ZStack {
            if ready, let document = session.document, let picture, let imageRect,
               let frame = HealFrame(document: document, picture: picture, in: imageRect) {
                eyeCanvas(frame, eyes: eyes, selected: selected)
                Color.clear
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        if case .active(let at) = phase { hover = at } else { hover = nil }
                    }
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { value in
                            if !pressed {
                                pressed = true
                                tool.pointerDown(at: value.startLocation, frame: frame, in: session)
                            }
                            tool.pointerMoved(to: value.location, frame: frame)
                        }
                        .onEnded { value in
                            pressed = false
                            tool.pointerMoved(to: value.location, frame: frame)
                            tool.pointerUp(in: session)
                        })
                    .contextMenu {
                        if let at = hover, let index = frame.hit(redEyes: eyes, at: at) {
                            Button(EditWords.redEyeDelete) { Task { await tool.delete(index, in: session) } }
                        }
                    }
                    .accessibilityLabel(EditWords.redEyeCanvasHelp)
            }
            topLine(ready ? tool.message(for: session) : EditWords.redEyeUnavailable)
            bottomBar(ready: ready, selected: selected)
        }
        .onChange(of: eyes) { tool.reconcile(in: session) }
        .onDisappear {
            pressed = false
            tool.focusLost()
        }
    }

    private func topLine(_ line: String?) -> some View {
        VStack {
            HStack {
                Text(line ?? " ").font(.system(size: 11)).foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.black.opacity(line == nil ? 0 : 0.55), in: RoundedRectangle(cornerRadius: 6))
                    .lineLimit(2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(line == nil)
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
    }

    private func bottomBar(ready: Bool, selected: Int?) -> some View {
        GlassBar(spacing: 10) {
            slider(EditWords.redEyePupilSize, EditWords.redEyePupilSizeHelp, ready: ready,
                   value: Binding(get: { tool.pupilSize }, set: { tool.setPupilSize($0) }))
            slider(EditWords.redEyeDarken, EditWords.redEyeDarkenHelp, ready: ready,
                   value: Binding(get: { tool.darken }, set: { tool.setDarken($0) }))
            Button(EditWords.redEyeDelete) { Task { await tool.deleteSelected(in: session) } }
                .buttonStyle(.glass)
                .disabled(!ready || selected == nil)
                .accessibilityLabel(EditWords.redEyeDelete)
                .hoverMessage(EditWords.redEyeDeleteHelp)
        }
    }

    private func slider(_ title: String, _ help: String, ready: Bool, value: Binding<Double>) -> some View {
        HStack(spacing: 4) {
            Text(title).font(.system(size: 11)).foregroundStyle(.white.opacity(0.85))
            BasicTrackSlider(label: title, range: 0...100, value: value,
                             ended: { Task { await tool.applyToSelected(in: session) } })
            .frame(width: 112)
            .disabled(!ready)
            .accessibilityLabel(title)
            .hoverMessage(help)
        }
    }

    private func eyeCanvas(_ frame: HealFrame, eyes: [RedEyeCorrection?], selected: Int?) -> some View {
        let draft = tool.draft
        return Canvas { context, _ in
            func ellipse(_ centre: CGPoint, _ rx: Double, _ ry: Double, on: Bool) {
                let at = frame.screen(fromSpot: centre)
                let (a, b) = (max(frame.radius(of: rx), 3), max(frame.radius(of: ry), 3))
                let box = Path(ellipseIn: CGRect(x: at.x - a, y: at.y - b, width: 2 * a, height: 2 * b))
                context.stroke(box, with: .color(.black.opacity(0.6)), lineWidth: on ? 3 : 2)
                context.stroke(box, with: .color(on ? .yellow : .white.opacity(0.9)), lineWidth: on ? 1.5 : 1)
            }
            for (index, eye) in eyes.enumerated() {
                guard let eye else { continue }
                ellipse(eye.centre, eye.rx, eye.ry, on: index == selected)
            }
            if let draft, draft.moved { ellipse(draft.centre, draft.radius, draft.radius, on: true) }
        }
        .allowsHitTesting(false)
    }
}
