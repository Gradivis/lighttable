//
//  CollageTile.swift
//  LightTable
//
//  One collage on the photoshoot's screen, framed exactly like a video tile (VideoTile) and a photo tile: the picture
//  (a plain placeholder while it loads, for a file that is not an image, not downloaded from iCloud, too large or
//  unreadable) and the file name. Display only; nothing here changes a file.
//

import SwiftUI

struct CollageTile: View {
    let item: CollageItem
    /// Nil while it is being read.
    let read: CollageRead?
    let selected: Bool
    @Environment(Library.self) private var library: Library?
    /// PUBLIC-BLUR: the finals its recipe names, read while Public mode is on.
    @State private var sources: [CollageSource]?
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 0) {
            Color.clear
                .aspectRatio(Theme.tilePictureRatio, contentMode: .fit)
                .overlay {
                    Group {
                        if let image = read?.image {
                            Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                                .publicBlur(hidden: library?.hidesCollageInPublicMode(item.url, sources: sources) ?? false)
                        } else {
                            Rectangle().fill(Theme.raised.opacity(0.6)).overlay { placeholder }
                        }
                    }
                    .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                    .padding(Theme.tilePictureInset)
                }
            HStack(spacing: 6) {
                Spacer(minLength: 4)
                Text(item.url.lastPathComponent)
                    .font(.system(size: 10.5))
                    .foregroundStyle(hovering || selected ? .secondary : .tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(height: Theme.tileNameRow)
            .padding(.horizontal, 10)
        }
        .background(RoundedRectangle(cornerRadius: Theme.tileCorner, style: .continuous).fill(hovering ? Theme.tileHover : Theme.tile))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.tileCorner, style: .continuous)
                .strokeBorder(selected ? Theme.accent.opacity(0.9) : Theme.hairline, lineWidth: selected ? 1.5 : 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: Theme.tileCorner, style: .continuous))
        .onHover { hovering = $0 }
        .help(item.url.lastPathComponent)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.url.lastPathComponent)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .task(id: UISettings.shared.publicMode ? item.version : nil) { sources = await PublicMode.readCollageSources(of: item.url) }
    }

    private var verdict: CollagePreviewVerdict? { item.notDownloaded ? .notDownloaded : read?.check.verdict }

    @ViewBuilder private var placeholder: some View {
        VStack(spacing: 4) {
            Image(systemName: verdict == .notDownloaded ? "icloud" : verdict == .notAnImage ? "doc" : "photo")
                .font(.system(size: 22)).foregroundStyle(.tertiary)
            if let verdict, let note = CollageWords.note(verdict) {
                Text(note).font(.system(size: 10.5)).foregroundStyle(.tertiary).multilineTextAlignment(.center).padding(.horizontal, 6)
            }
        }
    }
}

/// What reading one collage gave: the verdict from its header and, when allowed, the picture.
struct CollageRead {
    var check: CollageCheck
    var image: NSImage?
}
