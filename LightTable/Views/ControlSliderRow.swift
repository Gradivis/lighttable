//
//  ControlSliderRow.swift
//  LightTable
//
//  S3a step 4: one develop control in the editing panel: its label, a slider (one undo step per drag), and its number,
//  which becomes a field only once clicked so the loupe keeps its keys. Double-click the label or the slider to go back
//  to the photo's own value. SL1: every row uses BasicTrackSlider. Fixed height, so nothing below it moves.
//

import AppKit
import LightTableKit
import SwiftUI

struct ControlSliderRow: View {
    let control: Control
    let value: Double
    /// The control differs from the photo's own value.
    let changed: Bool
    /// The control whose number is being typed, if any (one at a time, owned by the loupe for its keys).
    @Binding var typing: String?
    let set: (Double, _ dragging: Bool) -> Void
    let endDrag: () -> Void
    let reset: () -> Void
    var resetHelp: String?
    /// What `typing` holds while this row's number is typed; the control's id unless the same control has a second row.
    var typingID: String?
    @State private var text = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                labelView
                number.frame(width: 64, height: 18)
            }
            sliderOrBasicTrack
            .focusable(false)
        }
        .frame(height: EditPanel.presetAmountRowHeight)
        .padding(.top, BasicSliderStyle.rulesAboveRow(control.id) ? 2 * ChromeStyle.rowRuleSpace + ChromeStyle.dividerWidth : 0)
        .overlay(alignment: .top) {
            if BasicSliderStyle.rulesAboveRow(control.id) { FaintRule().padding(.top, ChromeStyle.rowRuleSpace) }
        }
    }

    /// Double-click resets. The panel's title row says so once; only a row with its own help (the preset rows) hovers one.
    @ViewBuilder
    private var labelView: some View {
        let label = Text(control.label)
            .font(.system(size: 11, weight: changed ? .semibold : .regular))
            .foregroundStyle(changed ? Color.white : Color.white.opacity(0.7))
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(count: 2, perform: reset)
        if let resetHelp { label.hoverMessage(resetHelp) } else { label }
    }

    /// SL1: every row has Basic's track and oblong handle; a control with no coloured track gets
    /// the plain one. The log scale, centre mark and accessibility are the slider's own.
    private var sliderOrBasicTrack: some View {
        BasicTrackSlider(control: control, value: value, changed: changed, set: set, endDrag: endDrag)
            .simultaneousGesture(TapGesture(count: 2).onEnded(reset))
    }

    private var typingKey: String { typingID ?? control.id }

    @ViewBuilder
    private var number: some View {
        if typing == typingKey {
            TextField("", text: $text)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11).monospacedDigit())
                .multilineTextAlignment(.trailing)
                .focused($fieldFocused)
                .onAppear {
                    text = control.text(value)
                    // A turn later: focus asked for in the same pass the field appears in is not always taken.
                    DispatchQueue.main.async { fieldFocused = true }
                }
                .onSubmit(commit)
                .onExitCommand { typing = nil }
                .onChange(of: fieldFocused) { _, focused in if !focused, typing == typingKey { commit() } }
        } else {
            Text(control.text(value))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.white.opacity(0.85))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .contentShape(Rectangle())
                .onTapGesture { typing = typingKey }
        }
    }

    private func commit() {
        let typed = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        if let number = Double(typed) { set(number, false) }
        typing = nil
    }
}
