//
//  MaskPanel.swift
//  LightTable
//
//  Masks step 2B: the Masks panel, shown in the editing dock in place of the Develop panels while the rail's Masks is
//  chosen, as History is. The red overlay's button in the title row, Add Linear and Add Radial, the photo's masks in their
//  order (a box of fixed height, so the sliders below never move), one line that says what the panel can't do, and the
//  chosen mask's sliders, always there and dimmed when there is nothing they could adjust (docs/UI-STABILITY.md). What it
//  all does is in MaskModel.swift.
//

import LightTableKit
import SwiftUI

struct MaskPanel: View {
    let session: EditSession?
    let tool: MaskTool
    @Binding var typing: String?
    /// Load Theirs' one question, for the conflict banner (as in the Develop panels, whose place this takes).
    let confirmLoadTheirs: () async -> Bool
    var dock: DockContext?
    @State private var reorder = LiveReorderState()
    @State private var naming: (id: UInt32, text: String)?
    @FocusState private var nameFocused: Bool

    private static let rowHeight: CGFloat = 26
    /// More masks than this scroll inside the list.
    private static let listRows = 5
    /// Two lines of the note's 10 pt text.
    private static let noteHeight: CGFloat = 26
    /// What `typing` holds while a name is typed, so the loupe's keys stand back.
    private static let typingName = "mask.name"

    var body: some View {
        let ready = session?.document == nil ? nil : session
        let selected = ready.flatMap { tool.selected(in: $0) }
        VStack(alignment: .leading, spacing: EditPanel.editBoxSpacing) {
            title(ready, selected: selected)
            Text(MaskWords.hint)
                .font(.system(size: 10))
                .foregroundStyle(Color.white.opacity(0.4))
                .lineLimit(1)
            if let session, let banner = EditPanel.banner(session.saving) {
                EditBanner(banner: banner, keepMine: { Task { await session.keepMine() } },
                           loadTheirs: { Task { if await confirmLoadTheirs() { await session.loadTheirs() } } })
            }
            Divider().overlay(Theme.panelRule())
            // One scroller for all of it: the dock's place can be short, with other panels above.
            ScrollView {
                VStack(alignment: .leading, spacing: EditPanel.editBoxSpacing) {
                    HStack(spacing: 6) {
                        addButton(MaskWords.addLinear, MaskWords.addLinearHelp, .linear, ready)
                        addButton(MaskWords.addRadial, MaskWords.addRadialHelp, .radial, ready)
                        Spacer(minLength: 0)
                    }
                    .frame(height: 24)
                    list(ready, selected: selected)
                    Text(note(ready, selected: selected))
                        .font(.system(size: 10))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, minHeight: Self.noteHeight, maxHeight: Self.noteHeight, alignment: .topLeading)
                    sliders(ready, enabled: selected?.isEditable == true)
                }
                .padding(.trailing, ChromeStyle.scrollerGutter)
                .panelScrollers()
            }
            .scrollIndicators(.automatic)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // A number or a name being typed belongs to the mask it was begun on.
        .onChange(of: selected?.id) { if typing?.hasPrefix(MaskSliders.prefix) == true { typing = nil } }
        .onChange(of: typing) { _, now in if now != Self.typingName { naming = nil } }
        .onDisappear { if typing?.hasPrefix(MaskSliders.prefix) == true { typing = nil } }
        .navigationTag("originalLoupe.maskPanel")
    }

    private func title(_ session: EditSession?, selected: PhotoMask?) -> some View {
        HStack(spacing: 6) {
            if let dock { DockGrip(panel: .edit, context: dock) }
            Text(MaskWords.title).panelTitleStyle()
            Spacer(minLength: 0)
            overlayButton(session, selected: selected)
            if let dock { DockMoveMenu(panel: .edit, context: dock) }
        }
        .controlSize(.small)
        .focusable(false)
        .frame(height: EditPanel.editTitleRowHeight)
    }

