//
//  ExportPresetViews.swift
//  LightTable
//
//  EXP1: a customer's Export Preset card (its page) and the editor for one preset's settings
//  and rules, used there and, for a preset with no customer, from the export sheet. Wording is PLACEHOLDER
//  (ExportPresetWords).
//

import LightTableKit
import SwiftUI

/// The customer page's card: the customer's requirements in one line, with Add, Edit and Remove.
struct ExportPresetCard: View {
    let name: String
    let target: ExportTarget?
    let owner: ExportPreset.Owner
    var enabled = true
    let save: (ExportTarget?) async -> String?
    @State private var editing = false
    @State private var problem: String?

    var body: some View {
        Card {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "square.and.arrow.up.on.square").font(.system(size: 20, weight: .light)).foregroundStyle(Theme.accent).frame(width: 28)
                VStack(alignment: .leading, spacing: 4) {
                    Text(ExportPresetWords.cardTitle).font(Theme.TypeScale.headline)
                    Text(target.map(ExportPresetWords.summary) ?? ExportPresetWords.cardNone)
                        .font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if let problem { Text(problem).font(Theme.TypeScale.caption).foregroundStyle(.orange) }
                }
                Spacer(minLength: 12)
                if target != nil {
                    Button(ExportPresetWords.remove) { Task { problem = await save(nil) } }.disabled(!enabled)
                }
                Button(target == nil ? ExportPresetWords.add : ExportPresetWords.edit) { editing = true }.disabled(!enabled)
            }
        }
        .sheet(isPresented: $editing) {
            ExportTargetEditor(name: name, target: target ?? ExportTarget()) { edited in
                Task { problem = await save(edited) }
            }
        }
    }
}

/// One preset's settings and rules. An empty number field is no rule.
struct ExportTargetEditor: View {
    let name: String
    @State var target: ExportTarget
    let onSave: (ExportTarget) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var longEdgeText = ""
    @State private var minLongText = ""
    @State private var minShortText = ""
    @State private var maxMBText = ""

    init(name: String, target: ExportTarget, onSave: @escaping (ExportTarget) -> Void) {
        self.name = name
        _target = State(initialValue: target)
        self.onSave = onSave
        _longEdgeText = State(initialValue: target.longEdge.map(String.init) ?? "")
        _minLongText = State(initialValue: target.minLongSide.map(String.init) ?? "")
        _minShortText = State(initialValue: target.minShortSide.map(String.init) ?? "")
        _maxMBText = State(initialValue: target.maxMegabytes.map { $0 == $0.rounded() ? String(Int($0)) : String($0) } ?? "")
    }

    private func whole(_ text: String) -> Int? { Int(text.trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? $0 : nil } }
    private var edited: ExportTarget {
        var out = target
        out.longEdge = whole(longEdgeText)
        out.minLongSide = whole(minLongText)
        out.minShortSide = whole(minShortText)
        out.maxMegabytes = Double(maxMBText.trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? $0 : nil }
        if out.format == .jpeg { out.bitDepth = 8 }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(ExportPresetWords.editorTitle).font(Theme.TypeScale.sheetTitle)
                Text(name).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
            }
            .padding([.horizontal, .top], 20)
            Form {
                Picker(ExportWords.format, selection: $target.format) {
                    ForEach([ExportSettings.Format.jpeg, .png, .tiff], id: \.self) { Text(ExportWords.formatName($0)).tag($0) }
                }
                Stepper("\(ExportWords.quality): \(target.quality)", value: $target.quality, in: 50...100)
                    .disabled(target.format != .jpeg)
                Picker(ExportWords.colourSpace, selection: $target.colourSpace) {
                    ForEach(ExportSettings.ColourSpace.allCases, id: \.self) { Text(ExportWords.colour($0)).tag($0) }
                }
                Picker(ExportWords.bitDepth, selection: $target.bitDepth) {
                    Text(ExportWords.eightBit).tag(8)
                    Text(ExportWords.sixteenBit).tag(16)
                }
                .disabled(target.format == .jpeg)
                TextField(ExportWords.longEdge, text: $longEdgeText, prompt: Text(ExportPresetWords.fullResolution))
                Toggle(ExportPresetWords.addCredit, isOn: $target.credit)
                TextField(ExportPresetWords.minLongSide, text: $minLongText, prompt: Text(ExportPresetWords.noLimit))
                TextField(ExportPresetWords.minShortSide, text: $minShortText, prompt: Text(ExportPresetWords.noLimit))
                TextField(ExportPresetWords.maxSize + " (MB)", text: $maxMBText, prompt: Text(ExportPresetWords.noLimit))
                Toggle(ExportPresetWords.blocksToggle, isOn: $target.blocks)
                Toggle(ExportPresetWords.confirmedToggle, isOn: $target.confirmed)
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            HStack {
                Spacer()
                Button(ExportPresetWords.cancel, role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(ExportPresetWords.save) {
                    onSave(edited)
                    dismiss()
                }
                .glitchyButton().keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 480)
    }
}
