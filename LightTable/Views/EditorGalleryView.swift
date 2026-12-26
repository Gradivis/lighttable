import AppKit
import SwiftUI

/// EDG1: the editor's gallery, in place of the picture and the filmstrip: the strip's photos in columns of their own shape.
/// The layout is worked out from shapes alone (MasonryLayout); only the cells in and just around the visible window exist,
/// and a cell scrolled away cancels its preview load (its task ends with it). Pictures are the strip's own tile previews,
/// through Thumbnails' caches, never a full-size or RAW decode.
struct EditorGalleryView: View {
    struct Entry: Equatable {
        /// The photo's place in the loupe's list, for the step to it.
        let index: Int
        let file: URL
        let key: String
        let preview: URL?
    }

    static let targetColumnWidth: CGFloat = 220
    static let spacing: CGFloat = 6

    let entries: [Entry]
    let currentKey: String
    /// The photo the gallery opens scrolled to.
    let anchor: String?
    let checked: Set<URL>
    var isEdited: (String) -> Bool = { _ in false }
    var isPicked: (String) -> Bool = { _ in false }
    var hasCopies: (String) -> Bool = { _ in false }
    var shownName: (String) -> String? = { _ in nil }
    var publicHidden: (String) -> Bool = { _ in false }
    /// The photo on screen, kept though the strip's filter would hide it.
    var offFilter: (String) -> Bool = { _ in false }
    /// A click (1) or double-click (2) on a cell; the loupe reads the modifier keys.
    let tap: (Entry, Int) -> Void
    let menu: (Entry) -> PhotoMenuCommands

    @State private var layout = MasonryLayout.empty
    @State private var shown: [Int] = []
    @State private var viewport = CGRect.zero
    @State private var width: CGFloat = 0
    @State private var position = ScrollPosition(edge: .top)
    @State private var anchored = false
    private let aspects = GalleryAspects.shared

    private struct LayoutInput: Equatable {
        let previews: [URL?]
        let width: CGFloat
        let revision: Int
    }

    var body: some View {
        ScrollView(.vertical) {
            ZStack(alignment: .topLeading) {
                Color.clear.frame(height: max(layout.height, 1))
                ForEach(shown, id: \.self) { index in
                    if index < entries.count, index < layout.frames.count { cell(entries[index], frame: layout.frames[index]) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollPosition($position)
        .scrollIndicators(.visible)
        .onScrollGeometryChange(for: CGRect.self, of: { $0.visibleRect }) { _, rect in
            viewport = rect
            refresh()
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
        .onChange(of: LayoutInput(previews: entries.map(\.preview), width: width, revision: aspects.revision), initial: true) { _, input in
            relayout(input)
        }
        .onChange(of: entries.map(\.preview), initial: true) { _, previews in aspects.readHeaders(previews.compactMap { $0 }) }
        .onChange(of: currentKey) { _, key in reveal(key, centred: false) }
        .background(Theme.loupe)
    }

    private func relayout(_ input: LayoutInput) {
        guard input.width > 0 else { return }
        let columns = MasonryLayout.columnCount(width: input.width, target: Self.targetColumnWidth, spacing: Self.spacing)
        layout = MasonryLayout(aspects: input.previews.map(aspects.aspect), width: input.width, columns: columns, spacing: Self.spacing)
        if !anchored, let anchor {
            anchored = true
            reveal(anchor, centred: true)
        }
        refresh()
    }

    /// The cells in the visible window and half a screen either side.
    private func refresh() {
        let now = layout.visible(top: viewport.minY, bottom: viewport.maxY, margin: max(200, viewport.height / 2))
        if now != shown { shown = now }
    }

    /// Scrolls `key` into view (to the middle when `centred`, else only when it is off screen).
    private func reveal(_ key: String, centred: Bool) {
        guard let index = entries.firstIndex(where: { $0.key == key }), index < layout.frames.count else { return }
        let frame = layout.frames[index]
        if !centred, viewport.height > 0, frame.minY >= viewport.minY, frame.maxY <= viewport.maxY { return }
        let height = viewport.height > 0 ? viewport.height : frame.height
        position.scrollTo(y: max(0, frame.midY - height / 2))
    }

    private func cell(_ entry: Entry, frame: CGRect) -> some View {
        GalleryCell(url: entry.preview, size: frame.size, current: entry.key == currentKey, checked: checked.contains(entry.file),
                    edited: isEdited(entry.key), picked: isPicked(entry.key), copies: hasCopies(entry.key), shownName: shownName(entry.key),
                    offFilter: offFilter(entry.key), hidden: publicHidden(entry.key))
            .onTapGesture { tap(entry, 1) }
            .simultaneousGesture(TapGesture(count: 2).onEnded { tap(entry, 2) })
            .contextMenu { PhotoMenuItems(entries: menu(entry).entries) }
            .help(entry.file.lastPathComponent)
            .accessibilityLabel(entry.file.lastPathComponent)
            .id(entry.key)
            .offset(x: frame.minX, y: frame.minY)
    }
}

/// One photo in the gallery: its tile preview at its own shape, with the filmstrip's outline and badges.
private struct GalleryCell: View {
    let url: URL?
    let size: CGSize
    let current: Bool
    let checked: Bool
    let edited: Bool
    let picked: Bool
    let copies: Bool
    let shownName: String?
    let offFilter: Bool
    let hidden: Bool
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Theme.loupeRule(0.06)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .publicBlur(hidden: hidden)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.white.opacity(FilmstripTile.outline(current: current, checked: checked)), lineWidth: 2))
        .opacity(offFilter ? 0.4 : 1)
        .overlay(alignment: StripBadge.picked.corner) { if picked { StripBadgeView(kind: .picked) } }
        .overlay(alignment: StripBadge.edited.corner) { if edited { StripBadgeView(kind: .edited) } }
        .overlay(alignment: StripBadge.copies.corner) {
            if let shownName { StripNameBadge(name: shownName) } else if copies { StripBadgeView(kind: .copies) }
        }
        .contentShape(Rectangle())
        // Ends (and cancels a decode not yet started) when the cell scrolls away; the picture stays in Thumbnails' cache.
        .task(id: url) {
            guard let url else { image = nil; return }
            image = Thumbnails.cached(url)
            if image == nil { image = await Thumbnails.image(for: url) }
            if let image { GalleryAspects.shared.learn(url, size: image.size) }
        }
    }
}
