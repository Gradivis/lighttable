//
//  VideoTile.swift
//  LightTable
//
//  One finished video on the photoshoot's screen, framed exactly like a photo tile (OriginalTile): a poster frame (a
//  plain placeholder while it loads, when it can't be read, and for a video iCloud has not downloaded), a duration badge
//  and the file name. Display only; nothing plays.
//

import SwiftUI

struct VideoTile: View {
    let item: VideoItem
    let read: VideoRead?
    let selected: Bool
    /// Public mode: the poster is blurred (Library.hidesVideosInPublicMode).
    var hidden = false
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 0) {
            Color.clear
                .aspectRatio(Theme.tilePictureRatio, contentMode: .fit)
                .overlay {
                    Group {
                        if let poster = read?.poster {
                            Image(decorative: poster, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                                .publicBlur(hidden: hidden)
                        } else {
                            Rectangle().fill(Theme.raised.opacity(0.6)).overlay {
                                Image(systemName: item.notDownloaded ? "icloud" : "film").font(.system(size: 22)).foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if let seconds = read?.facts?.duration {
                            Text(VideoWords.duration(seconds))
                                .font(Theme.TypeScale.small).monospacedDigit().foregroundStyle(.white)
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 4))
                                .padding(5)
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
    }
}
