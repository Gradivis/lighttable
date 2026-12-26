//
//  CaptionEditor.swift
//  LightTable
//
//  AN1: a final's analysis (description and keywords) at the top of the Photo panel's Info,
//  editable. What the user types is saved as his (Return, or leaving the field), in the photoshoot's analysis.json (CAP1),
//  and no later run writes over it.
//  SG2: under each field with a pending suggestion, a quiet Suggested row: ✓ accepts it, Edit opens
//  the field prefilled (saving counts as accepting), × dismisses it; keywords as chips, each with ✓ and ×, and Accept all.
//  An answered row keeps its place with its answer until another photo is shown, so nothing below it moves.
//

import SwiftUI

struct CaptionEditor: View {
    let url: URL
    let typing: Binding<String?>
    @State private var captions = FinalsCaptions.shared
    @State private var caption = Caption()
    @State private var description = ""
    @State private var keywords = ""
    @State private var problem: String?
    @FocusState private var focus: Field?
    /// SG2: the rows shown for `rowsFor`, answered ones kept in place.
    @State private var rows: Suggestions?
    @State private var rowsFor: URL?
    /// SG2: fields opened from their suggestion with Edit; saving them answers it.
    @State private var fromSuggestion: Set<Field> = []

    private enum Field: Hashable { case description, keywords }
    static let typingID = "caption"
    private static let actionSlot: CGFloat = 86

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            label("Description", source: caption.descriptionSource)
            TextField("No description yet", text: $description, axis: .vertical)
                .lineLimit(1...6)
                .focused($focus, equals: .description)
                .onSubmit { save(.description) }
            if let suggestion = rows?.description { descriptionRow(suggestion) }
            label("Keywords", source: caption.keywordsSource).padding(.top, 4)
            TextField("No keywords yet (comma between them)", text: $keywords, axis: .vertical)
                .lineLimit(1...4)
                .focused($focus, equals: .keywords)
                .onSubmit { save(.keywords) }
            if let words = rows?.keywords, !words.isEmpty { keywordsRow(words) }
            if let problem {
                Text(problem).font(.system(size: 10.5)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        .textFieldStyle(.plain)
        .font(.system(size: 11))
        .foregroundStyle(.white.opacity(0.85))
        .task(id: url) { load() }
        .onChange(of: captions.revision) { if focus == nil { load() } }
        .onChange(of: focus) { old, new in
            if let old, old != new { save(old) }
            typing.wrappedValue = new != nil ? Self.typingID : (typing.wrappedValue == Self.typingID ? nil : typing.wrappedValue)
        }
        .onDisappear { if let focus { save(focus) } }
    }

    private func label(_ title: String, source: Caption.Source?) -> some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(.white.opacity(0.45))
            if source == .generated {
                Text("Written by LightTable").font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.3))
                    .hoverMessage("Apple's on-device model wrote this from what it saw in the photo. Change it and it is yours: no later run writes over it.")
            }
        }
    }

    // MARK: SG2 Suggested rows

    private var actions: SuggestionActions { SuggestionActions(captions: captions, url: url) }

    private func descriptionRow(_ suggestion: Suggested<String>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                suggestedLabel
                Spacer(minLength: 4)
                answerSlot(suggestion.state) {
                    symbolButton("checkmark", "Use this description as it is") { run { try actions.accept(.description) } }
                    textButton("Edit", "Open the description with this suggestion in it; saving it uses your version") {
                        fromSuggestion.insert(.description)
                        description = suggestion.value
                        focus = .description
                    }
                    symbolButton("xmark", "Dismiss this suggestion; it is not offered again") { run { try actions.dismiss(.description) } }
                }
            }
            Text(suggestion.value)
                .italic()
                .foregroundStyle(.white.opacity(suggestion.state == .suggested ? 0.55 : 0.3))
                .strikethrough(suggestion.state == .dismissed, color: .white.opacity(0.3))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .font(.system(size: 10.5))
        .padding(.top, 2)
    }

    private func keywordsRow(_ words: [Suggested<String>]) -> some View {
        let pending = words.filter { $0.state == .suggested }.map(\.value)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                suggestedLabel
                Spacer(minLength: 4)
                answerSlot(pending.isEmpty ? .accepted : .suggested, answered: "Answered") {
                    textButton("Accept all", "Add every suggested keyword") { run { try actions.acceptAllKeywords() } }
                    textButton("Edit", "Open the keywords with these suggestions added; saving keeps the ones you leave in") {
                        fromSuggestion.insert(.keywords)
                        keywords = SuggestionActions.keywordsPrefill(typed: keywords, pending: pending)
                        focus = .keywords
                    }
                    symbolButton("xmark", "Dismiss every suggested keyword") { run { try actions.dismissAllKeywords() } }
                }
            }
            FlowLayout(spacing: 4) {
                ForEach(words, id: \.value) { chip($0) }
            }
        }
        .font(.system(size: 10.5))
        .padding(.top, 2)
    }

    private func chip(_ word: Suggested<String>) -> some View {
        HStack(spacing: 3) {
            Text(word.value)
                .italic()
                .foregroundStyle(.white.opacity(word.state == .suggested ? 0.6 : 0.3))
                .strikethrough(word.state == .dismissed, color: .white.opacity(0.3))
            // The answer takes the buttons' place, the same width, so the chips never reflow.
            ZStack {
                if word.state == .suggested {
                    HStack(spacing: 1) {
                        symbolButton("checkmark", "Add \u{201C}\(word.value)\u{201D} to the keywords") { run { try actions.accept(.keyword(word.value)) } }
                        symbolButton("xmark", "Dismiss \u{201C}\(word.value)\u{201D}") { run { try actions.dismiss(.keyword(word.value)) } }
                    }
                } else if word.state != .dismissed {
                    Image(systemName: "checkmark").font(.system(size: 8.5, weight: .semibold)).foregroundStyle(.white.opacity(0.35))
                }
            }
            .frame(width: 30)
        }
        .padding(.leading, 6).padding(.vertical, 1)
        .overlay(Capsule().strokeBorder(.white.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [2, 2])))
    }

    private var suggestedLabel: some View {
        Text("Suggested").foregroundStyle(.white.opacity(0.4))
            .hoverMessage("From Analyse Finals. Nothing is used until you accept it.")
    }

    /// The buttons while pending; once answered, the answer in the same fixed slot.
    private func answerSlot<Buttons: View>(_ state: Suggested<String>.State, answered: String? = nil,
                                           @ViewBuilder buttons: () -> Buttons) -> some View {
        HStack(spacing: 4) {
            if state == .suggested {
                buttons()
            } else {
                Text(answered ?? Self.answerWord(state)).foregroundStyle(.white.opacity(0.35))
            }
        }
        .frame(minWidth: Self.actionSlot, alignment: .trailing)
    }

    private static func answerWord(_ state: Suggested<String>.State) -> String {
        switch state {
        case .suggested: ""
        case .accepted: "Accepted"
        case .edited: "Edited"
        case .dismissed: "Dismissed"
        }
    }

    private func symbolButton(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 9, weight: .semibold)).frame(width: 14, height: 14).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.7))
        .hoverMessage(help)
    }

    private func textButton(_ title: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.7))
            .hoverMessage(help)
    }

    private func run(_ answer: () throws -> Void) {
        do {
            try answer()
            load(keep: focus.map { [$0] } ?? [])
        } catch {
            problem = error.localizedDescription
        }
    }

    // MARK: Load and save

    /// `keep`, and a field opened from its suggestion, hold what is typed in them.
    private func load(keep: Set<Field> = []) {
        if rowsFor != url { fromSuggestion = [] }
        caption = captions.caption(for: url)
        let keep = keep.union(fromSuggestion)
        if !keep.contains(.description) { description = caption.description }
        if !keep.contains(.keywords) { keywords = caption.keywords.joined(separator: ", ") }
        rows = SuggestionRows.shown(kept: rowsFor == url ? rows : nil, now: caption.suggested)
        rowsFor = url
        problem = nil
    }

    private func save(_ field: Field) {
        do {
            switch field {
            case .description where fromSuggestion.contains(.description):
                try actions.saveEditedDescription(description)
            case .keywords where fromSuggestion.contains(.keywords):
                try actions.saveEditedKeywords(keywords)
            case .description:
                guard description.trimmingCharacters(in: .whitespacesAndNewlines) != caption.description else { return }
                try captions.edit(url, description: description, keywords: nil)
            case .keywords:
                let list = keywords.split(separator: ",").map(String.init)
                guard CaptionWords.tidied(list) != caption.keywords else { return }
                try captions.edit(url, description: nil, keywords: list)
            }
            fromSuggestion.remove(field)
            load()
        } catch {
            problem = error.localizedDescription
        }
    }
}
