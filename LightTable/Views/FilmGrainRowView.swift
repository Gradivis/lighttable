//
//  FilmGrainRowView.swift
//  LightTable
//
//  GRAIN1 G1d: the Film Grain row, drawn in Detail above Classic Grain. Amount, Size, Roughness, Colour and Tone
//  sliders and an ISO picker, always in the same places; every change goes through EditSession.setGrain (saved, undo).
//

import LightTableKit
import SwiftUI

struct FilmGrainRowView: View {
    let session: EditSession

    private var grain: GrainSettings? { session.grain }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(FilmGrainWords.title)
                    .font(.system(size: 11, weight: (grain?.amount ?? 0) > 0 ? .semibold : .regular))
                    .foregroundStyle((grain?.amount ?? 0) > 0 ? Color.white : Color.white.opacity(0.7))
                Spacer(minLength: 0)
                Picker(FilmGrainWords.iso, selection: Binding(get: { grain?.iso ?? 400 }, set: { iso in
                    session.setGrain(FilmGrainControls.setISO(iso, in: grain))
                    session.endGesture()
                })) {
                    ForEach(GrainSettings.isoLevels, id: \.self) { Text(FilmGrainWords.isoName($0)).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .fixedSize()
                .disabled(grain == nil || session.grainLocked)
                .hoverMessage(FilmGrainWords.isoHelp)
            }
            .hoverMessage(FilmGrainWords.help)
            ForEach(FilmGrainControls.all, id: \.id) { control in
                let on = control.id == FilmGrainControls.amount.id || grain != nil
                HStack(spacing: 6) {
                    Text(control.label)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(on ? 0.7 : 0.4))
                    Spacer(minLength: 0)
                    Text("\(Int(FilmGrainControls.value(control.id, of: grain)))")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                }
                let value = FilmGrainControls.value(control.id, of: grain)
                BasicTrackSlider(control: control, value: value, changed: value != control.defaultValue,
                                 set: { next, _ in session.setGrain(FilmGrainControls.set(control.id, to: next, in: session.grain)) },
                                 endDrag: { session.endGesture() })
                    .opacity(on ? 1 : 0.4)
                    .disabled(!on || session.grainLocked)
            }
        }
        .padding(.vertical, 4)
    }
}
