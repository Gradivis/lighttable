//
//  PresetsView.swift
//  LightTable
//
//  Presets slice, PV1 (2026-11-30): the Presets box on its own, so it can be docked in either sidebar (PNL1). It needs
//  nothing from around it but what it is given: the panel's model (EditPresetPanel), the photo's edit session (nil while
//  nothing is open for editing: the box is then empty), its control list for the Profile row, the typing binding and the
//  view settings (the Visual or List choice, kept in preferences.json's `ui`). Top to bottom: the presets, grouped by
//  family under folding headings, as small pictures (Visual) or by name (List, which draws no pictures), with the family
//  tabs and the view switch above them; the Amount (0 to 200, applied live while a preset is chosen) in its own row;
//  the Profile row; the Reset button (RST1, where Show Presets Folder was: that is now in the box's header menu); one
//  note line. The rows under the presets have fixed heights, so nothing below moves whatever the state. The logic is in EditPresetPanel.
//

import AppKit
import LightTableKit
import SwiftUI

struct PresetsView: View {
    let presets: EditPresetPanel
    let session: EditSession?
    /// The photo's own control list, for the Profile row; nil until it has loaded.
    let catalogue: ControlCatalogue?
    @Binding var typing: String?
    var settings: UISettings = .shared
    /// RST1: Reset to Original on the photo on screen (or the selection holding it); nil where it is not offered.
    var reset: (() -> Void)?
    var copyEdits: () -> Void = {}
    var pasteEdits: () -> Void = {}

    var body: some View {
        Group {
            if let session {
                PresetsContent(presets: presets, session: session, catalogue: catalogue, typing: $typing, settings: settings, reset: reset,
                               copyEdits: copyEdits, pasteEdits: pasteEdits)
            } else {
                Color.clear
            }
        }
        // LRPRESET-REMOVE: the one confirmed step for a right-click Delete, and the panel menu's Delete Presets… sheet.
        .alert(asked.map(DeletePresetWords.title) ?? "", isPresented: Binding(get: { presets.deleting != nil }, set: { if !$0 { presets.deleting = nil } })) {
            Button(DeletePresetWords.confirm, role: .destructive) { if let plan = asked { Task { await presets.delete(plan) } } }
            Button(DeletePresetWords.cancel, role: .cancel) {}
        } message: {
            Text(asked.map(DeletePresetWords.message) ?? "")
        }
        .onChange(of: presets.deleting) { _, plan in if let plan { asked = plan } }
        .sheet(isPresented: Binding(get: { presets.choosingDelete }, set: { presets.choosingDelete = $0 })) {
            PresetDeleteSheet(presets: presets)
        }
    }

    /// Kept apart from `presets.deleting`, which the alert clears as it closes.
    @State private var asked: EditPresetRemove.Plan?

    static let thumbWidth: CGFloat = 140
    static let thumbHeight: CGFloat = 100
    static let tabsHeight: CGFloat = 24
    static let listRowHeight: CGFloat = 20
    static let familyHeadingHeight: CGFloat = 20
    /// The presets area is never shorter than this, however small the panel is dragged.
    static let minimumListHeight = EditPanel.presetListMinimumHeight
}

private struct PresetsContent: View {
    let presets: EditPresetPanel
    let session: EditSession
    let catalogue: ControlCatalogue?
    @Binding var typing: String?
    let settings: UISettings
    let reset: (() -> Void)?
    let copyEdits: () -> Void
    let pasteEdits: () -> Void
    @Environment(Library.self) private var library: Library?
    @State private var hovered: String?
    /// OPEN1 (6): put back where the list was left when this view is made again for another photo or tab.
    @State private var scroll = ScrollPosition()
    /// The tab whose kept offset has been put back (nil: not yet, wait for the list to be laid out that tall).
    @State private var restored: String??
    /// How far the laid-out list can scroll now.
    @State private var room: CGFloat = 0
    private let shortlists = ProfileShortlists.shared

