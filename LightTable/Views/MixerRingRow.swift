//
//  MixerRingRow.swift
//  LightTable
//
//  The Colour Mixer's row of eight thin colour rings; the selected one is bigger, filled and outlined in white, and a
//  small dot marks a colour that has edits. The selection is the caller's state, never part of the photo's edits.
//

import SwiftUI

struct MixerRingRow: View {
    @Binding var selected: String
    let hasEdits: (String) -> Bool

    private let ring: CGFloat = 20
    private let selectedRing: CGFloat = 26

    var body: some View {
        HStack(spacing: 0) {
            ForEach(MixerColourPicker.colours, id: \.self) { colour in
                button(colour)
            }
        }
        .frame(height: selectedRing + 8)
    }

    private func tint(_ colour: String) -> Color {
        Color(hue: (BasicSliderStyle.hueDegrees(colour: colour) ?? 0) / 360, saturation: 0.85, brightness: 0.95)
    }

    private func button(_ colour: String) -> some View {
        let isSelected = colour == selected
        let size = isSelected ? selectedRing : ring
        return Button { selected = colour } label: {
            ZStack {
                Circle().stroke(tint(colour), lineWidth: 2).frame(width: size, height: size)
                if isSelected {
                    Circle().fill(tint(colour)).frame(width: size - 6, height: size - 6)
                    Circle().stroke(Color.white, lineWidth: 1.5).frame(width: size + 3, height: size + 3)
                }
                if hasEdits(colour) {
                    Circle().fill(Color.white).frame(width: 5, height: 5).offset(x: size / 2 - 1, y: -(size / 2 - 1))
                }
            }
            .frame(maxWidth: .infinity, minHeight: selectedRing + 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityLabel(colour.capitalized)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
