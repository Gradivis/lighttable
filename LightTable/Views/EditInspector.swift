//
//  EditInspector.swift
//  LightTable
//
//  S3a step 4, dock slice: the editing panel of the originals loupe. PNL1 (2026-11-30): it is one
//  dockable panel (DockSidebar.swift), in either sidebar, sharing the height with the panels beside it; the Presets box
//  (PresetsView) is a panel of its own. Here: its title row with Undo and Redo (⌘Z, ⇧⌘Z) and the dock's grip and move
//  menu, the saving line, the one banner row, then Lightroom Classic's Develop panels (LightroomLayout; Basic open to
//  begin with), each with Reset and small headings inside; or History in their place. It never folds away.
//  Every change goes to the original's EditSession; the logic and the words are in EditPanel.swift.
//

import LightTableKit
import SwiftUI

struct EditInspector: View {
    let editor: LoupeEditor
    @Binding var typing: String?
    /// Load Theirs' one question; true to go ahead.
    let confirmLoadTheirs: () async -> Bool
    /// PNL1: the dock's grip and move menu for the title row; nil outside a dock.
    var dock: DockContext?
    @State private var sectionReorder = LiveReorderState()
    @State private var itemReorder = LiveReorderState()
    @State private var favouriteReorder = LiveReorderState()
    @State private var mixerColour = MixerColourPicker.defaultColour
    @State private var curveDriver = ToneCurveDriver()
    /// DF1: whether an AI Defringe model is installed (nil until asked).
    @State private var aiDefringe: AIDefringeStatus?
    /// FB3: the snapshot ⇧⌘C took, while the Copy Settings sheet asks which groups.
    @State private var copying: EditClipboard?
    private var copyPaste: EditCopyPaste { .shared }