    var body: some View {
        VStack(alignment: .leading, spacing: EditPanel.presetStackSpacing) {
            list.frame(minHeight: PresetsView.minimumListHeight, maxHeight: .infinity)
            ControlSliderRow(control: EditPresetPanel.amountControl, value: Double(presets.amount),
                             changed: presets.amount != EditPresetPanel.defaultAmount, typing: $typing,
                             set: { value, dragging in presets.setAmount(value, dragging: dragging, session: session) },
                             endDrag: { presets.endDrag(session: session) },
                             reset: { presets.setAmount(Double(EditPresetPanel.defaultAmount), dragging: false, session: session) },
                             resetHelp: EditWords.presetAmountHelp)
                .disabled(!presets.canAdjust(session))
            Divider().overlay(Theme.panelRule(0.1))
            profileRow
            StandardBaseRow(session: session)
            HighlightsRow(session: session)
            HStack(spacing: 6) {
                Button(EditWords.reset) { reset?() }
                    .disabled(reset == nil || ResetToOriginal.shared.isRunning)
                    .hoverMessage(EditWords.resetToOriginalHelp)
                    .accessibilityLabel(EditWords.resetToOriginal)
                Spacer(minLength: 0)
                Button(action: copyEdits) { Image(systemName: "doc.on.doc") }
                    .hoverMessage(EditWords.copySettingsHelp)
                    .accessibilityLabel(EditWords.copySettings)
                Button(action: pasteEdits) { Image(systemName: "doc.on.clipboard") }
                    .disabled(!EditCopyPaste.shared.canPaste)
                    .hoverMessage(EditCopyPaste.shared.canPaste ? EditWords.pasteSettingsHelp : EditWords.pasteSettingsEmptyHelp)
                    .accessibilityLabel(EditWords.pasteSettings)
            }
            .controlSize(.small)
            .focusable(false)
            .frame(height: EditPanel.presetFolderRowHeight)
            noteLine.frame(height: EditPanel.presetNoteHeight)
        }
        .focusable(false)
        .alert(renameTitle, isPresented: Binding(get: { presets.renaming != nil }, set: { if !$0 { presets.renaming = nil } })) {
            TextField(RenamePresetWords.rename, text: $newName)
            Button(RenamePresetWords.rename) { rename() }
            Button(RenamePresetWords.cancel, role: .cancel) {}
        } message: {
            Text(RenamePresetWords.note)
        }
        .onChange(of: presets.renaming) { _, target in
            if let target { (renameTarget, newName) = (target, target.currentName) }
        }
        .onReceive(NotificationCenter.default.publisher(for: PresetImport.didImport)) { _ in Task { await presets.refresh() } }
        .onReceive(NotificationCenter.default.publisher(for: LutImport.didImport)) { _ in Task { await session.reloadProfiles() } }
        // The preview is for the edits as they are: any edit, or a slider being dragged, takes it off the loupe.
        .onChange(of: session.revision) { _, _ in presets.preview.editsChanged(); hovered = nil }
        .onChange(of: session.interacting) { _, moving in if moving { presets.preview.leave() } }
        .onChange(of: presets.amount) { _, amount in
            if let row = hovered.flatMap({ id in presets.listing?.presets.first { $0.id == id } }) {
                presets.preview.hover(row, amount: amount, session: session)
            }
        }
    }

    private var mode: PresetsViewMode { settings.presetsViewMode }

    @State private var newName = ""
    /// Kept apart from `presets.renaming`, which the alert clears as it closes.
    @State private var renameTarget: EditPresetPanel.RenameTarget?

    private var renameTitle: String {
        if case .family = presets.renaming ?? renameTarget { return RenamePresetWords.familyTitle }
        return RenamePresetWords.presetTitle
    }

