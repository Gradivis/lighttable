//
//  VersionStripView.swift
//  LightTable
//
//  VC1c: the loupe's version strip, over the bottom of the photo so nothing else moves. A chip per
//  version (the selected one is edited and shown), each with its menu (Duplicate, Rename inline, Delete but never on
//  version 1, New Version from Original, Deleted Versions with Restore), and "+" for New Version from the current one,
//  also the Develop menu's New Version (VC1e; no key since VC1d). The model is VersionStrip.
//

import SwiftUI

struct VersionStripView: View {
    let strip: VersionStrip
    let editor: LoupeEditor?
    /// Version 1's last Preset (picks.json), carried to a duplicate of it.
    var mainLastPreset: LastPreset?
    /// The loupe's typing key: its keys stand back while a name is typed.
    @Binding var typing: String?
    @State private var draft = ""
    @FocusState private var nameFocused: Bool

    static let typingKey = "version.rename"

    var body: some View {
        VStack(spacing: 4) {
            if let problem = strip.problem {
                Text(problem).font(.system(size: 10.5)).foregroundStyle(.orange).lineLimit(2)
                    .padding(.horizontal, 10).padding(.vertical, 3)
                    .glassEffect(.regular, in: Capsule())
            }
            if strip.offered {
                HStack(spacing: 4) {
                    if strip.modeOffered, strip.image?.hasVersions == true || strip.mode != nil { modeSwitch }
                    ForEach(strip.chips) { chip in chipView(chip) }
                    Button { run { await strip.newVersion(editor: editor, mainLastPreset: mainLastPreset) } } label: {
                        Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                    .hoverMessage(VersionStripWords.newVersionHelp)
                    .contextMenu { Button(VersionStripWords.newFromOriginal) { run { await strip.newFromOriginal(editor: editor) } } }
                    .accessibilityLabel(VersionStripWords.newVersion)
                }
                .disabled(strip.busy)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .glassEffect(.regular, in: Capsule())
            }
        }
        .foregroundStyle(.white)
        .padding(10)
    }

    /// VERSIONS-VIEW-MODE: Main / Alt for the whole photoshoot, on screen only. The lit one is filled so the mode is never
    /// missed (Export, finals and Artemis keep the chosen version and can differ from the screen); clicking it turns it off.
    private var modeSwitch: some View {
        HStack(spacing: 2) {
            ForEach([VersionMode.main, .alt], id: \.self) { mode in
                let on = strip.mode == mode
                Button { run { await strip.flip(to: on ? nil : mode, editor: editor) } } label: {
                    Text(mode.label).font(.system(size: 10.5, weight: on ? .bold : .regular))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(on ? Color.accentColor : Color.white.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)
                .hoverMessage(VersionMode.help)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            if strip.altFallsBack {
                Text(VersionMode.noAlternates).font(.system(size: 10)).opacity(0.8).padding(.leading, 4)
            }
        }
        .padding(.trailing, 4)
    }

    @ViewBuilder
    private func chipView(_ chip: VersionStrip.Chip) -> some View {
        if strip.renaming == chip.id {
            TextField("", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .frame(width: 110)
                .focused($nameFocused)
                .onAppear { draft = chip.name; typing = Self.typingKey; nameFocused = true }
                .onSubmit { finishRename(chip.id) }
                .onExitCommand { strip.renaming = nil; typing = nil }
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Color.white.opacity(0.15), in: Capsule())
        } else {
            HStack(spacing: 0) {
                Button { run { await strip.select(chip.id, editor: editor) } } label: {
                    Text(chip.name).font(.system(size: 11, weight: chip.isCurrent ? .semibold : .regular)).lineLimit(1)
                        .padding(.leading, 9).padding(.trailing, 3).padding(.vertical, 3)
                }
                .buttonStyle(.plain)
                .hoverMessage(VersionStripWords.chipHelp(chip.name))
                Menu { menu(chip) } label: { Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)) }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .hoverMessage(VersionStripWords.chipMenuHelp)
                    .padding(.trailing, 6)
            }
            .background(chip.isCurrent ? Color.white.opacity(0.22) : Color.clear, in: Capsule())
            .opacity(chip.isCurrent ? 1 : 0.75)
            .contextMenu { menu(chip) }
            .accessibilityAddTraits(chip.isCurrent ? .isSelected : [])
        }
    }

    @ViewBuilder
    private func menu(_ chip: VersionStrip.Chip) -> some View {
        Button(VersionStripWords.duplicate) { run { await strip.duplicate(chip.id, editor: editor, mainLastPreset: mainLastPreset) } }
        Button(VersionStripWords.rename) { strip.renaming = chip.id }
        Button(VersionStripWords.delete) { run { await strip.delete(chip.id, editor: editor) } }
            .disabled(!chip.canDelete)
        Divider()
        Button(VersionStripWords.newFromOriginal) { run { await strip.newFromOriginal(editor: editor) } }
        Menu(VersionStripWords.deletedVersions) {
            if strip.deleted.isEmpty {
                Text(VersionStripWords.noneDeleted)
            } else {
                ForEach(strip.deleted, id: \.id) { version in
                    Button(VersionStripWords.restore(version.name)) { run { await strip.restore(version.id) } }
                }
            }
        }
    }

    private func finishRename(_ id: String) {
        let name = draft
        typing = nil
        run { await strip.rename(id, to: name) }
    }

    private func run(_ body: @escaping @MainActor () async -> Void) { Task { @MainActor in await body() } }
}
