//
//  DecisionBar.swift
//  LightTable
//
//  Decision mode in the Originals loupe: what the photoshoot screen hands the loupe, the
//  bar under the loupe's header (progress through the list and the photo's decision), and the Go menu's command.
//

import SwiftUI

/// What the photoshoot screen gives the loupe while decision mode is on. The closures read the library as it is now.
struct DecisionHooks {
    let progress: DecisionMode.Progress
    let marks: (String) -> DecisionMarks
    /// Picked for final selection (P).
    let picked: (String) -> Bool
    /// One action on the photo on screen (the first key) and the photos it acts on (the second: it alone, or the checked
    /// ones), one undo step, its resume point saved.
    let decide: (DecisionAction, String, [String]) -> Void
}

/// BATCH3A: just above the filmstrip, centred over the photo, in the version strip's capsule style
/// (VersionStripView), never in a bar of its own. Read only: clicks pass through to the photo.
struct DecisionBar: View {
    let hooks: DecisionHooks
    let key: String

    var body: some View {
        let progress = hooks.progress
        let marks = hooks.marks(key)
        HStack(spacing: 10) {
            Text(DecisionMode.title).font(.system(size: 10.5, weight: .semibold)).opacity(0.85)
            ProgressView(value: progress.fraction)
                .progressViewStyle(.linear)
                .tint(Theme.accent)
                .frame(width: 160)
            Text(progress.decided == progress.total && progress.total > 0 ? DecisionMode.allDecided : progress.text)
                .font(.system(size: 10.5)).monospacedDigit().opacity(0.7)
            Text(DecisionWords.state(marks, picked: hooks.picked(key))).font(.system(size: 10.5, weight: .medium)).opacity(0.85)
        }
        .lineLimit(1)
        .padding(.horizontal, 12).padding(.vertical, 5)
        .glassEffect(.regular, in: Capsule())
        .foregroundStyle(.white)
        .padding(.horizontal, 10).padding(.top, 10)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}

/// Go › Decision Mode: starts it on the photoshoot screen on show (Originals only).
struct DecisionModeCommand {
    let start: () -> Void
}

struct DecisionModeCommandKey: FocusedValueKey { typealias Value = DecisionModeCommand }

extension FocusedValues {
    var decisionModeCommand: DecisionModeCommand? {
        get { self[DecisionModeCommandKey.self] }
        set { self[DecisionModeCommandKey.self] = newValue }
    }
}
