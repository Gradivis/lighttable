//
//  HistoricalTile.swift
//  LightTable
//
//  207-B: a Historical Edits file as a preview tile (HE1 listed names only). Read once, small, off
//  the main thread by ImageIO; nothing is written. Move Back to Finals stays on the right-click menu.
//

import AppKit
import SwiftUI

struct HistoricalTile: View {
    let item: HistoricalEdits.Item
    @Environment(Library.self) private var library: Library?
    @State private var image: NSImage?
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 0) {
            Color.clear
                .aspectRatio(Theme.tilePictureRatio, contentMode: .fit)
                .overlay {
                    Group {
                        if let image {
                            Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                                .publicBlur(hidden: library?.hidesInPublicMode(item.url) ?? false)
                        } else {
                            Rectangle().fill(Theme.raised.opacity(0.6))
                        }
                    }
                    .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                    .padding(Theme.tilePictureInset)
                }
            Text(item.key)
                .font(.system(size: 10.5))
                .foregroundStyle(hovering ? .secondary : .tertiary)
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .frame(height: Theme.tileNameRow)
                .padding(.horizontal, 10)
        }
        .background(RoundedRectangle(cornerRadius: Theme.tileCorner, style: .continuous).fill(hovering ? Theme.tileHover : Theme.tile))
        .overlay { RoundedRectangle(cornerRadius: Theme.tileCorner, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1) }
        .onHover { hovering = $0 }
        .help(item.key)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.key)
        .task(id: item.url) { image = await HistoricalPreview.thumbnail(item.url) }
        .task(id: UISettings.shared.publicMode ? item.url : nil) { await library?.readHistoricalForPublicMode(holding: item.url) }
    }
}

/// 207-B: Finals / Historical Edits / Collages / Videos, each with its count in brackets, in the switch's place.
struct FinalsSectionSwitch: View {
    @Binding var selection: FinalsSection
    let counts: [FinalsSection: Int]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(FinalsSection.allCases, id: \.self) { section in
                HomeSwitch.half(section.label(count: counts[section] ?? 0), symbol: section.symbol, chosen: selection == section,
                                tag: section == .finals ? "photoshoot.finals" : "photoshoot.finalsSection.\(section.rawValue)",
                                help: (chosen: "Showing: " + section.help, other: "Show: " + section.help)) { selection = section }
            }
        }
        .modifier(SwitchFrame())
    }
}