    private func rename() {
        guard let target = renameTarget else { return }
        let name = newName
        Task {
            // The note under the Presets title shows the last clicked Preset by name: it follows the rename.
            if await presets.rename(target, to: name), case let .preset(preset) = target, settings.lastPreset == preset.name {
                settings.lastPreset = name.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

    /// The Profile row: the profile drop-down (the engine's own list and groups) beside the photo's profile amount (the same
    /// control as Basic's Profile), under a rule. The row keeps its height whatever is shown: Amount is greyed, never removed.
    @ViewBuilder
    private var profileRow: some View {
        HStack(spacing: 8) {
            profilePicker.frame(width: EditPanel.profilePickerWidth)
            if let control = profileControl {
                ControlSliderRow(control: control, value: session.edits.value(control), changed: !session.edits.isAtDefault(control),
                                 typing: $typing,
                                 set: { value, dragging in
                                     if dragging { session.edit(gesture: control.id) { $0.set(control, to: value) } } else {
                                         session.endGesture()
                                         session.edit { $0.set(control, to: value) }
                                     }
                                 },
                                 endDrag: { session.endGesture() },
                                 reset: { session.endGesture(); session.edit { $0.resetToDefault(control) } },
                                 resetHelp: EditWords.profileHelp, typingID: EditPanel.presetsProfileTypingID)
                    .disabled(EditPanel.profileAmountIsInert(profile: session.edits.profile))
                    .opacity(EditPanel.profileAmountIsInert(profile: session.edits.profile) ? 0.45 : 1)
                    .hoverMessage(!EditPanel.profileAmountIsInert(profile: session.edits.profile) ? ""
                                  : session.edits.profile == EditSettings.unknownProfile ? EditWords.profileUnknownHelp : EditWords.profileColorHelp)
            } else {
                Color.clear.frame(height: EditPanel.presetAmountRowHeight)
            }
        }
        .frame(height: EditPanel.presetAmountRowHeight)
    }

    private var profilePicker: some View {
        let current = session.edits.profile
        let groups = ProfileChoice.grouped(session.profiles)
        let listed = session.profiles.contains { $0.id == current }
        let favourites = shortlists.favouriteChoices(in: session.profiles)
        let recent = shortlists.recentChoices(in: session.profiles)
        return Picker(EditWords.profile, selection: Binding(get: { current }, set: { shortlists.pick($0, in: session) })) {
            // A profile the engine no longer lists (an imported one whose file went) stays shown rather than blank.
            // S-A: an unknown base is shown only while it is current; once a profile is picked it is not offered again.
            if !listed { Text(current == EditSettings.unknownProfile ? EditWords.profileUnknown : current).tag(current) }
            // S-C: only when non-empty, so nothing shifts while they are empty.
            if !favourites.isEmpty {
                Section(EditWords.profileFavourites) { ForEach(favourites) { choice in Text(choice.name).tag(choice.id) } }
            }
            if !recent.isEmpty {
                Section(EditWords.profileRecent) { ForEach(recent) { choice in Text(choice.name).tag(choice.id) } }
            }
            ForEach(groups, id: \.group) { group in
                Section(group.group) {
                    ForEach(group.choices) { choice in Text(choice.name).tag(choice.id) }
                }
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .controlSize(.small)
        .focusable(false)
        .disabled(session.profiles.isEmpty || !session.edits.baseProfileKnown)
        .contextMenu {
            if session.profiles.contains(where: { $0.id == current }) {
                Button(shortlists.isFavourite(current) ? EditWords.profileUnfavourite : EditWords.profileFavourite) {
                    shortlists.toggleFavourite(current)
                }
            }
        }
        .hoverMessage(session.profiles.isEmpty ? EditWords.profileUnavailable
                      : session.edits.baseProfileKnown ? EditWords.profilePickerHelp : EditWords.profileUnknownHelp)
    }

    private var profileControl: Control? {
        catalogue?["profile.amount"].map { found in
            var control = found
            control.label = EditWords.profileAmount
            return control
        }
    }

    // MARK: The presets

    /// PV1: the family tabs and the view switch on top, then every family shown under its heading, scrolling inside.
    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                tabs
                saveButton
                modeSwitch.padding(.trailing, 6)
            }
            .frame(height: PresetsView.tabsHeight)
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 4) {
                    let shown = presets.shownGroups
                    ForEach(Array(shown.enumerated()), id: \.element.name) { index, family in
                        // MCP-LRPRESET: a nested family's parent heading, once, above its first one.
                        if let parent = family.parent, index == 0 || shown[index - 1].parent != parent {
                            parentHeading(parent, count: EditPresetPanel.count(under: parent, in: shown))
                        }
                        if family.parent.map({ !presets.collapsedFamilies.contains($0) }) ?? true {
                            familyHeading(family).padding(.leading, EditPresetPanel.familyIndent(nested: family.parent != nil))
                            if !presets.collapsedFamilies.contains(family.name) {
                                Group {
                                    if mode == .visual { grid(family.presets) } else { names(family.presets) }
                                }
                                .padding(.leading, EditPresetPanel.presetIndent(nested: family.parent != nil))
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .scrollIndicators(.automatic)
            .scrollPosition($scroll)
            // Put back only once the laid-out list is tall enough to scroll there (the listing and the rows land after
            // the view appears); a scroll by him first wins.
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height - $0.containerSize.height } action: { _, now in
                room = now
                restore()
            }
            .onChange(of: presets.category) { restored = nil; restore() }
            .onChange(of: presets.listing != nil) { restore() }
            .onScrollPhaseChange { _, phase, context in
                if phase == .interacting { restored = .some(presets.category) }
                if phase == .idle, restored == .some(presets.category) { presets.scrolled(to: context.geometry.contentOffset.y) }
            }
            // Scrolling moves presets under a resting pointer without a pointer event: the picture reverts, never a stale one.
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, _ in
                presets.preview.leave()
                hovered = nil
            }
        }
        .background(RoundedRectangle(cornerRadius: ChromeStyle.corner).fill(Theme.panelRule(0.05)))
        .onHover { inside in if !inside { presets.preview.leave(); hovered = nil } }
    }

    private func restore() {
        guard restored != .some(presets.category), presets.listing != nil else { return }
        let want = presets.scrollOffset
        guard want <= 0 || room >= want else { return }
        restored = .some(presets.category)
        if want > 0 { scroll.scrollTo(y: want) }
    }

    /// Original (every family) first, then one tab per family: picking one shows that family alone.
    private var tabs: some View {
        Picker(selection: Binding(get: { presets.category }, set: { presets.category = $0 })) {
            Text(EditWords.presetsAllFamilies).tag(String?.none)
            ForEach(presets.categories, id: \.self) { name in Text(name).tag(String?.some(name)) }
        } label: {
            Text(EditWords.presetsFamilyPicker)
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .controlSize(.small)
        .padding(.leading, 8)
        .accessibilityLabel(EditWords.presetsFamilyPicker)
    }

    /// PRE1a: Save as Preset (the sheet is the editing panel's); fixed in place left of the view switch, greyed on the CLI path.
    private var saveButton: some View {
        let can = session.document != nil
        return Button { presets.saveAsked = true } label: {
            Image(systemName: "plus")
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(can ? 0.7 : 0.3))
                .frame(width: 22, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .disabled(!can)
        .hoverMessage(can ? SavePresetWords.help : SavePresetWords.needsEngine)
        .accessibilityLabel(SavePresetWords.menu)
    }

    /// Visual or List; fixed in place at the right of the tabs.
    private var modeSwitch: some View {
        ViewModeSwitch(mode: mode, words: [.visual: (EditWords.presetsVisual, EditWords.presetsVisualHelp),
                                           .list: (EditWords.presetsList, EditWords.presetsListHelp)]) { choice in
            presets.preview.leave()
            hovered = nil
            settings.presetsViewMode = choice
        }
    }

    private func familyHeading(_ family: EditPresetPanel.EditPresetGroup) -> some View {
        let open = !presets.collapsedFamilies.contains(family.name)
        return Button { presets.toggleFamily(family.name) } label: {
            HStack(spacing: 4) {
                Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold)).frame(width: 10)
                Text(family.leaf).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                Text("\(family.presets.count)").font(.system(size: 10).monospacedDigit()).foregroundStyle(Color.white.opacity(0.4))
                Spacer(minLength: 0)
            }
            .frame(height: PresetsView.familyHeadingHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .contextMenu {
            Button(RenamePresetWords.renameFamily) { presets.renaming = .family(family.name) }
            Button(presets.canDelete(family: family.name) ? DeletePresetWords.deleteFamily : DeletePresetWords.builtIn) {
                presets.askDelete([.family(family.name)])
            }
            .disabled(!presets.canDelete(family: family.name))
        }
        .padding(.top, 4)
        .hoverMessage(EditWords.presetFamilyHelp(open: open))
        .accessibilityLabel(family.name)
        .accessibilityValue(open ? "open" : "folded")
    }

    /// MCP-LRPRESET: the heading over a parent's nested families, folding them all.
    private func parentHeading(_ parent: String, count: Int) -> some View {
        let open = !presets.collapsedFamilies.contains(parent)
        return Button { presets.toggleFamily(parent) } label: {
            HStack(spacing: 4) {
                Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold)).frame(width: 10)
                Text(parent).font(.system(size: 11, weight: .bold)).lineLimit(1)
                Text("\(count)").font(.system(size: 10).monospacedDigit()).foregroundStyle(Color.white.opacity(0.4))
                Spacer(minLength: 0)
            }
            .frame(height: PresetsView.familyHeadingHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .contextMenu {
            Button(presets.canDelete(family: parent) ? DeletePresetWords.deleteParent(parent) : DeletePresetWords.builtIn) {
                presets.askDelete([.family(parent)])
            }
            .disabled(!presets.canDelete(family: parent))
        }
        .padding(.top, 4)
        .hoverMessage(EditWords.presetFamilyHelp(open: open))
        .accessibilityLabel(parent)
        .accessibilityValue(open ? "open" : "folded")
    }

    private func grid(_ list: [EditPreset]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: EditPresetPanel.tileSpacing, alignment: .top),
                                 count: EditPresetPanel.tileColumns),
                  alignment: .leading, spacing: 8) {
            ForEach(list) { preset in tile(preset) }
        }
    }

    private func names(_ list: [EditPreset]) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(list) { preset in nameRow(preset) }
        }
    }

