//
//  DodgeBurnBrushViews.swift
//  LightTable
//
//  DB-c, moved by RET-b: the Dodge and Burn brush
//  bar at the foot of the picture (the heal bar's glass slot) while Retouch has Dodge or Burn chosen, and the brush over
//  the loupe's crop-off picture, drawn by the same overlay as Lens Blur's brushes. Which of the two is chosen is the
//  palette row's; every control here is always there, dimmed when it does not apply (docs/UI-STABILITY.md). The logic
//  is in DodgeBurnBrush.swift.
//

import SwiftUI

extension DodgeBurnBrushTool: PaintBrushTool {
    var strokeTint: Color { mode == .burn ? Color(red: 0.3, green: 0.45, blue: 0.95) : Color(red: 1, green: 0.85, blue: 0.4) }
    var strokeHelp: String { mode?.help ?? "" }
}

struct DodgeBurnBar: View {
    let session: EditSession
    let tool: DodgeBurnBrushTool

    var body: some View {
        let ready = session.document != nil
        GlassBar(spacing: 10) {
            slider(DodgeBurnWords.size, range: DodgeBurnBrush.sizeRange, scale: DodgeBurnBrush.sizeScale, shown: BrushSize.text(tool.size),
                   value: Binding(get: { tool.size }, set: { tool.size = $0 }))
            slider(DodgeBurnWords.feather, range: 0...100, value: Binding(get: { tool.feather }, set: { tool.feather = $0 }))
            slider(DodgeBurnWords.flow, range: 1...100, value: Binding(get: { tool.flow }, set: { tool.flow = $0 }))
            slider(DodgeBurnWords.strength, range: DodgeBurnBrush.strengthRange, shown: DodgeBurnWords.stops(tool.strength),
                   value: Binding(get: { tool.strength }, set: { tool.strength = $0 }))
                .hoverMessage(DodgeBurnWords.strengthHelp)
            Button(DodgeBurnWords.reset) { Task { _ = try? await session.resetDodgeBurn() } }
                .buttonStyle(.glass)
                .disabled(!ready || !DodgeBurnBrush.hasMasks(session.document))
                .focusable(false)
                .hoverMessage(DodgeBurnWords.resetHelp)
            // A fixed size, so a notice coming or going never moves the bar (UI-STABILITY).
            VStack(alignment: .leading, spacing: 0) {
                Text(DodgeBurnWords.noBuildUp).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Text(tool.notice ?? " ").lineLimit(1)
            }
            .font(.system(size: 10))
            .foregroundStyle(.white.opacity(0.55))
            .frame(width: Self.noteWidth, height: Self.noteHeight, alignment: .topLeading)
        }
        // No onDisappear close: another photo, the panel going or the edits going (a version switch, a reopen) already
        // put the brush down in the loupe (closeTools on key and showsEdits).
    }

    /// Four lines of the note's 10 pt text: up to three for the note (`DodgeBurnWords.noBuildUpLimit`), one for the last refusal.
    static let noteWidth: CGFloat = 300
    static let noteHeight: CGFloat = 54

    private func slider(_ title: String, range: ClosedRange<Double>, scale: SliderScale = .linear, shown: String? = nil,
                        value: Binding<Double>) -> some View {
        HStack(spacing: 4) {
            Text(title).font(.system(size: 11)).foregroundStyle(.white.opacity(tool.isPainting ? 0.85 : 0.5))
            BasicTrackSlider(label: title, range: range, scale: scale, value: value)
                .frame(width: 96)
                .disabled(!tool.isPainting)
                .accessibilityLabel(title)
            if let shown {
                Text(shown).font(.system(size: 11).monospacedDigit()).foregroundStyle(.white.opacity(0.85))
                    .frame(width: 52, alignment: .trailing)
                    .opacity(tool.isPainting ? 1 : 0.4)
                    .accessibilityHidden(true)
            }
        }
    }
}
