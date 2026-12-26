//
//  CaptionSuggestions.swift
//  LightTable
//
//  SG2: what the Info panel, the photoshoot grid and the ⌘F results do with a final's pending
//  suggestions, kept apart from the views so it is tested from their side. The answers themselves are SG1's
//  (FinalsCaptions.answer, acceptAllKeywords, hits).
//

import Foundation

/// The Info panel's Suggested rows for one final, as its buttons call them.
@MainActor
struct SuggestionActions {
    let captions: FinalsCaptions
    let url: URL

    /// ✓: the description, or one keyword, as suggested.
    func accept(_ field: SuggestionField) throws { try captions.answer(url, field, .accept) }

    /// ×: the description, or one keyword, not wanted (not offered again by the same model).
    func dismiss(_ field: SuggestionField) throws { try captions.answer(url, field, .dismiss) }

    func acceptAllKeywords() throws { try captions.acceptAllKeywords(url) }

    func dismissAllKeywords() throws { try captions.dismissAllKeywords(url) }

    /// The description field opened from its suggestion and saved: what it holds counts as the accepted suggestion.
    func saveEditedDescription(_ text: String) throws { try captions.answer(url, .description, .edit(text)) }

    /// The keyword field opened from its suggestions and saved: each pending keyword still in it is accepted, each taken
    /// out is dismissed, then the list is kept as typed (his words, edits and order included).
    func saveEditedKeywords(_ typed: String) throws {
        let list = typed.split(separator: ",").map(String.init)
        let kept = CaptionWords.tidied(list, limit: .max)
        for word in captions.caption(for: url).suggested?.pendingKeywords ?? [] {
            try captions.answer(url, .keyword(word), kept.contains(word) ? .accept : .dismiss)
        }
        if CaptionWords.tidied(list) != captions.caption(for: url).keywords {
            try captions.edit(url, description: nil, keywords: list)
        }
    }

    /// What the keyword field holds once Edit opens it: what is typed there now, then each pending keyword.
    static func keywordsPrefill(typed: String, pending: [String]) -> String {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let have = Set(CaptionWords.tidied(typed.split(separator: ",").map(String.init), limit: .max))
        return ([typed].filter { !$0.isEmpty } + pending.filter { !have.contains($0) }).joined(separator: ", ")
    }
}

/// The rows the panel shows for one photo: every pending suggestion, and those answered while this photo has been shown,
/// in their place with their answer, so nothing below them moves until another photo is chosen.
enum SuggestionRows {
    static func shown(kept: Suggestions?, now: Suggestions?) -> Suggestions? {
        var out = Suggestions()
        if let now = now?.description, now.state == .suggested || kept?.description?.value == now.value {
            out.description = now
        }
        for old in kept?.keywords ?? [] {
            if let current = now?.keywords.first(where: { $0.value == old.value }) { out.keywords.append(current) }
        }
        for item in now?.keywords ?? [] where item.state == .suggested && !out.keywords.contains(where: { $0.value == item.value }) {
            out.keywords.append(item)
        }
        return out.isEmpty ? nil : out
    }
}

/// The grid's dot and its Has suggestions filter.
enum SuggestionMarks {
    /// The finals among `urls` with a suggestion waiting for an answer, from the search cache (never a file read).
    static func pending(_ urls: [URL], in index: CaptionIndex) -> Set<URL> {
        Set(urls.filter { index.photos[$0.standardizedFileURL.path]?.caption.suggested?.hasPending == true })
    }
}

/// SG2: ⌘F's Photos results, suggestion hits marked, with Include suggestions on or off.
struct SuggestionSearch: Equatable {
    var shown: [CaptionHit]
    /// Hits only a suggestion matches, left out while Include suggestions is off (so the section and its switch stay).
    var hiddenSuggested: Int
    /// V4: hits the people filter leaves out (so the section, and its filter, stay).
    var hiddenByPeople = 0

    var isEmpty: Bool { shown.isEmpty && hiddenSuggested == 0 && hiddenByPeople == 0 }

    static func run(_ text: String, includeSuggestions: Bool, people: PeopleFilter = .any, in index: CaptionIndex) -> SuggestionSearch {
        let shown = index.hits(CaptionQuery(text: text, includeSuggestions: includeSuggestions, people: people))
        let hidden = includeSuggestions ? 0 : index.hits(CaptionQuery(text: text, people: people)).filter(\.suggested).count
        let unpeopled = people == .any ? 0 : index.hits(CaptionQuery(text: text, includeSuggestions: includeSuggestions)).count - shown.count
        return SuggestionSearch(shown: shown, hiddenSuggested: hidden, hiddenByPeople: unpeopled)
    }
}