    private func mark(_ preset: EditPreset) -> EditPresetPanel.AppliedMark? {
        presets.appliedMark(in: session).flatMap { $0.presetID == preset.id ? $0 : nil }
    }

    private func tile(_ preset: EditPreset) -> some View {
        let picture = presets.thumbnails.picture(for: preset, original: session.original)
        return VStack(alignment: .leading, spacing: 4) {
            Rectangle().fill(Theme.panelRule(0.08))
                .aspectRatio(PresetsView.thumbWidth / PresetsView.thumbHeight, contentMode: .fit)
                // PUBLIC-BLUR: each thumbnail is the photo being edited with the preset on it.
                .overlay {
                    if let picture {
                        Image(nsImage: picture).resizable().scaledToFill()
                            .publicBlur(hidden: library?.hidesInPublicMode(session.original) ?? false)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: ChromeStyle.tileCorner))
                .contentShape(RoundedRectangle(cornerRadius: ChromeStyle.tileCorner))
                .overlay(RoundedRectangle(cornerRadius: ChromeStyle.tileCorner)
                    .strokeBorder(hovered == preset.id ? Theme.panelRule(0.5) : Theme.panelRule(), lineWidth: 0.5))
                .modifier(AppliedRowHighlight(on: presets.isHighlighted(presetID: preset.id, in: session)))
                .modifier(LastPresetGlow(on: session.lastPreset?.id == preset.id))
            HStack(spacing: 4) {
                Text(EditPresetPanel.shownName(preset))
                    .font(.system(size: 11))
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                if let mark = mark(preset) { AppliedPresetMark(mark: mark) }
            }
            .frame(height: 16)
        }
        .frame(maxWidth: .infinity)
        .task(id: EditPresetThumbnails.renderKey(of: session)) { presets.thumbnails.want(preset, session: session) }
        .modifier(PresetInteraction(preset: preset, presets: presets, session: session, settings: settings, hovered: $hovered))
    }

