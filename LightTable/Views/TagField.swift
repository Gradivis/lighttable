//
//  TagField.swift
//  LightTable
//
//  A type-ahead token field for a gallery's tags. Typing offers the tags other galleries already use; Return adds the
//  highlighted suggestion (or the text as typed when nothing is offered), a comma adds exactly what was typed, so a
//  new tag is made on the fly, ↑ and ↓ move the highlight, Backspace in an empty field removes the last tag, and Esc
//  clears the text. Each tag also has its own remove button.
//

import AppKit
import SwiftUI

struct TagField: View {
    @Binding var tags: [String]
    /// Tags in use across the library, most used first.
    let known: [(tag: String, count: Int)]
    @State private var text = ""
    @State private var highlight = 0
    @State private var focused = false

    private var suggestions: [String] {
        guard focused, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        return Tags.suggestions(for: text, known: known, excluding: tags)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            FlowLayout(spacing: 6) {
                ForEach(tags, id: \.self) { tag in
                    HStack(spacing: 4) {
                        Text(tag).font(.system(size: 12, weight: .medium))
                        Button {
                            tags = Tags.removing(tag, from: tags)
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).frame(width: 14, height: 14)
                        }
                        .buttonStyle(QuietButtonStyle())
                        .help("Remove \(tag)")
                        .accessibilityLabel("Remove tag \(tag)")
                    }
                    .foregroundStyle(Theme.accent)
                    .padding(.leading, 9)
                    .padding(.trailing, 3)
                    .padding(.vertical, 2)
                    .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: ChromeStyle.chipCorner, style: .continuous))
                }
                TokenInput(text: $text, focused: $focused,
                           placeholder: tags.isEmpty ? "Wedding, Portrait, Editorial…" : "Add a tag",
                           onCommand: handle)
                    .frame(minWidth: 140, maxWidth: 220, minHeight: 20)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: ChromeStyle.corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: ChromeStyle.corner, style: .continuous)
                .strokeBorder(focused ? Theme.accent.opacity(0.7) : Color.primary.opacity(0.14), lineWidth: focused ? 1.5 : 1))
            .animation(Theme.quick, value: focused)

            if !suggestions.isEmpty {
                HStack(spacing: 6) {
                    ForEach(Array(suggestions.enumerated()), id: \.element) { index, tag in
                        Button { add(tag) } label: {
                            Text(tag).font(.system(size: 12)).padding(.horizontal, 8).padding(.vertical, 3)
                        }
                        .buttonStyle(QuietButtonStyle(selected: index == min(highlight, suggestions.count - 1)))
                        .help("Add \(tag)")
                    }
                }
                .transition(.opacity)
            }
            Text(hint).font(Theme.TypeScale.small).foregroundStyle(.tertiary)
        }
        .onChange(of: text) {
            highlight = 0
            if text.contains(",") {
                let parts = text.split(separator: ",", omittingEmptySubsequences: false)
                for part in parts.dropLast() { if let tag = Tags.normalised(String(part)) { tags = Tags.adding(tag, to: tags) } }
                text = String(parts.last ?? "").trimmingCharacters(in: .whitespaces)
            }
        }
    }

    private var hint: String {
        let typed = Tags.normalised(text)
        if let typed, let top = suggestions.indices.contains(highlight) ? suggestions[highlight] : nil, Tags.key(top) != Tags.key(typed) {
            return "Return adds \(top); a comma adds \u{201C}\(typed)\u{201D} as a new tag."
        }
        if typed != nil { return "Return or a comma adds it." }
        return tags.isEmpty ? "What kind of photoshoot this is. Type, then Return or a comma." : "Backspace removes the last tag."
    }

    private func add(_ tag: String) {
        tags = Tags.adding(tag, to: tags)
        text = ""
    }

    /// Keys the text field passes up. Returns true when handled.
    private func handle(_ command: TokenInput.Command) -> Bool {
        switch command {
        case .submit:
            if suggestions.indices.contains(highlight) { add(suggestions[highlight]) } else if let tag = Tags.normalised(text) { add(tag) }
            return true
        case .deleteBackward:
            guard text.isEmpty, let last = tags.last else { return false }
            tags = Tags.removing(last, from: tags)
            return true
        case .up:
            guard !suggestions.isEmpty else { return false }
            highlight = max(0, highlight - 1)
            return true
        case .down:
            guard !suggestions.isEmpty else { return false }
            highlight = min(suggestions.count - 1, highlight + 1)
            return true
        case .cancel:
            guard !text.isEmpty else { return false }
            text = ""
            return true
        }
    }
}

/// A borderless NSTextField, so the keys a token field needs (Backspace when empty, ↑, ↓, Return, Esc) can be
/// caught before the field editor acts on them.
private struct TokenInput: NSViewRepresentable {
    enum Command { case submit, deleteBackward, up, down, cancel }

    @Binding var text: String
    @Binding var focused: Bool
    let placeholder: String
    let onCommand: (Command) -> Bool

    func makeNSView(context: Context) -> NSTextField {
        let field = FocusReportingField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.delegate = context.coordinator
        field.cell?.sendsActionOnEndEditing = false
        field.onFocus = { context.coordinator.parent.focused = $0 }
        field.setAccessibilityLabel("Tags")
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        field.placeholderString = placeholder
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: TokenInput
        init(_ parent: TokenInput) { self.parent = parent }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func controlTextDidEndEditing(_ obj: Notification) { parent.focused = false }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): parent.onCommand(.submit)
            case #selector(NSResponder.deleteBackward(_:)): parent.onCommand(.deleteBackward)
            case #selector(NSResponder.moveUp(_:)): parent.onCommand(.up)
            case #selector(NSResponder.moveDown(_:)): parent.onCommand(.down)
            case #selector(NSResponder.cancelOperation(_:)): parent.onCommand(.cancel)
            default: false
            }
        }
    }

    final class FocusReportingField: NSTextField {
        var onFocus: ((Bool) -> Void)?

        override func becomeFirstResponder() -> Bool {
            let became = super.becomeFirstResponder()
            if became { onFocus?(true) }
            return became
        }
    }
}

/// Lays its children out in rows, wrapping to the next row when one is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                y += row + spacing
                x = 0
                row = 0
            }
            x += size.width + spacing
            row = max(row, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        let rows = subviews.map { $0.sizeThatFits(.unspecified) }
        for (view, size) in zip(subviews, rows) {
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += row + spacing
                x = bounds.minX
                row = 0
            }
            view.place(at: CGPoint(x: x, y: y + 0), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}
