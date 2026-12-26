//
//  RatingControl.swift
//  LightTable
//
//  Decision mode: one rating control wherever an original's stars are set, an X to the left of the five
//  stars. X rejects and takes the stars off, X again un-rejects; a star takes Rejected off (Library.mark and
//  queueFlagged hold that rule for every path). On Finals there is no X: a final cannot be rejected.
//

import SwiftUI

struct RatingControl: View {
    let marks: DecisionMarks
    var canFlag = true
    /// Decision mode (DK1): a click always sets what it shows (a star its stars, X Rejected), never clears or un-rejects.
    var deciding = false
    var size: CGFloat = 12
    let rate: (Int) -> Void
    let flag: (Bool) -> Void

    var body: some View {
        HStack(spacing: 0) {
            if canFlag {
                Button { flag(deciding || !marks.flagged) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: size * 0.9, weight: .bold))
                        .foregroundStyle(marks.flagged ? Theme.reject : Color.white.opacity(0.35))
                        .frame(width: size + 12, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverMessage(RatingWords.flagHelp(flagged: marks.flagged, deciding: deciding))
                .accessibilityLabel(RatingWords.flagHelp(flagged: marks.flagged, deciding: deciding))
            }
            ForEach(1...5, id: \.self) { star in
                Button { rate(deciding || marks.stars != star ? star : 0) } label: {
                    GlitchStar(filled: star <= marks.stars, size: size,
                               colour: star <= marks.stars ? Color.white : Color.white.opacity(0.35))
                        .frame(minWidth: size, maxWidth: size + 12, minHeight: 28, maxHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverMessage(RatingWords.starHelp(star, current: marks.stars, deciding: deciding))
            }
        }
    }
}

enum RatingWords {
    // PLACEHOLDER WORDING: The user to change.
    static func flagHelp(flagged: Bool, deciding: Bool = false) -> String {
        if deciding { return "Reject (X)" }
        return flagged ? "Rejected: click to un-reject (X)" : "Reject (X); takes the stars off"
    }

    static func starHelp(_ star: Int, current: Int, deciding: Bool = false) -> String {
        if deciding {
            return DecisionMode.decideLaterStars.contains(star) ? "\(DecisionMode.decideLater), \(star)★ (\(star))" : "\(star)★, selects for editing (\(star))"
        }
        return current == star ? "Clear the Quality stars (0)" : "Quality \(star) of 5 (\(star)); un-rejects it"
    }
}