    /// List: the name alone, never a picture (nothing is asked of the thumbnail maker).
    private func nameRow(_ preset: EditPreset) -> some View {
        HStack(spacing: 6) {
            Text(EditPresetPanel.shownName(preset))
                .font(.system(size: 11))
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            if let mark = mark(preset) { AppliedPresetMark(mark: mark) }
        }
        .padding(.horizontal, 6)
        .frame(height: PresetsView.listRowHeight)
        .background(Theme.panelRule(hovered == preset.id ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 3))
        .modifier(AppliedRowHighlight(on: presets.isHighlighted(presetID: preset.id, in: session)))
        .modifier(LastPresetGlow(on: session.lastPreset?.id == preset.id))
        .modifier(PresetInteraction(preset: preset, presets: presets, session: session, settings: settings, hovered: $hovered))
    }

    /// Always one line high, empty when there is nothing to say.
    private var noteLine: some View {
        let note = presets.note
        return Text(note?.text ?? " ")
            .font(.system(size: 11))
            .foregroundStyle(note?.warning == true ? Color.orange : Color.white.opacity(0.6))
            .lineLimit(1).truncationMode(.tail)
            .hoverMessage(note?.help ?? "")
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A preset in either view: resting on it previews it on the loupe, a click applies it.
private struct PresetInteraction: ViewModifier {
    let preset: EditPreset
    let presets: EditPresetPanel
    let session: EditSession
    let settings: UISettings
    @Binding var hovered: String?

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onHover { inside in
                if inside {
                    hovered = preset.id
                    presets.preview.hover(preset, amount: presets.amount, session: session)
                } else if hovered == preset.id {
                    hovered = nil
                    presets.preview.leave()
                }
            }
            .onTapGesture {
                guard presets.canAdjust(session) else { return }
                // ED1: the last Preset clicked anywhere, for the note under the Presets title. P0-FIX: only once it has landed.
                presets.click(preset, session: session) { settings.lastPreset = $0 }
            }
            .contextMenu {
                Button(RenamePresetWords.renamePreset) { presets.renaming = .preset(preset) }
                Button(presets.isBuiltIn(preset) ? DeletePresetWords.builtIn : DeletePresetWords.deletePreset) {
                    presets.askDelete([.preset(preset.id)])
                }
                .disabled(presets.isBuiltIn(preset))
            }
            .hoverMessage(EditWords.presetRowHelp)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(EditPresetPanel.shownName(preset))
            .accessibilityAddTraits(.isButton)
    }
}

/// The applied row's whole-row highlight: an accent outline with a faint red and cyan split and a faint tint. It settles
/// in briefly when the row becomes the applied one; under Reduce Motion it just appears. Never takes a click.
private struct AppliedRowHighlight: ViewModifier {
    let on: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settled = false

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 3) }

    func body(content: Content) -> some View {
        content
            .overlay { if on { outline.allowsHitTesting(false) } }
            .onChange(of: on) { _, nowOn in
                guard nowOn, !reduceMotion else { settled = nowOn; return }
                settled = false
                withAnimation(.easeOut(duration: 0.25)) { settled = true }
            }
            .onAppear { settled = on }
    }

    private var outline: some View {
        ZStack {
            shape.fill(Color.accentColor.opacity(0.12))
            shape.strokeBorder(Color.red.opacity(0.45), lineWidth: 1).offset(x: -1)
            shape.strokeBorder(Color.cyan.opacity(0.45), lineWidth: 1).offset(x: 1)
            shape.strokeBorder(Color.accentColor, lineWidth: 1)
        }
        .opacity(settled ? 1 : 0.4)
        .scaleEffect(settled ? 1 : 1.03)
    }
}

