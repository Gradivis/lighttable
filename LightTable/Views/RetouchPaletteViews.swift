//
//  RetouchPaletteViews.swift
//  LightTable
//
//  RET-b: the Retouch palette row over the top of the picture while Retouch is open.
//  Every slot is a fixed width with its word and its icon; the placeholders are there, disabled, so a later tool takes
//  one without the row moving (docs/UI-STABILITY.md). Narrower than the row, it scrolls. The logic is in RetouchPalette.swift.
//

import SwiftUI

struct RetouchPaletteRow: View {
    let palette: RetouchPalette
    let tools: RetouchTools

    static let slotWidth: CGFloat = 72
    static let rowHeight: CGFloat = 44

    var body: some View {
        let active = RetouchPalette.active(in: tools)
        VStack {
            ViewThatFits(in: .horizontal) {
                row(active)
                ScrollView(.horizontal, showsIndicators: false) { row(active) }
            }
            .frame(height: Self.rowHeight)
            .padding(.horizontal, 6)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: ChromeStyle.corner, style: .continuous))
            .modifier(GlitchHighlight(active: true, cornerRadius: ChromeStyle.corner,
                                      lineWidth: ChromeStyle.glassEdgeLineWidth, nudge: ChromeStyle.glassEdgeNudge))
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.top, Self.topInset)
        .padding(.horizontal, 8)
    }

    /// Below the heal tool's top line (its cap or refusal on the left, the neural status on the right: two lines of 11 pt
    /// with 5 pt padding, 8 pt in, about 45 pt), so the palette never covers either; the picture's middle stays free.
    static let topInset: CGFloat = 52

    private func row(_ active: RetouchTool?) -> some View {
        HStack(spacing: 2) {
            ForEach(Array(RetouchPalette.slots.enumerated()), id: \.offset) { _, slot in
                button(slot, lit: slot.tool != nil && slot.tool == active)
            }
        }
    }

    private func button(_ slot: RetouchSlot, lit: Bool) -> some View {
        Button { palette.select(slot, in: tools) } label: {
            VStack(spacing: 2) {
                Image(systemName: slot.tool?.symbol ?? "plus").font(.system(size: 14))
                Text(slot.tool?.word ?? " ").font(.system(size: 10, weight: lit ? .semibold : .regular)).lineLimit(1)
            }
            .foregroundStyle(.white.opacity(slot.isEnabled ? (lit ? 1 : 0.75) : 0.3))
            .frame(width: Self.slotWidth, height: Self.rowHeight - 6)
            .background(.white.opacity(lit ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!slot.isEnabled)
        .focusable(false)
        .accessibilityLabel(slot.tool?.word ?? RetouchWords.placeholderHelp)
        .accessibilityHint(slot.tool?.help ?? "")
        .accessibilityAddTraits(lit ? .isSelected : [])
        .hoverMessage(slot.tool?.help ?? RetouchWords.placeholderHelp)
    }
}
