//
//  CollageLoupe.swift
//  LightTable
//
//  A collage opened large (double-click on its tile), in the photo loupe's look: the loupe's own background, dark
//  scheme and keys (Esc, Space and Return close; the arrows step through the collages). It only looks: no rating, flag,
//  edit, export or delete, and nothing here touches the photo selection or the photo loupe. The picture is one capped
//  ImageIO decode (CollagePreview.large); a file that is not an image, not downloaded or too large shows its message
//  and is never read.
//

import SwiftUI

struct CollageLoupe: View {
    let items: [CollageItem]
    let current: URL
    let step: (Int) -> Void
    let close: () -> Void
    @Environment(Library.self) private var library: Library?
    /// PUBLIC-BLUR: the finals the open collage's recipe names, read while Public mode is on.
    @State private var sources: (url: URL, list: [CollageSource]?)?
    @State private var loaded: (url: URL, result: (check: CollageCheck, image: NSImage?))?
    @FocusState private var focused: Bool

    private var item: CollageItem? { items.first { $0.url == current } }

    var body: some View {
        VStack(spacing: 0) {
            header
            picture.frame(maxWidth: .infinity, maxHeight: .infinity).padding(16)
        }
        .background(Theme.loupe.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onAppear { focused = true }
        .task(id: UISettings.shared.publicMode ? current : nil) {
            let list = await PublicMode.readCollageSources(of: current)
            sources = (current, list)
        }
        .onKeyPress(keys: [.leftArrow, .upArrow]) { _ in step(-1); return .handled }
        .onKeyPress(keys: [.rightArrow, .downArrow]) { _ in step(1); return .handled }
        .onKeyPress(keys: [.escape, .space, .return]) { _ in close(); return .handled }
        .task(id: current) {
            loaded = nil
            guard let item, !item.notDownloaded else { return }
            let result = await CollagePreview.large(current)
            guard !Task.isCancelled else { return }
            loaded = (current, result)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(current.lastPathComponent).font(Theme.TypeScale.headline).lineLimit(1).truncationMode(.middle)
                if let line = subtitle { Text(line).font(Theme.TypeScale.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
            Button("Close", action: close).controlSize(.small)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    private var subtitle: String? {
        guard let item else { return nil }
        let state: CollageState = item.notDownloaded ? .read(CollageCheck(verdict: .notDownloaded))
            : loaded.flatMap { $0.url == current ? CollageState.read($0.result.check) : nil } ?? .reading
        return CollageWords.infoLines(name: "", extension: item.url.pathExtension, size: item.size, state: state)
            .dropFirst().joined(separator: "   ")
    }

    @ViewBuilder private var picture: some View {
        if let image = loaded?.url == current ? loaded?.result.image : nil {
            Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                .publicBlur(hidden: library?.hidesCollageInPublicMode(current, sources: sources?.url == current ? sources?.list : nil) ?? false)
        } else if item?.notDownloaded == true {
            message("Not downloaded", icon: "icloud")
        } else if let loaded, loaded.url == current {
            message(CollageWords.note(loaded.result.check.verdict) ?? "Preview not available", icon: loaded.result.check.verdict == .notAnImage ? "doc" : "photo")
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func message(_ text: String, icon: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 32)).foregroundStyle(.tertiary)
            Text(text).font(Theme.TypeScale.body).foregroundStyle(.secondary)
        }
    }
}