/// ED1: the Preset last applied to this photo (picks.json's record, which outlives the session and later edits): a faint
/// accent glow. Never takes a click.
private struct LastPresetGlow: ViewModifier {
    let on: Bool

    func body(content: Content) -> some View {
        content.background {
            if on {
                ZStack {
                    shape.fill(Color.accentColor.opacity(0.08))
                    shape.strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1).shadow(color: Color.accentColor.opacity(0.6), radius: 4)
                }
                .allowsHitTesting(false)
            }
        }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 3) }
}

/// The applied preset's row mark: a small accent dot, with the Amount beside it when it is not 100 percent.
private struct AppliedPresetMark: View {
    let mark: EditPresetPanel.AppliedMark

    var body: some View {
        HStack(spacing: 4) {
            if let amount = mark.amountText {
                Text(amount)
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.55))
            }
            Circle().fill(Color.accentColor).frame(width: 6, height: 6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(EditWords.presetAppliedLabel(mark.amount))
    }
}

/// PV1's Visual or List switch, shared with a customer page's Licences (CU2). On the dark panel its help goes to the
/// bottom bar's line; on a page (`onPage`) it is a tooltip and the idle icon takes the page's secondary colour.
struct ViewModeSwitch: View {
    let mode: PresetsViewMode
    /// Each mode's accessible name and help.
    let words: [PresetsViewMode: (name: String, help: String)]
    var onPage = false
    let choose: (PresetsViewMode) -> Void

