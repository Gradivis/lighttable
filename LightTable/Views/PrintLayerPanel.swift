//
//  PrintLayerPanel.swift
//  LightTable
//
//  SP2: while Soft Proof is on, this small panel lies over the foot of the loupe's picture (drawn over it, so nothing
//  moves) and edits the photo's print layer. A slider moves the proof live and is saved to picks.json when let go;
//  nothing here reaches the edit session, its undo or the sidecar.
//

import LightTableKit
import SwiftUI

struct PrintLayerPanel: View {
    enum Content {
        case controls([Control])
        /// Why there is nothing to adjust here (the words to show).
        case note(String)
    }

    let content: Content
    let layer: PrintLayer
    /// A slider moved (the proof follows); `commit` saves the layer as it then is, when the slider is let go.
    let change: (PrintLayer) -> Void
    let commit: () -> Void
    let reset: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(PrintLayerWords.title).font(.system(size: 11, weight: .bold))
                    .hoverMessage(PrintLayerWords.help)
                Spacer(minLength: 8)
                if case .controls = content {
                    Button(PrintLayerWords.reset) { reset() }
                        .buttonStyle(.borderless)
                        .disabled(layer.isEmpty)
                        .hoverMessage(PrintLayerWords.resetHelp)
                }
            }
            switch content {
            case let .note(words):
                Text(words).font(.system(size: 11)).foregroundStyle(.white.opacity(0.75)).fixedSize(horizontal: false, vertical: true)
            case let .controls(controls):
                ForEach(controls, id: \.id) { row($0) }
            }
        }
        .controlSize(.small)
        .font(.system(size: 11))
        .foregroundStyle(.white)
        .focusable(false)
        .padding(10)
        .frame(width: 260)
        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: ChromeStyle.corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: ChromeStyle.corner, style: .continuous).strokeBorder(Theme.accent, lineWidth: 1))
        .padding(12)
    }

    private func row(_ control: Control) -> some View {
        let reach = PrintLayer.reach(control)
        let value = Binding<Double>(get: { layer.offset(control.id) }, set: { change(with(control.id, $0)) })
        return HStack(spacing: 6) {
            Text(PrintLayerWords.name(control.id)).frame(width: 70, alignment: .leading)
            BasicTrackSlider(label: PrintLayerWords.name(control.id), range: -reach...reach, step: control.step, value: value,
                             ended: { commit() })
            Text(signed(layer.offset(control.id), decimals: control.decimals))
                .monospacedDigit().frame(width: 42, alignment: .trailing)
        }
        .accessibilityLabel("\(PrintLayerWords.title): \(PrintLayerWords.name(control.id))")
    }

    private func with(_ id: String, _ value: Double) -> PrintLayer {
        var next = layer
        next.offsets[id] = value == 0 ? nil : value
        return next
    }

    private func signed(_ value: Double, decimals: Int) -> String {
        let text = String(format: "%.\(decimals)f", value)
        return value > 0 ? "+\(text)" : text
    }
}
