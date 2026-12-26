//
//  SuperDenoiseRowView.swift
//  LightTable
//
//  Slice RF2: the Super Denoise row. A switch, an Amount slider, and while the first denoise of a photo runs, a bar
//  with its phase and a Cancel button. The model (SuperDenoiseRow) runs the job; this only draws it and passes the
//  photo and its setting along.
//  DN2: named Neural Denoise, a switch, drawn in Basic's Denoise group above Classic Denoise; a spinner reading "Generating preview…",
//  then "Shown in preview"; and the note when ticking it turned Classic Denoise off, or the other way round.
//  ND-XT: a failure is one short line (SuperDenoiseFailureWords); hovering it names the log that keeps the full error.
//

import LightTableKit
import SwiftUI

struct SuperDenoiseRowView: View {
    let row: SuperDenoiseRow
    let session: EditSession
    let original: URL?

    private static let amountControl = Control(id: "lt.superDenoise.amount", label: "Amount", section: "detail", min: 0, max: 100,
                                               defaultValue: Double(SuperDenoiseSettings.defaultAmount), step: 1, decimals: 0, track: "plain")

    private struct Follow: Equatable {
        var original: URL?
        var on: Bool
    }

    private var settings: SuperDenoiseSettings { session.superDenoise }
    private var isStack: Bool { original.map(StackRecord.isStack) ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Toggle(isOn: Binding(get: { settings.on }, set: { on in
                    var changed = settings
                    changed.on = on
                    session.setNeuralDenoise(changed)
                })) {
                    Text(DenoiseWords.neural)
                        .font(.system(size: 11, weight: settings.on ? .semibold : .regular))
                        .foregroundStyle(settings.on ? Color.white : Color.white.opacity(0.7))
                }
                .panelSwitch()
                .disabled(session.superDenoiseLocked || (isStack && !settings.on))
                Spacer(minLength: 0)
            }
            .hoverMessage(isStack ? StackWords.classicOnly : DenoiseWords.neuralHelp)
            // LL-e: a stack has no sensor pattern for RawForge, so it is offered Classic Denoise only.
            if isStack {
                Text(StackWords.classicOnly)
                    .font(.system(size: ChromeStyle.subheadingSize))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                Text("Amount")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(settings.on ? 0.7 : 0.4))
                Spacer(minLength: 0)
                Text("\(settings.amount)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
            }
            BasicTrackSlider(control: Self.amountControl, value: Double(settings.amount),
                             changed: settings.amount != SuperDenoiseSettings.defaultAmount,
                             set: { value, _ in
                                 var changed = settings
                                 changed.amount = Int(value.rounded())
                                 session.setNeuralDenoise(changed)
                             }, endDrag: { session.endGesture() })
                .opacity(settings.on ? 1 : 0.4)
                .disabled(!settings.on || session.superDenoiseLocked)
            status
            if let note = session.denoiseNote {
                Text(note)
                    .font(.system(size: ChromeStyle.subheadingSize))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
        .task(id: Follow(original: original, on: settings.on)) { await row.show(original, on: settings.on) }
    }

    @ViewBuilder
    private var status: some View {
        let state = row.photo == original ? row.state : .idle
        if state.isRunning {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 14, height: 14)
                Text(state.text ?? "")
                    .font(.system(size: ChromeStyle.subheadingSize))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("Cancel") { row.cancel() }
                    .buttonStyle(.borderless)
                    .font(.system(size: ChromeStyle.subheadingSize))
            }
        } else if state == .ready, settings.blends {
            Text(DenoiseWords.shown)
                .font(.system(size: ChromeStyle.subheadingSize))
                .foregroundStyle(.secondary)
        } else if case .failed = state, let text = state.text {
            Text(text)
                .font(.system(size: ChromeStyle.subheadingSize))
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .hoverMessage(SuperDenoiseFailureWords.logHelp(SuperDenoiseRow.sharedRunner.log))
        }
    }
}