    private func addButton(_ words: String, _ help: String, _ shape: MaskPlace.Shape, _ session: EditSession?) -> some View {
        Toggle(words, isOn: Binding(get: { tool.drawing == shape }, set: { _ in if let session { tool.arm(shape, in: session) } }))
            .toggleStyle(.button)
            .controlSize(.small)
            .disabled(session == nil)
            .focusable(false)
            .hoverMessage(help)
    }

    private func overlayButton(_ session: EditSession?, selected: PhotoMask?) -> some View {
        Toggle(isOn: Binding(get: { tool.showsOverlay && selected != nil }, set: { _ in if let session { tool.toggleOverlay(in: session) } })) {
            Text(MaskWords.overlay).font(.system(size: 11)).lineLimit(1).fixedSize()
        }
        .toggleStyle(.button)
        .tint(.red)
        .controlSize(.small)
        .disabled(selected == nil)
        .focusable(false)
        .hoverMessage(MaskWords.overlayHelp)
    }

    /// Why a name can't be used, the last failure, or what the sliders are waiting for.
    private func note(_ session: EditSession?, selected: PhotoMask?) -> String {
        if session == nil { return MaskWords.unavailable }
        if let naming, let refusal = MaskNames.refusal(naming.text) { return refusal }
        if let notice = tool.notice { return notice }
        if let shape = tool.drawing { return MaskWords.draw(shape) }
        return selected.map { $0.isEditable ? " " : MaskWords.brush } ?? MaskWords.choose
    }

    // MARK: The list

