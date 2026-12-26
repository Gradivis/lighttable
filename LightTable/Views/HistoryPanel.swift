//
//  HistoryPanel.swift
//  LightTable
//
//  H1: the History panel, shown in the editing dock in place of the Develop panels while the rail's History is chosen.
//  Every step of the photo's edit history, newest on top: the current one highlighted, the ones redo would bring
//  dimmed. A click goes to that step (EditSession.jump(to:)); nothing is dropped, so a later step is one click away
//  again. The rows and their words are in EditHistorySteps.swift. HIST2c: with a saved history the rows carry their own
//  kinds' labels, the Original is a fixed bottom row, a history left as it is says why, and going back past a change
//  made outside LightTable asks once (HistoryJump).
//

import LightTableKit
import SwiftUI

struct HistoryPanel: View {
    let session: EditSession?
    let catalogue: ControlCatalogue?
    /// PNL1: shown in the Edit panel's place, so it carries the dock's grip and move menu too.
    var dock: DockContext?
    @State private var cursor: Int?
    @State private var hovered: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: EditPanel.editBoxSpacing) {
            // Undo and Redo stay here too while the Develop panels are hidden; ⌘Z and ⇧⌘Z reach them by Edit › Undo.
            HStack(spacing: 6) {
                if let dock { DockGrip(panel: .edit, context: dock) }
                Text(HistoryWords.title).font(.system(size: ChromeStyle.panelTitleSize, weight: .semibold))
                Spacer(minLength: 0)
                Button { session?.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .disabled(session?.canUndo != true)
                    .hoverMessage(EditWords.undoHelp)
                    .accessibilityLabel(EditWords.undo)
                Button { session?.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .disabled(session?.canRedo != true)
                    .hoverMessage(EditWords.redoHelp)
                    .accessibilityLabel(EditWords.redo)
                if let dock { DockMoveMenu(panel: .edit, context: dock) }
            }
            .controlSize(.small)
            .focusable(false)
            .frame(height: EditPanel.editTitleRowHeight)
            Text(HistoryWords.hint)
                .font(.system(size: 10))
                .foregroundStyle(Color.white.opacity(0.4))
                .lineLimit(1)
            Divider().overlay(Theme.panelRule())
            if let session {
                let content = HistoryPanelContent(session, catalogue: catalogue)
                if let refusal = content.refusal {
                    Text(refusal)
                        .font(.system(size: 10))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if content.rows.isEmpty {
                    emptyLine
                } else {
                    ScrollView {
                        VStack(spacing: 1) {
                            ForEach(content.rows) { step in row(step, session: session) }
                        }
                        .padding(.trailing, ChromeStyle.scrollerGutter)
                        .panelScrollers()
                    }
                    .scrollIndicators(.automatic)
                }
                // HIST2c: the untouched RAW, fixed at the foot and always clickable (later steps stay for Redo).
                if let original = content.original {
                    Divider().overlay(Theme.panelRule())
                    row(original, session: session)
                        .padding(.trailing, 6)
                        .navigationTag("originalLoupe.historyOriginal")
                }
            } else {
                emptyLine
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.upArrow) { moveCursor(up: true) }
        .onKeyPress(.downArrow) { moveCursor(up: false) }
        .onKeyPress(.return) {
            guard let session, let cursor, cursor != session.history.currentIndex else { return .ignored }
            go(to: cursor, in: session)
            return .handled
        }
        .navigationTag("originalLoupe.historyPanel")
    }

    @ViewBuilder
    private var emptyLine: some View {
        Text(HistoryWords.empty)
            .font(.system(size: 11))
            .foregroundStyle(Color.white.opacity(0.5))
            .padding(.top, 4)
        Spacer(minLength: 0)
    }

    private func go(to step: Int, in session: EditSession) {
        Task {
            await HistoryJump.shared.go(to: step, in: session) {
                await EditPrompt.ask(HistoryWords.outsideTitle, HistoryWords.outsideMessage, HistoryWords.outsideGoBack)
            }
        }
    }

    private func moveCursor(up: Bool) -> KeyPress.Result {
        guard let session, !HistorySteps.isEmpty(session.history.steps) else { return .ignored }
        cursor = HistoryCursor.moved(cursor, current: session.history.currentIndex, up: up, count: session.history.steps.count)
        return .handled
    }

    private func row(_ step: HistoryStep, session: EditSession) -> some View {
        let current = step.place == .current
        let fill = current ? 0.12 : hovered == step.index ? 0.06 : 0
        return Button { go(to: step.index, in: session) } label: {
            HStack(spacing: 6) {
                Text(step.label)
                    .font(.system(size: 11, weight: current ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(step.ordinal)
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.4))
            }
            .padding(.horizontal, 6)
            .frame(height: 22)
            .background(Theme.panelRule(fill), in: RoundedRectangle(cornerRadius: ChromeStyle.corner, style: .continuous))
            .overlay {
                if cursor == step.index {
                    RoundedRectangle(cornerRadius: ChromeStyle.corner, style: .continuous)
                        .strokeBorder(Theme.panelRule(0.3), lineWidth: 1)
                }
            }
            .glitchHighlight(current)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { inside in
            if inside { hovered = step.index } else if hovered == step.index { hovered = nil }
        }
        .foregroundStyle(Color.white.opacity(step.place == .future ? 0.4 : 0.9))
        .hoverMessage(step.index == 0 && session.originalState != nil && !current ? HistoryWords.originalHelp : HistoryWords.help(step))
        .accessibilityLabel(HistoryWords.accessibility(step))
        .accessibilityAddTraits(current ? .isSelected : [])
    }
}
