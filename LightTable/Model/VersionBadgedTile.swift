//
//  VersionBadgedTile.swift
//  LightTable
//
//  VC1e: the grid card's button and its version stack badge, kept with the model so the tests
//  can send it clicks.
//

import SwiftUI

/// VC1c/VC1e: a grid card's button with the version stack badge (two or more versions) at the bottom right of its
/// picture. The badge is its own button laid over the card's, never inside its label, so its click cycles the card's
/// version and never also opens or selects the photo. The tile's picture area (its width at `pictureRatio`, the
/// grid's Theme.tilePictureRatio) places it where VC1c drew it.
struct VersionBadgedTile<Label: View>: View {
    let action: () -> Void
    let pictureRatio: CGFloat
    var versions: [String] = []
    var currentVersion: String?
    /// ALT-TILE-NAME: `VersionStripWords.shownName`, nil while main is shown.
    var shownName: String?
    var cycleVersion: () -> Void = {}
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action, label: label)
            .buttonStyle(TileButtonStyle())
            .overlay(alignment: .top) {
                if versions.count > 1 {
                    Color.clear
                        .aspectRatio(pictureRatio, contentMode: .fit)
                        .allowsHitTesting(false)
                        .overlay(alignment: .bottomTrailing) { badge.padding(8) }
                }
            }
    }

    private var badge: some View {
        Button(action: cycleVersion) {
            HStack(spacing: 2) {
                Image(systemName: "square.stack")
                Text("\(versions.count)").monospacedDigit()
                if let shownName { Text(shownName).lineLimit(1).padding(.leading, 2) }
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5).padding(.vertical, 4)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(TileButtonStyle())
        .help(VersionStripWords.badgeHelp(versions, current: currentVersion))
        .accessibilityLabel(VersionStripWords.badge(versions.count))
    }
}

/// A tile (and the badge) is pressed as a whole, with no look of its own: the tile draws its checked state.
struct TileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}
