//
//  BulkEditView.swift
//  LightTable
//
//  BE2: the photoshoot's Info panel while 2 or more photos are checked in Select Photos (BulkEditPanel). Every row has
//  its place whatever the photos hold: Mixed is said in the row, the suggestion buttons stay (dimmed with none pending),
//  and the note after a save has a fixed line at the foot.
//

import SwiftUI

struct BulkEditView: View {
    /// SELECT-FREEZE: made once, when the view first appears. `State(initialValue: BulkEditPanel(open:))` built a new
    /// panel (every selected photo's analysis read) each time the photoshoot's body ran, then threw it away.
    @State private var model: BulkEditPanel?
    let marks: Int
    let open: () -> BulkEditSession

    /// `marks` changes when the photos' marks or analysis change from elsewhere.
    init(marks: Int, open: @escaping () -> BulkEditSession) {
        self.marks = marks
        self.open = open
    }

    var body: some View {
        if let model {
            BulkEditForm(model: model, marks: marks)
        } else {
            Color.clear.frame(height: 1).onAppear { if model == nil { model = BulkEditPanel(open: open) } }
        }
    }
}

private struct BulkEditForm: View {
    @Bindable var model: BulkEditPanel
    @Environment(\.undoManager) private var undoManager
    @FocusState private var focus: Field?

    private enum Field: Hashable { case caption, keyword }

    /// Changes when the photos' marks or analysis change from elsewhere.
    let marks: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(model.count) photos selected").font(Theme.TypeScale.headline)
            Text("Changes go to every selected photo. A field you leave alone keeps each photo's own value.")
                .font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            if model.editsCaptions {
                description
                keywords
                Divider()
            }
            quality
            flags
            Divider()
            HStack {
                Button("Revert") { model.revert() }
                    .disabled(!model.hasChanges || model.busy)
                    .hoverMessage("Forget the changes not saved yet")
                Spacer()
                Button("Save") { model.save(undo: undoManager) }
                    .disabled(!model.hasChanges || model.busy)
                    .hoverMessage("Write the changed fields to every selected photo")
            }
            .controlSize(.small)
            // A fixed line, so nothing moves when a note comes or goes.
            Text(model.note ?? " ")
                .font(Theme.TypeScale.small).foregroundStyle(.orange)
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoverMessage(model.note ?? "")
        }
        .font(Theme.TypeScale.caption)
        .onChange(of: focus) { old, _ in if old == .caption { model.commitCaption() } }
        .onChange(of: marks) { if focus == nil { model.refreshIfIdle() } }
        .onAppear { BulkEditPanel.shown = model }
        .onDisappear { if BulkEditPanel.shown === model { BulkEditPanel.shown = nil } }
    }

    // MARK: Description and keywords

    private var description: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Description").foregroundStyle(.secondary)
            TextField(model.captionPlaceholder, text: $model.captionDraft, axis: .vertical)
                .lineLimit(1...6)
                .textFieldStyle(.roundedBorder)
                .focused($focus, equals: .caption)
                .onSubmit { model.commitCaption() }
            suggestionRow(.description, accept: "Use each photo's suggested description",
                          dismiss: "Dismiss each photo's suggested description")
        }
    }

    private var keywords: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Keywords").foregroundStyle(.secondary).padding(.top, 4)
            FlowLayout(spacing: 4) {
                ForEach(model.keywords, id: \.word) { chip($0) }
            }
            TextField("Add keywords (comma between them)", text: $model.keywordDraft)
                .textFieldStyle(.roundedBorder)
                .focused($focus, equals: .keyword)
                .onSubmit { model.addKeywords() }
            suggestionRow(.keywords, accept: "Add each photo's suggested keywords to it",
                          dismiss: "Dismiss each photo's suggested keywords")
        }
    }

    /// A keyword on every photo is a solid chip; on some, a dashed one with its count and a + to add it to the rest.
    private func chip(_ keyword: BulkKeyword) -> some View {
        HStack(spacing: 3) {
            Text(keyword.word)
            if keyword.partial {
                Text("\(keyword.count)/\(model.count)").foregroundStyle(.tertiary)
                symbolButton("plus", "Add \u{201C}\(keyword.word)\u{201D} to every selected photo") { model.addKeyword(keyword.word) }
            }
            symbolButton("xmark", "Take \u{201C}\(keyword.word)\u{201D} off every selected photo") { model.removeKeyword(keyword.word) }
        }
        .font(Theme.TypeScale.small)
        .padding(.leading, 6).padding(.trailing, 2).padding(.vertical, 1)
        .overlay(Capsule().strokeBorder(.secondary.opacity(keyword.partial ? 0.6 : 0.35),
                                        style: StrokeStyle(lineWidth: 1, dash: keyword.partial ? [2, 2] : [])))
    }

    private func suggestionRow(_ field: BulkSuggestionField, accept: String, dismiss: String) -> some View {
        let count = model.pendingCount(field)
        let off = count == 0 || model.busy || model.hasChanges
        return HStack(spacing: 8) {
            Text(count == 0 ? "No suggestions" : "Suggested for \(count)").foregroundStyle(.tertiary)
            Spacer(minLength: 4)
            Button("Accept") { model.answer(field, accept: true) }.disabled(off).hoverMessage(accept)
            Button("Dismiss") { model.answer(field, accept: false) }.disabled(off).hoverMessage(dismiss)
        }
        .buttonStyle(.plain)
        .font(Theme.TypeScale.small)
        .foregroundStyle(.secondary)
    }

    // MARK: Stars and flags

    private var quality: some View {
        HStack(spacing: 2) {
            Text("Quality").foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
            ForEach(1...5, id: \.self) { star in
                symbolButton(star <= (model.stars ?? 0) ? "star.fill" : "star", "\(star) of 5 on every selected photo") { model.setStars(star) }
            }
            symbolButton("xmark.circle", "No quality rating on any selected photo") { model.setStars(0) }
            Text(model.stars == nil ? BulkEditPanel.mixed : " ").foregroundStyle(.tertiary).padding(.leading, 4)
        }
    }

    private var flags: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Content flags").foregroundStyle(.secondary)
            ForEach(ContentFlag.allCases, id: \.self) { flag in
                let on = model.flag(flag)
                Button { model.toggle(flag) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: on == nil ? "minus.square" : on == true ? "checkmark.square" : "square")
                        Text(flag.label)
                        Text(on == nil ? BulkEditPanel.mixed : " ").foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverMessage(on == true ? "Clear \(flag.label) on every selected photo" : "Mark \(flag.label) on every selected photo")
            }
        }
    }

    private func symbolButton(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).frame(width: 16, height: 16).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .hoverMessage(help)
    }
}