    var body: some View {
        let session = editor.session
        let editing = editor.phase == .editing ? session : nil
        Group {
            switch editor.dockView {
            case .history: HistoryPanel(session: editing, catalogue: editor.catalogue, dock: dock)
            case .masks: MaskPanel(session: editing, tool: editor.maskTool, typing: $typing, confirmLoadTheirs: confirmLoadTheirs, dock: dock)
            case .develop: editBox(session, editing: editing)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .navigationTag("originalLoupe.editPanel")
        .sheet(isPresented: Binding(get: { copying != nil }, set: { if !$0 { copying = nil } })) {
            if let snapshot = copying, let catalogue = editor.catalogue {
                let groups = EditCopyGroups.groups(for: catalogue)
                CopySettingsSheet(groups: groups, unavailable: snapshot.unavailable,
                                  selection: copyPaste.lastSelection(groups, unavailable: snapshot.unavailable),
                                  copy: { ticked in
                                      copyPaste.copy(snapshot, ticked: ticked, groups: groups)
                                      copying = nil
                                  },
                                  cancel: { copying = nil })
            }
        }
        .sheet(isPresented: Binding(get: { editor.presets.saveAsked }, set: { editor.presets.saveAsked = $0 })) {
            if let editing, let catalogue = editor.catalogue { savePresetSheet(editing, catalogue: catalogue) }
        }
        .focusedSceneValue(\.savePresetCommand, editing?.document == nil ? nil : SavePresetCommand { editor.presets.saveAsked = true })
    }

    /// PRE1a, SP-SAVE: Save Current Edit as Preset, with the ticks it had last time (its own defaults the first time).
    private func savePresetSheet(_ session: EditSession, catalogue: ControlCatalogue) -> some View {
        let groups = EditCopyGroups.groups(for: catalogue)
        let store = PreferencesStore.shared
        let presets = editor.presets
        let families = presets.saveFamilies
        return SavePresetSheet(groups: groups, unavailable: [],
                               families: families,
                               placeholder: SavePresetWords.namePlaceholder(session.original),
                               selection: EditCopyGroups.load(groups: groups, from: store, key: EditCopyGroups.presetPreferencesKey),
                               family: presets.category.flatMap { families.contains($0) ? $0 : nil } ?? families[0],
                               taken: { presets.clash($0) != nil },
                               save: { name, family, ticked in
                                   do {
                                       try await presets.save(from: session, name: name, family: family, ticked: ticked)
                                       EditCopyGroups.save(ticked, groups: groups, to: store, key: EditCopyGroups.presetPreferencesKey)
                                       presets.saveAsked = false
                                       return nil
                                   } catch let failure as EditPresetWriter.Failure {
                                       return failure
                                   } catch {
                                       return .cannotWrite(BatchPaste.words(error))
                                   }
                               },
                               cancel: { presets.saveAsked = false })
    }

    /// ⇧⌘C: the snapshot is taken at the press, then the sheet asks which groups.
    private func startCopy(_ session: EditSession) {
        Task { copying = try? await session.copySnapshot() }
    }

    /// Flat and a shade lighter than the loupe's backdrop, so the dock reads as part of the window.
    static var background: Color { Theme.editPanel }

    /// Shows or hides the drag handles (this session only).
    private var reorderToggle: some View {
        let help = editor.reordering ? EditWords.reorderDoneHelp : EditWords.reorderHelp
        return Button { editor.reordering.toggle() } label: { Image(systemName: "slider.horizontal.below.square.filled.and.square") }
            .foregroundStyle(editor.reordering ? Color.accentColor : Color.primary)
            .hoverMessage(help)
            .accessibilityLabel(help)
            .accessibilityAddTraits(editor.reordering ? .isSelected : [])
    }

    /// ⇧⌘C and ⇧⌘V; their visible buttons are at the foot of the Presets box, which may be closed.
    private func copyPasteKeys(_ editing: EditSession?) -> some View {
        Group {
            Button(EditWords.copySettings) { if let editing { startCopy(editing) } }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(editing == nil)
            // PRE1a: with several photos checked in the filmstrip, this one among them, the paste goes to all of them.
            Button(EditWords.pasteSettings) { if let editing, editor.pasteToMany?() != true { Task { _ = try? await copyPaste.paste(into: editing) } } }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(editing == nil || !copyPaste.canPaste)
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func editBox(_ session: EditSession?, editing: EditSession?) -> some View {
        VStack(alignment: .leading, spacing: EditPanel.editBoxSpacing) {
            HStack(spacing: 6) {
                if let dock { DockGrip(panel: .edit, context: dock) }
                Text(EditWords.title).panelTitleStyle()
                Spacer(minLength: 0)
                // Left of the right-aligned icons, so its coming and going moves none of them.
                if let editing, editing.needsProcessUpdate {
                    Button { Task { _ = try? await editing.updateProcess() } } label: { Image(systemName: "exclamationmark.triangle") }
                        .hoverMessage(EditWords.updateProcessHelp)
                        .accessibilityLabel(EditWords.updateProcess)
                }
                // The reorder switch now lives on the right rail under History; `reorderToggle` is kept.
                if let dock { DockMoveMenu(panel: .edit, context: dock) }
            }
            .controlSize(.small)
            .focusable(false)
            .frame(height: EditPanel.editTitleRowHeight)
            .background { copyPasteKeys(editing) }
            Text(EditWords.resetHint)
                .font(.system(size: 10))
                .foregroundStyle(Color.white.opacity(0.4))
                .lineLimit(1)
            if let banner = session.flatMap({ EditPanel.banner($0.saving) }) {
                EditBanner(banner: banner,
                           keepMine: { Task { await session?.keepMine() } },
                           loadTheirs: { Task { if await confirmLoadTheirs() { await session?.loadTheirs() } } })
            }
            Divider().overlay(Theme.panelRule())
            if let editing, let catalogue = editor.catalogue {
                ScrollView {
                    VStack(alignment: .leading, spacing: ChromeStyle.sectionSpacing) {
                        // Drawn only once something is starred: its appearance shifts the panels below it, on purpose.
                        if let favourites = editor.favouritesPanel {
                            group(favourites, catalogue: catalogue, session: editing, inFavourites: true)
                        }
                        // A rule above every section's title, folded or not, closing the open one above. The first
                        // has the title row's divider already.
                        ForEach(Array(editor.orderedPanels(for: catalogue).enumerated()), id: \.element.id) { index, panel in
                            if index > 0 || editor.favouritesPanel != nil { FaintRule() }
                            group(panel, catalogue: catalogue, session: editing)
                        }
                    }
                    .padding(.trailing, ChromeStyle.scrollerGutter)
                    .panelScrollers()
                }
                .scrollIndicators(.automatic)
            } else {
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// EYE1: favouriting is a right-click on a panel's header or a group's heading (the star gave its place to the eye).
    @ViewBuilder
    private func favouriteMenu(_ starred: Bool, toggle: @escaping () -> Void) -> some View {
        Button(starred ? EditWords.removeFavourite : EditWords.addFavourite, action: toggle)
    }

    /// EYE1: shows or hides the panel's adjustments on the photo; nil (no eye) for a panel that is not an engine section.
    @ViewBuilder
    private func eye(_ panel: LightroomLayout.Panel, session: EditSession) -> some View {
        if let section = SectionEye.section(forPanel: panel.id), let on = session.sectionOn(section) {
            Button { Task { _ = try? await session.setSection(section, on: !on) } } label: {
                Image(systemName: on ? "eye" : "eye.slash")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.white.opacity(on ? 0.6 : 0.35))
                    .frame(width: 16)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .hoverMessage(on ? EditWords.hideSectionHelp : EditWords.showSectionHelp)
            .accessibilityLabel("\(on ? EditWords.hideSection : EditWords.showSection): \(panel.title)")
        }
    }

    @ViewBuilder
    private func moveButtons(_ key: String) -> some View {
        Button(EditWords.moveUp) { editor.moveFavourite(key, by: -1) }
        Button(EditWords.moveDown) { editor.moveFavourite(key, by: 1) }
    }

    private func heading(_ part: LightroomLayout.Group, inFavourites: Bool, centred: Bool = false) -> some View {
        HStack(spacing: 4) {
            if centred { Spacer(minLength: 0) }
            groupHeading(part.title)
            Spacer(minLength: 0)
            if inFavourites {
                Image(systemName: "line.3.horizontal").font(.system(size: 9)).foregroundStyle(Color.white.opacity(0.35))
                    .liveReorderGrip(favouriteReorder, id: part.key, ids: favouriteKeys) { from, to in
                        editor.moveFavourite(favouriteKeys[from], onto: favouriteKeys[to])
                    }
                    .hoverMessage(EditWords.dragHelp)
                    .accessibilityLabel("\(EditWords.dragHelp): \(part.title)")
                Menu { moveButtons(part.key) } label: { Image(systemName: "ellipsis").font(.system(size: 9)) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .hoverMessage(EditWords.moveHelp)
                    .accessibilityLabel("\(EditWords.moveHelp): \(part.title)")
            }
        }
        .frame(height: ChromeStyle.groupHeadingHeight, alignment: .bottom)
        .contentShape(Rectangle())
        .contextMenu {
            favouriteMenu(editor.favourites.isStarred(part.key)) { editor.toggleFavourite(group: part.key) }
            if inFavourites { moveButtons(part.key) }
        }
    }

    private var favouriteKeys: [String] { editor.favouritesPanel?.groups.map(\.key) ?? [] }

    private func displayedIDs(_ part: LightroomLayout.Group, panel: LightroomLayout.Panel, inFavourites: Bool) -> [String] {
        panel.id == "colorMixer" && !inFavourites ? MixerColourPicker.shownIDs(part.ids, selected: mixerColour) : part.ids
    }

    /// The grading wheels stand in for the four zone groups; Blending and Balance stay as rows.
    private func visibleGroups(_ panel: LightroomLayout.Panel, inFavourites: Bool) -> [LightroomLayout.Group] {
        guard panel.id == "colorGrading", !inFavourites else { return panel.groups }
        return panel.groups.filter { !$0.ids.allSatisfy(GradingWheel.wheelIDs.contains) }
    }

    /// Two rows of two when the panel is wide enough for them, else one column.
    private func gradingWheels(catalogue: ControlCatalogue, session: EditSession) -> some View {
        let zones = GradingWheel.zones
        return ViewThatFits(in: .horizontal) {
            VStack(spacing: 2) {
                ForEach([Array(zones.prefix(2)), Array(zones.dropFirst(2))], id: \.self) { pair in
                    HStack(spacing: 4) {
                        ForEach(pair, id: \.self) { gradingWheel($0, catalogue: catalogue, session: session) }
                    }
                }
            }
            VStack(spacing: 2) {
                ForEach(zones, id: \.self) { gradingWheel($0, catalogue: catalogue, session: session) }
            }
        }
    }

    @ViewBuilder
    private func gradingWheel(_ zone: String, catalogue: ControlCatalogue, session: EditSession) -> some View {
        let ids = GradingWheel.controlIDs(for: zone)
        if let hue = catalogue[ids[0]], let sat = catalogue[ids[1]], let lum = catalogue[ids[2]] {
            GradingWheelView(
                title: GradingWheel.title(zone),
                hue: session.edits.value(hue), sat: session.edits.value(sat), lum: session.edits.value(lum),
                edited: [hue, sat, lum].contains { !session.edits.isAtDefault($0) },
                setHueSat: { newHue, newSat, dragging in
                    let change: (inout EditSettings) -> Void = { $0.set(hue, to: newHue); $0.set(sat, to: newSat) }
                    if dragging { session.edit(gesture: "grading.\(zone).wheel", change) } else {
                        session.endGesture()
                        session.edit(change)
                    }
                },
                setLum: { value, dragging in
                    if dragging { session.edit(gesture: lum.id) { $0.set(lum, to: value) } } else {
                        session.endGesture()
                        session.edit { $0.set(lum, to: value) }
                    }
                },
                endDrag: { session.endGesture() },
                reset: {
                    session.endGesture()
                    session.edit { $0.resetToDefault(ids: [hue.id, sat.id], in: catalogue) }
                })
        }
    }

    private func toneCurveEditor(session: EditSession) -> some View {
        ToneCurveView(
            curve: { channel in curveDriver.pending[channel] ?? ToneCurve.parse(document: session.document, channel: channel) },
            set: { channel, curve, dragging in curveDriver.send(channel, curve, dragging: dragging, session: session) },
            reset: { channel in curveDriver.send(channel, ToneCurve(), dragging: false, session: session) })
    }

    private func shownIDs(_ part: LightroomLayout.Group, in catalogue: ControlCatalogue) -> [String] {
        part.ids.filter { catalogue[$0] != nil }
    }

    private func group(_ panel: LightroomLayout.Panel, catalogue: ControlCatalogue, session: EditSession,
                       inFavourites: Bool = false) -> some View {
        let controlsChanged = panel.ids.contains { id in catalogue[id].map { !session.edits.isAtDefault($0) } ?? false }
        let changed = LightroomLayout.hasEditsToReset(panelID: panel.id, controlsChanged: controlsChanged, document: session.document)
        // EYE1: a hidden section's values stay, dimmed; moving one shows the section again.
        let hidden = SectionEye.section(forPanel: panel.id).flatMap { session.sectionOn($0) } == false
        return DisclosureGroup(isExpanded: Binding(get: { editor.expanded.contains(panel.id) },
                                                   set: { if $0 { editor.expanded.insert(panel.id) } else { editor.expanded.remove(panel.id) } })) {
            VStack(alignment: .leading, spacing: 2) {
                if panel.id == "colorMixer", !inFavourites {
                    MixerRingRow(selected: $mixerColour) { colour in
                        MixerColourPicker.hasEdits(colour) { id in catalogue[id].map { session.edits.isAtDefault($0) } ?? true }
                    }
                }
                if panel.id == "colorGrading", !inFavourites {
                    gradingWheels(catalogue: catalogue, session: session)
                }
                if panel.id == "toneCurve", !inFavourites {
                    toneCurveEditor(session: session)
                }
                ForEach(Array(visibleGroups(panel, inFavourites: inFavourites).enumerated()), id: \.element.key) { groupIndex, part in
                    VStack(alignment: .leading, spacing: 2) {
                    if !inFavourites, BasicSliderStyle.rulesAboveGroup(panelID: panel.id, index: groupIndex) {
                        FaintRule().padding(.top, ChromeStyle.dividerSpaceAbove).padding(.bottom, ChromeStyle.dividerSpaceBelow)
                    }
                    if part.key == LightroomLayout.classicGrainKey, !inFavourites {
                        FilmGrainRowView(session: session)
                    }
                    if !part.title.isEmpty {
                        heading(part, inFavourites: inFavourites, centred: !inFavourites && BasicSliderStyle.centresTitles(panelID: panel.id))
                    }
                    if part.key == LightroomLayout.classicDenoiseKey, !inFavourites {
                        SuperDenoiseRowView(row: editor.superDenoise, session: session, original: editor.original)
                    }
                    if panel.id == "lensCorrections", part.title == LightroomLayout.aiDefringeTitle, !inFavourites {
                        AIDefringeRow(session: session, status: $aiDefringe)
                    }
                    if panel.id == "lensBlur", groupIndex == 0, !inFavourites {
                        LensBlurFocusRows(session: session, tool: editor.lensBlurDepth, brush: editor.lensBlurBrush)
                    }
                    ForEach(Array(displayedIDs(part, panel: panel, inFavourites: inFavourites).compactMap { catalogue[$0] }.enumerated()), id: \.element.id) { index, control in
                        ReorderRow(reordering: editor.reordering && !inFavourites, state: itemReorder, id: control.id,
                                   ids: shownIDs(part, in: catalogue), help: EditWords.reorderItemHelp, name: control.label,
                                   moved: { from, to in
                                       let ids = shownIDs(part, in: catalogue)
                                       editor.moveControl(ids[from], onto: ids[to], group: part.key)
                                   }) {
                        row(control, session: session, typingID: LightroomLayout.typingID(control.id, panel: panel.id, inFavourites: inFavourites))
                            .disabled(control.id == AIDefringe.amountID && aiDefringe.map { !$0.available } == true && session.aiDefringeOn != true)
                            .contextMenu {
                                // A headingless group has no heading to carry its menu: its rows do.
                                if part.title.isEmpty {
                                    favouriteMenu(editor.favourites.isStarred(part.key)) { editor.toggleFavourite(group: part.key) }
                                }
                            }
                        }
                        .liveReorderRow(itemReorder, id: control.id, enabled: editor.reordering && !inFavourites)
                    }
                    if panel.id == "detail", part.title == "Noise Reduction", !inFavourites {
                        HotPixelsRow(session: session)
                    }
                    if panel.id == "lensBlur", groupIndex == 0, !inFavourites {
                        LensBlurRefineRows(session: session, tool: editor.lensBlurBrush)
                        LensBlurBokehRow(session: session)
                        LensBlurDepthViewRows(session: session, tool: editor.lensBlurDepth)
                    }
                    }
                    .liveReorderRow(favouriteReorder, id: part.key, enabled: inFavourites)
                }
            }
            .padding(.leading, 4)
            .opacity(hidden && !inFavourites ? 0.45 : 1)
        } label: {
            ReorderRow(reordering: editor.reordering && !inFavourites, state: sectionReorder, id: panel.id,
                       ids: editor.orderedPanels(for: catalogue).map(\.id),
                       help: EditWords.reorderPanelHelp, name: panel.title,
                       moved: { from, to in
                           let ids = editor.orderedPanels(for: catalogue).map(\.id)
                           editor.moveSection(ids[from], onto: ids[to])
                       }) {
                HStack {
                    sectionTitle(panel.title, expanded: editor.expanded.contains(panel.id))
                    Spacer(minLength: 0)
                    if !inFavourites { eye(panel, session: session) }
                    Button(EditWords.resetSection) {
                        session.endGesture()
                        session.edit { $0.resetToDefault(ids: panel.ids, in: catalogue) }
                        if LightroomLayout.clearsCrop(panelID: panel.id) { Task { _ = try? await session.resetCrop() } }
                        if LightroomLayout.clearsPointCurves(panelID: panel.id) {
                            Task { _ = try? await session.perform("curve.reset", params: ToneCurve.resetPointCurvesParams) }
                        }
                    }
                        .quietResetStyle()
                        .disabled(!changed)
                        .focusable(false)
                        .hoverMessage(EditWords.resetSectionHelp)
                }
                .frame(height: ChromeStyle.sectionHeaderHeight)
                .contentShape(Rectangle())
                // DisclosureGroup on the Mac toggles only from its chevron. The eye and Reset keep their own clicks.
                .onTapGesture { editor.expanded.formSymmetricDifference([panel.id]) }
                .contextMenu {
                    if !inFavourites {
                        favouriteMenu(editor.favourites.isStarred(panel)) { editor.toggleFavourite(panel: panel) }
                    }
                }
            }
        }
        .focusable(false)
        .liveReorderRow(sectionReorder, id: panel.id, enabled: editor.reordering && !inFavourites)
    }

    private func row(_ control: Control, session: EditSession, typingID: String?) -> some View {
        // Under the Denoise heading its "Amount" would read as Neural Denoise's, so the row is named.
        var shown = control
        if control.id == DenoiseWords.classicID { shown.label = DenoiseWords.classic }
        return ControlSliderRow(control: shown, value: session.edits.value(control), changed: !session.edits.isAtDefault(control),
                         typing: $typing,
                         set: { value, dragging in
                             if dragging { session.edit(gesture: control.id) { $0.set(control, to: value) } } else {
                                 session.endGesture()
                                 session.edit { $0.set(control, to: value) }
                             }
                             if control.id == DenoiseWords.classicID { session.classicDenoiseMoved() }
                             if !dragging, control.id == LensBlurSubject.amountID { session.lensBlurAmountMoved() }
                             if !dragging { session.controlMovedInSection(control.id) }
                         },
                         endDrag: {
                             session.endGesture()
                             if control.id == LensBlurSubject.amountID { session.lensBlurAmountMoved() }
                             session.controlMovedInSection(control.id)
                         },
                         reset: { session.endGesture(); session.edit { $0.resetToDefault(control) } },
                         typingID: typingID)
    }
}

/// SM1: Remove Hot Pixels, the engine's on/off `detail.nr_outliers` (not a slider), under Noise Reduction. Off and
/// disabled on the CLI path, which holds no document.
private struct HotPixelsRow: View {
    let session: EditSession

    var body: some View {
        let on = session.removesHotPixels
        Toggle(EditWords.removeHotPixels, isOn: Binding(get: { on ?? false }, set: { wanted in
            Task { _ = try? await session.setRemovesHotPixels(wanted) }
        }))
        .panelSwitch()
        .font(.system(size: 11))
        .foregroundStyle(Color.white.opacity(on == true ? 1 : 0.7))
        .disabled(on == nil)
        .padding(.vertical, 4)
        .hoverMessage(EditWords.removeHotPixelsHelp)
    }
}

/// DF1: AI Defringe's switch, the engine's per-photo `optics.ai_defringe_on`, above its Amount. Off and disabled while no
/// model is installed (a photo already switched on can still be switched off), with one line saying where a model goes.
private struct AIDefringeRow: View {
    let session: EditSession
    @Binding var status: AIDefringeStatus?

    var body: some View {
        let on = session.aiDefringeOn
        let available = status?.available ?? false
        VStack(alignment: .leading, spacing: 2) {
            Toggle(AIDefringeWords.title, isOn: Binding(get: { on ?? false }, set: { wanted in
                Task { _ = try? await session.setAIDefringe(wanted) }
            }))
            .panelSwitch()
            .font(.system(size: 11))
            .foregroundStyle(Color.white.opacity(on == true ? 1 : 0.7))
            .disabled(on == nil || (!available && on != true))
            .hoverMessage(AIDefringeWords.help)
            if let note = status?.note {
                Text(note)
                    .font(.system(size: 10))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 4)
        .task { status = await EmbeddedRenderEngine.shared?.aiDefringeStatus() }
    }
}

/// LB1: Lens Blur's Subject button, under the Focus picker: finds the photo's subject with Vision and keeps it in focus. The
/// row keeps its height whatever it says, so the sliders below never move. Disabled on the CLI path (no document).
struct LensBlurSubjectRow: View {
    let session: EditSession

    var body: some View {
        let finding = session.findingLensBlurSubject
        HStack(spacing: 8) {
            // LB4: focusing by depth, the subject's depths are kept in focus instead.
            let byDepth = LensBlurFocalRange.usesDepth(session.document)
            Button(LensBlurSubjectWords.button) {
                Task { _ = try? await (byDepth ? session.focusLensBlurDepthOnSubject() : session.findLensBlurSubject()) }
            }
                .controlSize(.small)
                .disabled(session.document == nil || finding)
                .focusable(false)
                .hoverMessage(byDepth ? LensBlurFocalRangeWords.subjectDepthHelp : LensBlurSubjectWords.help)
            Text(finding ? LensBlurSubjectWords.finding : session.lensBlurSubjectMissing ? LensBlurSubjectWords.notFound : " ")
                .font(.system(size: 10))
                .foregroundStyle(Color.white.opacity(0.55))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .frame(height: 22)
        .padding(.vertical, 4)
    }
}

/// The panel's questions (Load Theirs, the Lightroom one): a sheet on the window when there is one.
enum EditPrompt {
    @MainActor
    static func ask(_ title: String, _ message: String, _ button: String) async -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: EditWords.cancel)
        if let window = NSApp.keyWindow { return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn }
        return alert.runModal() == .alertFirstButtonReturn
    }
}
