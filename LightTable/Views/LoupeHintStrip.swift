//
//  LoupeHintStrip.swift
//  LightTable
//
//  The always-visible key hints at the bottom of the originals loupe: each key in a small keycap, its words after it,
//  a thin divider between hints. One line, never wraps; what does not fit is cut at the end, so nothing moves.
//

import SwiftUI

struct LoupeHintStrip: View {
    let hints: [OriginalLoupeModel.Hint]

    var body: some View {
        HStack(spacing: 10) {
            ForEach(Array(hints.enumerated()), id: \.offset) { index, hint in
                if index > 0 { divider }
                LoupeHintView(hint: hint)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hints.map { "\($0.key) \($0.words)" }.joined(separator: ", "))
    }

    private var divider: some View {
        Rectangle().fill(Color.white.opacity(0.18)).frame(width: 1, height: 14)
    }
}

private struct LoupeHintView: View {
    let hint: OriginalLoupeModel.Hint

    var body: some View {
        HStack(spacing: 5) {
            Text(hint.key)
                .font(Theme.TypeScale.small.weight(.medium))
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 5)
                .frame(minWidth: 18, minHeight: 18)
                .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5))
            Text(hint.words)
                .font(Theme.TypeScale.small)
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
        }
    }
}
