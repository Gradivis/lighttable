//
//  CopySettingsSheet.swift
//  LightTable
//
//  FB3: Copy Settings (⇧⌘C), as Lightroom Classic's: one checkbox per group, Check All and Check None, Copy. The ticks
//  are remembered (preferences.json `ui`). The groups and the copy itself are EditCopyPaste's.
//

import LightTableKit
import SwiftUI

struct CopySettingsSheet: View {
    let groups: [EditCopyGroup]
    let unavailable: Set<String>
    @State var selection: Set<String>
    let copy: (Set<String>) -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(EditWords.copySettingsTitle).font(.headline)
            Text(EditWords.copySettingsNote)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            EditGroupChecks(groups: groups, unavailable: unavailable, selection: $selection)
            HStack {
                Spacer()
                Button(EditWords.cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button(EditWords.copySettingsButton) { copy(selection) }
                    .glitchyButton().keyboardShortcut(.defaultAction)
                    .disabled(selection.subtracting(unavailable).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

/// The groups' checkboxes with Check All and Check None: Copy Settings' and Save as Preset's (PRE1a).
struct EditGroupChecks: View {
    let groups: [EditCopyGroup]
    let unavailable: Set<String>
    @Binding var selection: Set<String>

    var body: some View {
        HStack(spacing: 8) {
            Button(EditWords.checkAll) { selection = Set(groups.filter { !unavailable.contains($0.id) }.map(\.id)) }
            Button(EditWords.checkNone) { selection = [] }
        }
        .controlSize(.small)
        LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                  alignment: .leading, spacing: 6) {
            ForEach(groups) { group in
                let off = unavailable.contains(group.id)
                Toggle(group.label, isOn: Binding(get: { !off && selection.contains(group.id) },
                                                  set: { on in if on { selection.insert(group.id) } else { selection.remove(group.id) } }))
                    .toggleStyle(.checkbox)
                    .disabled(off)
                    .help(off ? EditWords.copyGroupUnavailableHelp : "")
            }
        }
    }
}

/// PRE1a, SP-SAVE: Save Current Edit as Preset: a name (required; the photo's name and "Preset" as its placeholder), a
/// family (one the folder has), the groups to keep. A name another Preset has is refused with a line under the groups:
/// Save never writes over a Preset.
struct SavePresetSheet: View {
    let groups: [EditCopyGroup]
    let unavailable: Set<String>
    let families: [String]
    let placeholder: String
    @State var selection: Set<String>
    @State var family: String
    /// Whether another Preset already has this name.
    let taken: (String) -> Bool
    /// Writes the preset. Returns why it failed, or nil once written.
    let save: (_ name: String, _ family: String, _ ticked: Set<String>) async -> EditPresetWriter.Failure?
    let cancel: () -> Void
    @State private var name = ""
    @State private var failure: String?
    @State private var busy = false

    private var nameTaken: Bool { taken(name) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(SavePresetWords.title).font(.headline)
            TextField(SavePresetWords.name, text: $name, prompt: Text(placeholder))
            Picker(SavePresetWords.family, selection: $family) {
                ForEach(families, id: \.self) { Text($0).tag($0) }
            }
            Text(SavePresetWords.note)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            EditGroupChecks(groups: groups, unavailable: unavailable, selection: $selection)
            Text(nameTaken ? SavePresetWords.nameTaken(name) : failure ?? " ")
                .font(.system(size: 11)).foregroundStyle(.red).lineLimit(2)
            HStack {
                Spacer()
                Button(EditWords.cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button(SavePresetWords.save, action: submit)
                    .glitchyButton().keyboardShortcut(.defaultAction)
                    .disabled(busy || nameTaken || name.trimmingCharacters(in: .whitespaces).isEmpty || selection.subtracting(unavailable).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onChange(of: name) { failure = nil }
    }

    private func submit() {
        busy = true
        Task {
            let result = await save(name, family, selection.subtracting(unavailable))
            busy = false
            failure = result.map { SavePresetWords.failure($0, name: name) }
        }
    }
}
