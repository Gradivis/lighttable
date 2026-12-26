//
//  NeuralStatusStrip.swift
//  LightTable
//
//  Neural brush, slice 3e: the first neural stroke whose fill is not current, with a badge saying why and a Redo fill
//  button. The redo only runs when the button is pressed; it is disabled, with the reason, when the stroke's model is
//  not installed. Shows nothing when every stroke is current, or the brush is off and the photo has no neural strokes.
//

import LightTableKit
import SwiftUI

struct NeuralStatusStrip: View {
    let session: EditSession
    let tool: HealToolModel

    var body: some View {
        if let attention = tool.neuralAttention(in: session), let line = attention.status.words(for: attention.stroke) {
            HStack(spacing: 6) {
                Text(line).font(.system(size: 11)).foregroundStyle(.white.opacity(0.85)).lineLimit(2)
                redoButton(attention.stroke, status: attention.status)
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .toolPanel()
        }
    }

    private func redoButton(_ stroke: NeuralStroke, status: NeuralStrokeStatus) -> some View {
        Button(EditWords.neuralRedo) { Task { _ = await tool.redoNeuralFill(strokeID: stroke.id, in: session) } }
            .buttonStyle(.tool)
            .disabled(!status.canRedo || tool.isFilling)
            .accessibilityLabel(EditWords.neuralRedo)
            .hoverMessage(status.canRedo ? EditWords.neuralRedoHelp : EditWords.neuralModelNotInstalled(id: stroke.model.id, version: stroke.model.version))
    }
}