    private func list(_ session: EditSession?, selected: PhotoMask?) -> some View {
        let masks = session?.masks.listed ?? []
        return ScrollView {
            VStack(spacing: 0) {
                if masks.isEmpty {
                    Text(MaskWords.empty)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.5))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                if let session {
                    ForEach(masks) { mask in
                        maskRow(mask, chosen: mask.id == selected?.id, ids: masks.map { String($0.id) }, session: session)
                            .liveReorderRow(reorder, id: String(mask.id))
                    }
                }
            }
        }
        .scrollDisabled(masks.count <= Self.listRows)
        .frame(height: CGFloat(Self.listRows) * Self.rowHeight)
        .background(Theme.panelRule(0.04), in: RoundedRectangle(cornerRadius: ChromeStyle.corner, style: .continuous))
    }

    private func maskRow(_ mask: PhotoMask, chosen: Bool, ids: [String], session: EditSession) -> some View {
        HStack(spacing: 6) {
            Image(systemName: mask.kind.symbol).font(.system(size: 11)).frame(width: 16)
                .foregroundStyle(Color.white.opacity(0.6))
                .accessibilityLabel(MaskWords.kind(mask.kind))
            if naming?.id == mask.id, typing == Self.typingName { nameField(mask, session) } else { nameButton(mask, chosen: chosen, session) }
            // Its place is kept, so the eyes stay in one column.
            Image(systemName: "circle.lefthalf.filled").font(.system(size: 9))
                .foregroundStyle(Color.white.opacity(0.5))
                .opacity(mask.invert ? 1 : 0)
                .accessibilityLabel(MaskWords.inverted)
                .accessibilityHidden(!mask.invert)
            Button { tool.setVisible(mask.id, !mask.visible, in: session) } label: {
                Image(systemName: mask.visible ? "eye" : "eye.slash").font(.system(size: 10))
                    .foregroundStyle(Color.white.opacity(mask.visible ? 0.6 : 0.35))
                    .frame(width: 18, height: Self.rowHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .hoverMessage(mask.visible ? MaskWords.hideHelp : MaskWords.showHelp)
            .accessibilityLabel("\(mask.visible ? MaskWords.hide : MaskWords.show): \(mask.name)")
            Menu { actions(mask, session) } label: { Image(systemName: "ellipsis").font(.system(size: 9)) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .hoverMessage(mask.isEditable ? MaskWords.actionsHelp : MaskWords.brushActionsHelp)
                .accessibilityLabel("\(MaskWords.actionsHelp): \(mask.name)")
            grip(mask, ids: ids, session: session)
        }
        .padding(.horizontal, 6)
        .frame(height: Self.rowHeight)
        .background(Theme.panelRule(chosen ? 0.12 : 0), in: RoundedRectangle(cornerRadius: ChromeStyle.corner, style: .continuous))
        .glitchHighlight(chosen)
        .contextMenu { actions(mask, session) }
    }

    private func nameButton(_ mask: PhotoMask, chosen: Bool, _ session: EditSession) -> some View {
        Button { tool.select(mask.id, in: session) } label: {
            Text(mask.name)
                .font(.system(size: 11, weight: chosen ? .semibold : .regular))
                .foregroundStyle(Color.white.opacity(mask.visible ? 0.9 : 0.45))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func nameField(_ mask: PhotoMask, _ session: EditSession) -> some View {
        TextField("", text: Binding(get: { naming?.text ?? "" }, set: { naming?.text = $0 }))
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 11))
            .focused($nameFocused)
            .onAppear { DispatchQueue.main.async { nameFocused = true } }
            // A name that can't be used stays in the field, its reason below the list.
            .onSubmit { if let naming, tool.rename(mask.id, to: naming.text, in: session) { typing = nil } }
            .onExitCommand { typing = nil }
            .onChange(of: nameFocused) { _, focused in
                guard !focused, typing == Self.typingName, let naming, naming.id == mask.id else { return }
                tool.rename(mask.id, to: naming.text, in: session)
                typing = nil
            }
            .accessibilityLabel(MaskWords.rename)
    }

    /// Dodge and Burn keep the grip's place empty: they stay where they are.
    @ViewBuilder
    private func grip(_ mask: PhotoMask, ids: [String], session: EditSession) -> some View {
        let image = Image(systemName: "line.3.horizontal").font(.system(size: 9)).foregroundStyle(Color.white.opacity(0.35))
            .frame(width: 14, height: Self.rowHeight).contentShape(Rectangle())
        if mask.isEditable {
            image
                .liveReorderGrip(reorder, id: String(mask.id), ids: ids) { _, to in
                    if let target = UInt32(ids[to]) { tool.move(mask.id, onto: target, in: session) }
                }
                .hoverMessage(MaskWords.dragHelp)
                .accessibilityHidden(true)
        } else { image.hidden() }
    }

    @ViewBuilder
    private func actions(_ mask: PhotoMask, _ session: EditSession) -> some View {
        if mask.isEditable {
            Button(MaskWords.rename) {
                tool.select(mask.id, in: session)
                // A turn later: choosing the mask puts away what was being typed.
                DispatchQueue.main.async { (naming, typing) = ((mask.id, mask.name), Self.typingName) }
            }
            Button(MaskWords.invert) { tool.invert(mask.id, in: session) }
            Button(MaskWords.duplicate) { tool.duplicate(mask.id, in: session) }
            Divider()
            moveButton(MaskWords.moveUp, mask, by: -1, session)
            moveButton(MaskWords.moveDown, mask, by: 1, session)
            Divider()
        }
        Button(MaskWords.delete, role: .destructive) { tool.delete(mask.id, in: session) }
    }

    private func moveButton(_ words: String, _ mask: PhotoMask, by step: Int, _ session: EditSession) -> some View {
        let target = session.masks.neighbour(of: mask.id, by: step)
        return Button(words) { if let target { tool.move(mask.id, onto: target, in: session) } }.disabled(target == nil)
    }

    // MARK: Sliders

    private func sliders(_ session: EditSession?, enabled: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(MaskSliders.groups, id: \.title) { group in
                groupHeading(group.title)
                    .frame(maxWidth: .infinity, minHeight: ChromeStyle.groupHeadingHeight, alignment: .bottomLeading)
                ForEach(group.controls, id: \.id) { row($0, session) }
            }
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.6)
    }

    private func row(_ control: Control, _ session: EditSession?) -> some View {
        let value = session.map { tool.value(control, in: $0) } ?? control.defaultValue
        return ControlSliderRow(control: control, value: value, changed: value != control.defaultValue, typing: $typing,
                                set: { new, dragging in if let session { tool.set(control, to: new, dragging: dragging, in: session) } },
                                endDrag: { if let session { tool.endDrag(in: session) } },
                                reset: { if let session { tool.reset(control, in: session) } })
    }
}