    var body: some View {
        HStack(spacing: 2) {
            button(.visual, symbol: "square.grid.2x2")
            button(.list, symbol: "list.bullet")
        }
        .fixedSize()
    }

    private func button(_ choice: PresetsViewMode, symbol: String) -> some View {
        let on = mode == choice
        let help = words[choice]?.help ?? ""
        return Button { choose(choice) } label: {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(on ? Theme.accent : onPage ? Color.secondary : Color.white.opacity(0.55))
                .frame(width: 22, height: 18)
                .background((onPage ? Color.primary : Color.white).opacity(on ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .hoverMessage(help)
        .accessibilityLabel(words[choice]?.name ?? "")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// BASE1 (temporary, see upstream #3992/#1371 area; drop when fixed upstream): the per-photo Adobe-like base switch, under
/// the Profile row. Off and disabled on the CLI path, which holds no document.
private struct StandardBaseRow: View {
    let session: EditSession

    var body: some View {
        let on = session.standardBaseOn
        Toggle(EditWords.standardBase, isOn: Binding(get: { on ?? false }, set: { wanted in
            Task { _ = try? await session.setStandardBase(wanted) }
        }))
        .panelSwitch()
        .font(.system(size: 11))
        .foregroundStyle(Color.white.opacity(on == true ? 1 : 0.7))
        .disabled(on == nil)
        .hoverMessage(EditWords.standardBaseHelp)
        .frame(height: EditPanel.standardBaseRowHeight)
    }
}

/// HIGHLIGHTS-MENU: the photo's Highlight style, Smooth or Vivid lights, under the Adobe-like base switch. Disabled for
/// a photo that is not a raw, for Apple ProRAW, on a process older than the choice, and on the CLI path, which holds no document.
private struct HighlightsRow: View {
    let session: EditSession

    var body: some View {
        let look = session.highlights
        HStack(spacing: 6) {
            Text(EditWords.highlights)
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(look == nil ? 0.4 : 0.7))
            Spacer(minLength: 0)
            Picker(EditWords.highlights, selection: Binding(get: { look }, set: { wanted in
                guard let wanted else { return }
                Task { _ = try? await session.setHighlights(wanted) }
            })) {
                if look == nil { Text(EditWords.highlightsNone).tag(HighlightsLook?.none) }
                ForEach(HighlightsLook.allCases, id: \.self) { choice in Text(EditWords.highlightsChoice(choice)).tag(Optional(choice)) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .fixedSize()
            .focusable(false)
            .disabled(look == nil)
        }
        .hoverMessage(look != nil ? EditWords.highlightsHelp
                      : !session.takesHighlights ? EditWords.highlightsRawOnly
                      : session.document == nil ? EditWords.highlightsUnavailable : EditWords.highlightsOldProcess)
        .frame(height: EditPanel.highlightsRowHeight)
    }
}

/// LRPRESET-REMOVE: the panel menu's Delete Presets…: every family (nested ones under their parent) with a tick box and
/// its count; a family of built-in Presets only can't be ticked. Delete… asks once, naming what goes and how many.
private struct PresetDeleteSheet: View {
    let presets: EditPresetPanel
    @State private var ticked: Set<String> = []
    @State private var asked: EditPresetRemove.Plan?
    @Environment(\.dismiss) private var dismiss

    private struct Row: Identifiable {
        let name: String
        let shown: String
        let count: Int
        let nested: Bool
        var id: String { name }
    }

    private var rows: [Row] {
        var rows: [Row] = []
        let groups = presets.groups
        for (index, group) in groups.enumerated() {
            if let parent = group.parent, index == 0 || groups[index - 1].parent != parent {
                rows.append(Row(name: parent, shown: parent, count: EditPresetPanel.count(under: parent, in: groups), nested: false))
            }
            rows.append(Row(name: group.name, shown: group.leaf, count: group.presets.count, nested: group.parent != nil))
        }
        return rows
    }

    /// A ticked parent ticks what is under it.
    private func isTicked(_ row: Row) -> Bool {
        ticked.contains { EditPresetRemove.matches(row.name, family: $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(DeletePresetWords.sheetTitle).font(.headline)
            Text(DeletePresetWords.sheetNote).font(.system(size: 11)).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(rows) { row in
                        let can = presets.canDelete(family: row.name)
                        Toggle(isOn: Binding(get: { isTicked(row) }, set: { on in
                            if on { ticked.insert(row.name) } else { ticked = ticked.filter { !EditPresetRemove.matches(row.name, family: $0) && !EditPresetRemove.matches($0, family: row.name) } }
                        })) {
                            HStack(spacing: 6) {
                                Text(row.shown).fontWeight(row.nested ? .regular : .semibold)
                                Text(can ? "\(row.count)" : DeletePresetWords.builtIn).foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.checkbox)
                        .disabled(!can)
                        .padding(.leading, row.nested ? 16 : 0)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 200, maxHeight: 420)
            HStack {
                Spacer()
                Button(DeletePresetWords.cancel, role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(DeletePresetWords.next) { asked = presets.deletion(ticked.sorted().map { .family($0) }) }
                    .disabled(presets.deletion(ticked.sorted().map { .family($0) }) == nil)
            }
        }
        .padding(16)
        .frame(width: 420)
        .alert(asked.map(DeletePresetWords.title) ?? "", isPresented: Binding(get: { asked != nil }, set: { if !$0 { asked = nil } }), presenting: asked) { plan in
            Button(DeletePresetWords.confirm, role: .destructive) {
                Task {
                    if await presets.delete(plan) { dismiss() }
                }
            }
            Button(DeletePresetWords.cancel, role: .cancel) {}
        } message: { plan in
            Text(DeletePresetWords.message(plan))
        }
    }
}
