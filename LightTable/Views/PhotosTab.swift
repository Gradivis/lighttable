//
//  PhotosTab.swift
//  LightTable
//
//  The photo grid, one set (tab) at a time, with the cull: 0 to 5 rate, P picks, X rejects, U clears the flag, the
//  arrows move, Space or a double-click opens the loupe and ⌘Y opens Quick Look. Click, ⌘-click and ⇧-click select;
//  drag a photo (or the selection) onto another to put it before that one. Ratings, flags and order go in the
//  sidecar; the files in the folder are never renamed or touched.
//

import QuickLook
import SwiftUI

enum FlagFilter: String, CaseIterable, Identifiable {
    case any, picked, unflagged, rejected
    var id: String { rawValue }

    var label: String {
        switch self {
        case .any: "Any flag"
        case .picked: "Picked"
        case .unflagged: "Unflagged"
        case .rejected: "Rejected"
        }
    }

    func passes(_ flag: Flag?) -> Bool {
        switch self {
        case .any: true
        case .picked: flag == .pick
        case .unflagged: flag == nil
        case .rejected: flag == .reject
        }
    }
}

struct PhotosTab: View {
    /// Where the grid opens, for the snapshots.
    struct Preset {
        var set: PhotoSet?
        var selection: Set<Photo.ID> = []
        var minRating = 0
        var flag: FlagFilter = .any
    }

    @Bindable var gallery: Gallery
    @Binding var loupe: LoupeState?
    @Environment(Library.self) private var library: Library?
    @State private var chosenSet: PhotoSet?
    @State private var selection: Set<Photo.ID>
    @State private var cursor: Photo.ID?
    @State private var dropTarget: Photo.ID?
    @State private var preview: URL?
    @State private var minRating: Int
    @State private var ratingMatch = RatingMatch.atLeast
    @State private var flagFilter: FlagFilter
    @State private var width: CGFloat = 1000
    @State private var tabsWidth: CGFloat = 0
    @State private var tabsViewport: CGFloat = 0
    /// SET1: kept in preferences.json (UISettings).
    @Bindable private var ui = UISettings.shared
    private var tileSize: Double { ui.tileSize }
    @FocusState private var focused: Bool
    private let photoBomb: PhotoBombAction
    /// E2: asks for Export Photo… for these photos; and tells the File menu which photos are selected (empty: none).
    private let exportPhotos: ([URL]) -> Void
    private let selectionChanged: ([URL]) -> Void

    private let spacing: CGFloat = 16
    private let gutter: CGFloat = 28

    init(gallery: Gallery, preset: Preset = .init(), loupe: Binding<LoupeState?>, photoBomb: PhotoBombAction = .none,
         exportPhotos: @escaping ([URL]) -> Void = { _ in }, selectionChanged: @escaping ([URL]) -> Void = { _ in }) {
        self.gallery = gallery
        _loupe = loupe
        self.photoBomb = photoBomb
        self.exportPhotos = exportPhotos
        self.selectionChanged = selectionChanged
        _chosenSet = State(initialValue: preset.set)
        _selection = State(initialValue: preset.selection)
        _cursor = State(initialValue: preset.selection.first)
        _minRating = State(initialValue: preset.minRating)
        _flagFilter = State(initialValue: preset.flag)
    }

    // MARK: What is shown

    private var currentSet: PhotoSet {
        chosenSet.flatMap { set in gallery.sets.first { $0 == set } } ?? gallery.sets.first ?? .all
    }

    private var inSet: [Photo] { gallery.photos.filter(currentSet.contains) }

    private var visible: [Photo] {
        guard filtering else { return inSet }
        return inSet.filter { photo in
            let mark = gallery.mark(photo.id)
            return ratingMatch.passes(mark.rating, stars: minRating) && flagFilter.passes(mark.flag)
        }
    }

    private var filtering: Bool { minRating > 0 || flagFilter != .any }

    private var columns: Int { max(1, Int((width - gutter * 2 + spacing) / (tileSize + spacing))) }

    var body: some View {
        VStack(spacing: 0) {
            setBar
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }
        .quickLookPreview($preview, in: previewURLs)
        // PUBLIC-BLUR: a Quick Look already open on a photo that Public mode now hides (turned on, or a flag set) closes.
        .onChange(of: previewHidden, initial: true) { _, hidden in if hidden { preview = nil } }
        .focusedSceneValue(\.setCommands, gallery.sets.count > 1 && loupe == nil ? StepCommands(previous: { stepSet(-1) }, next: { stepSet(1) }) : nil)
        .onChange(of: loupe) { old, new in
            guard new == nil, let last = old?.current else { return }
            selection = [last]
            cursor = last
            focused = true
        }
        .onChange(of: gallery.selectionRequest, initial: true) { _, request in
            guard let request else { return }
            gallery.selectionRequest = nil
            let chosen = gallery.photos.filter { request.contains($0.id) }
            if !chosen.allSatisfy(currentSet.contains), let set = gallery.sets.first(where: { s in chosen.allSatisfy(s.contains) }) {
                chosenSet = set
            }
            if !chosen.allSatisfy({ photo in visible.contains(photo) }) {
                minRating = 0
                flagFilter = .any
            }
            selection = Set(chosen.map(\.id))
            cursor = chosen.first?.id
        }
        .onChange(of: selection, initial: true) { gallery.shownSelection = selection }
        .onDisappear { gallery.shownSelection = [] }
    }

    // MARK: Set bar and filters

    private var setBar: some View {
        HStack(spacing: 18) {
            if gallery.sets.count > 1 {
                setTabs
            } else {
                Text(gallery.photos.count == 1 ? "1 photo" : "\(gallery.photos.count) photos")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary).monospacedDigit()
                    .padding(.leading, 12)
            }
            Spacer(minLength: 0)
            filters
        }
        .padding(.horizontal, gutter - 12)
        .padding(.top, Theme.barGap)
        .padding(.bottom, 6)
    }

    /// The set tabs scroll sideways when there are more than fit; then arrows at either end step to the previous or
    /// next set (also ⇧⌘[ and ⇧⌘], and the Go menu).
    private var setTabs: some View {
        let sets = gallery.sets
        let at = sets.firstIndex(of: currentSet) ?? 0
        return ScrollViewReader { proxy in
            HStack(spacing: 2) {
                if tabsOverflow {
                    BarIconButton(symbol: "chevron.left", help: "Previous set (⇧⌘[)", enabled: at > 0, size: 11) { stepSet(-1) }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    PillTabs(items: sets, selection: Binding(get: { currentSet }, set: { choose($0) }),
                             label: \.label, count: { set in gallery.photos.lazy.filter(set.contains).count },
                             help: { "Show \($0.key == nil ? "every photo" : $0.label)" })
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tabsWidth = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tabsViewport = $0 }
                if tabsOverflow {
                    BarIconButton(symbol: "chevron.right", help: "Next set (⇧⌘])", enabled: at < sets.count - 1, size: 11) { stepSet(1) }
                }
            }
            .onChange(of: currentSet) {
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(currentSet, anchor: .center) }
            }
        }
    }

    private var tabsOverflow: Bool { tabsWidth > tabsViewport + 1 }

    private func choose(_ set: PhotoSet) {
        chosenSet = set
        selection = []
        cursor = nil
    }

    private func stepSet(_ by: Int) {
        let sets = gallery.sets
        let at = sets.firstIndex(of: currentSet) ?? 0
        if sets.indices.contains(at + by) { choose(sets[at + by]) }
    }

    private var filters: some View {
        HStack(spacing: 14) {
            HiddenByFilterNote(hidden: PhotoMarksFilter.hiddenCount(total: inSet.count, shown: visible.count)) {
                minRating = 0
                flagFilter = .any
            }
            RatingFilter(minRating: $minRating, match: $ratingMatch).frame(width: 210, alignment: .leading)
            Menu {
                Picker("Flag", selection: $flagFilter) {
                    ForEach(FlagFilter.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Text(flagFilter.label)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .tint(flagFilter == .any ? Color.secondary : Theme.accent)

            Toggle(isOn: Binding(get: { flagFilter == .picked }, set: { flagFilter = $0 ? .picked : .any })) {
                Label("Picks only", systemImage: "flag")
            }
            .toggleStyle(.glitchButton)
            .help("Show only picked photos")
        }
        .font(.system(size: 12))
        .controlSize(.small)
    }

    // MARK: Grid

    @ViewBuilder private var content: some View {
        if !gallery.scanned {
            ProgressView("Reading folder…").controlSize(.small)
        } else if gallery.photos.isEmpty {
            ContentUnavailableView("No photos in this folder", systemImage: "photo",
                                   description: Text("JPEG, PNG, HEIC, TIFF and WebP photos in \(gallery.folder.lastPathComponent) and its subfolders appear here."))
        } else if visible.isEmpty {
            ContentUnavailableView {
                Label("No photos match", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("Nothing in \(currentSet.key == nil ? "this gallery" : currentSet.label) passes the filter.")
            } actions: {
                Button("Clear Filters") { minRating = 0; flagFilter = .any }
            }
        } else {
            grid
        }
    }

    private var grid: some View {
        let shown = visible
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: .top), count: columns), spacing: spacing + 6) {
                    ForEach(shown) { photo in
                        let hidden = hides(photo)
                        PhotoTile(photo: photo, mark: gallery.mark(photo.id), selected: selection.contains(photo.id),
                                  dropTarget: dropTarget == photo.id, photoBomb: photoBomb.chip(gallery.photoBombStatus[photo.id]), hidden: hidden)
                            .id(photo.id)
                            .navigationTag("tile")
                            .onTapGesture { click(photo) }
                            .contextMenu { menu(for: photo) }
                            .draggable(photo.id) {
                                DragPreview(photo: photo, count: selection.contains(photo.id) ? selection.count : 1, hidden: hidden)
                            }
                            .dropDestination(for: String.self) { items, _ in
                                move(items, before: photo.id)
                                return true
                            } isTargeted: { targeted in
                                if targeted { dropTarget = photo.id } else if dropTarget == photo.id { dropTarget = nil }
                            }
                    }
                }
                .padding(.horizontal, gutter)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .onChange(of: cursor) {
                guard let cursor else { return }
                withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(cursor) }
            }
        }
        .background {
            Color.clear.contentShape(Rectangle()).onTapGesture { selection = []; focused = true }
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            let step = switch press.key {
            case .leftArrow: -1
            case .rightArrow: 1
            case .upArrow: -columns
            default: columns
            }
            moveCursor(by: step, extend: press.modifiers.contains(.shift))
            return .handled
        }
        .onKeyPress(.space) {
            openLoupe()
            return .handled
        }
        .onKeyPress(.return) {
            openLoupe()
            return .handled
        }
        .onKeyPress(.escape) {
            selection = []
            return .handled
        }
        .onKeyPress(phases: .down) { press in handleKey(press) }
        .onAppear { focused = true }
        .onChange(of: selection) { selectionChanged(gallery.photos.filter { selection.contains($0.id) }.map(\.url)) }
        .onDisappear { selectionChanged([]) }
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        let key = press.characters.lowercased()
        if press.modifiers.contains(.command) {
            switch key {
            case "a": selection = Set(visible.map(\.id))
            case "y": toggleQuickLook()
            default: return .ignored
            }
            return .handled
        }
        guard press.modifiers.subtracting([.shift, .numericPad]).isEmpty else { return .ignored }
        let targets = selection.isEmpty ? Set(cursor.map { [$0] } ?? []) : selection
        if let digit = Int(key), (0...5).contains(digit) {
            gallery.setRating(digit, for: targets)
        } else if key == "p" {
            gallery.toggleFlag(.pick, for: targets)
        } else if key == "x" {
            gallery.toggleFlag(.reject, for: targets)
        } else if key == "u" {
            gallery.clearFlag(for: targets)
        } else {
            return .ignored
        }
        return .handled
    }

    @ViewBuilder private func menu(for photo: Photo) -> some View {
        let targets = selection.contains(photo.id) ? selection : [photo.id]
        Button("Open in Loupe") { selection = [photo.id]; cursor = photo.id; openLoupe() }
        Button("Quick Look") { preview = photo.url }.disabled(hides(photo))
        Divider()
        Menu("Rating") {
            ForEach(0...5, id: \.self) { stars in
                Button(stars == 0 ? "No Rating" : String(repeating: "★", count: stars)) { gallery.setRating(stars, for: targets) }
            }
        }
        Button("Pick") { gallery.toggleFlag(.pick, for: targets) }
        Button("Reject") { gallery.toggleFlag(.reject, for: targets) }
        Button("Clear Flag") { gallery.clearFlag(for: targets) }
        Divider()
        Button(gallery.cover?.id == photo.id ? "Gallery Cover" : "Set as Gallery Cover") { gallery.coverKey = photo.id }
            .disabled(gallery.cover?.id == photo.id)
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([photo.url]) }
        // E2: after the items above, so none of them moves.
        Button(ExportWords.menuItem) { exportPhotos(gallery.photos.filter { targets.contains($0.id) }.map(\.url)) }
        if photoBomb.shown {
            Divider()
            let why = photoBomb.unavailable(targets)
            Button(PhotoBomb.title) { photoBomb.send(targets) }.disabled(why != nil)
            if let why { Text(why) }
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Text(selection.isEmpty ? (visible.count == 1 ? "1 photo" : "\(visible.count) photos") : "\(selection.count) of \(visible.count) selected")
                .monospacedDigit()
            Spacer()
            if selection.isEmpty {
                Text("Select photos to rate and flag · 0–5 rate · P pick · X reject · Space loupe · drag to reorder")
                    .foregroundStyle(.tertiary).lineLimit(1)
            } else {
                selectionActions
            }
            HStack(spacing: 6) {
                Image(systemName: "square.grid.3x3").font(.system(size: 10))
                Slider(value: $ui.tileSize, in: 130...380).frame(width: 110).controlSize(.mini)
                Image(systemName: "square.grid.2x2").font(.system(size: 13))
            }
            .foregroundStyle(.secondary)
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .padding(.horizontal, gutter)
        .frame(height: 34)
        .background(Theme.bar)
        .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 1) }
    }

    /// Buttons for what the keys do, for the selected photos.
    private var selectionActions: some View {
        let targets = selection
        let marks = targets.map { gallery.mark($0) }
        let allPicked = !marks.isEmpty && marks.allSatisfy { $0.flag == .pick }
        let allRejected = !marks.isEmpty && marks.allSatisfy { $0.flag == .reject }
        let rating = Set(marks.map(\.rating)).count == 1 ? marks.first?.rating ?? 0 : 0
        return HStack(spacing: 10) {
            HStack(spacing: 0) {
                ForEach(1...5, id: \.self) { star in
                    Button {
                        gallery.setRating(rating == star ? 0 : star, for: targets)
                    } label: {
                        GlitchStar(filled: star <= rating, size: 10.5,
                                   colour: star <= rating ? Color.primary.opacity(0.8) : Color.secondary.opacity(0.6))
                            .frame(width: 17, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(rating == star ? "Clear the rating (0)" : "Rate \(star) star\(star == 1 ? "" : "s") (\(star))")
                }
            }
            footerButton(allPicked ? "Unpick" : "Pick", symbol: allPicked ? "flag.fill" : "flag", help: "Pick (P)", on: allPicked) {
                gallery.toggleFlag(.pick, for: targets)
            }
            footerButton(allRejected ? "Unreject" : "Reject", symbol: "xmark", help: "Reject (X)", on: allRejected) {
                gallery.toggleFlag(.reject, for: targets)
            }
            footerButton("Loupe", symbol: "arrow.up.left.and.arrow.down.right", help: "Open in the loupe (Space)", on: false) { openLoupe() }
                .navigationTag("footer.loupe")
            footerButton("Quick Look", symbol: "eye", help: "Quick Look (⌘Y)", on: false) { toggleQuickLook() }
            if photoBomb.shown {
                let why = photoBomb.unavailable(targets)
                footerButton(PhotoBomb.title, symbol: "square.and.arrow.up", help: why ?? "Open the original files in PhotoBomb; rejected photos are left out",
                             on: false) { photoBomb.send(targets) }
                    .disabled(why != nil)
                    .navigationTag("sendToPhotoBomb")
            }
        }
    }

    private func footerButton(_ title: String, symbol: String, help: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(.titleAndIcon)
                .foregroundStyle(on ? Theme.accent : .secondary)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: Selection and navigation

    private func click(_ photo: Photo) {
        // Combined pass review: a pinch or scroll ending over a tile is not a click.
        if EventClicks.isGesture(NSApp.currentEvent) { return }
        focused = true
        if EventClicks.count(NSApp.currentEvent) == 2 {
            selection = [photo.id]
            cursor = photo.id
            openLoupe()
            return
        }
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            if selection.contains(photo.id) { selection.remove(photo.id) } else { selection.insert(photo.id) }
            cursor = photo.id
        } else if flags.contains(.shift), let cursor, let from = index(of: cursor), let to = index(of: photo.id) {
            selection.formUnion(visible[min(from, to)...max(from, to)].map(\.id))
        } else {
            selection = [photo.id]
            cursor = photo.id
        }
    }

    private func index(of id: Photo.ID) -> Int? { visible.firstIndex { $0.id == id } }

    private func moveCursor(by step: Int, extend: Bool) {
        let shown = visible
        guard !shown.isEmpty else { return }
        let next: Int
        if let cursor, let at = index(of: cursor) {
            next = min(max(at + step, 0), shown.count - 1)
        } else {
            next = step < 0 ? shown.count - 1 : 0
        }
        let id = shown[next].id
        if extend { selection.insert(id) } else { selection = [id] }
        cursor = id
    }

    private func openLoupe() {
        let shown = visible
        guard let first = cursor.flatMap({ id in shown.first { $0.id == id } }) ?? shown.first(where: { selection.contains($0.id) }) ?? shown.first else { return }
        loupe = LoupeState(photos: shown, current: first.id)
    }

    /// Quick Look steps through the selection when there is more than one, otherwise through what the grid shows.
    private var previewURLs: [URL] {
        let photos = selection.count > 1 ? visible.filter { selection.contains($0.id) } : visible
        return photos.filter { !hides($0) }.map(\.url)
    }

    private func toggleQuickLook() {
        if preview != nil { preview = nil; return }
        preview = (visible.first { $0.id == cursor } ?? visible.first { selection.contains($0.id) } ?? visible.first)
            .flatMap { hides($0) ? nil : $0.url }
    }

    /// PUBLIC-BLUR: blurred in the grid and the drag, and never shown by Quick Look (the system's panel, not ours to blur).
    private func hides(_ photo: Photo) -> Bool { library?.hidesInPublicMode(photo, in: gallery) ?? false }

    /// The photo Quick Look shows is one Public mode hides.
    private var previewHidden: Bool {
        guard let preview, let photo = gallery.photos.first(where: { $0.url == preview }) else { return false }
        return hides(photo)
    }

    // MARK: Reordering

    /// Moves the dragged photo, or the whole selection when the dragged photo is part of it, to just before `target`.
    private func move(_ ids: [String], before target: Photo.ID) {
        dropTarget = nil
        guard let dragged = ids.first else { return }
        let moving = selection.contains(dragged) ? Set(selection) : Set(ids)
        guard !moving.contains(target) else { return }
        withAnimation(.snappy(duration: 0.25)) { gallery.move(moving, before: target) }
    }
}

/// "N hidden by filter" with a Show all button, in a slot of fixed width that is always there (empty when nothing is
/// hidden), so a filter turning on moves nothing.
struct HiddenByFilterNote: View {
    let hidden: Int
    let showAll: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            if hidden > 0 {
                Text(PhotoMarksFilter.hiddenNote(hidden)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                Button("Show all", action: showAll).buttonStyle(.plain).foregroundStyle(Theme.accent)
            }
        }
        .font(.system(size: 11))
        .frame(width: 170, alignment: .trailing)
    }
}

/// Five stars to filter by: click one to show that rating and above (or, SM1, exactly that rating), click it again to
/// show everything.
struct RatingFilter: View {
    @Binding var minRating: Int
    @Binding var match: RatingMatch
    /// Alpha 57: a photoshoot's stars are its images' quality.
    var noun = "rating"
    @State private var hover = 0

    var body: some View {
        HStack(spacing: 1) {
            Text("Filter by \(noun == "quality" ? "quality stars" : noun)")
                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).fixedSize().padding(.trailing, 5)
            ForEach(1...5, id: \.self) { star in
                let lit = star <= (hover > 0 ? hover : minRating)
                GlitchStar(filled: lit, size: 11, colour: lit ? Theme.accent : Color.secondary.opacity(0.6))
                    .frame(width: 16, height: 20)
                    .contentShape(Rectangle())
                    .onHover { hover = $0 ? star : (hover == star ? 0 : hover) }
                    .onTapGesture { minRating = minRating == star ? 0 : star }
            }
            // Always there, so nothing beside it moves.
            Menu {
                Picker("", selection: $match) {
                    ForEach(RatingMatch.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline).labelsHidden()
            } label: {
                Text(match.mark).monospacedDigit()
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .densityControl(.mini)
            .padding(.leading, 2)
            .help("Stars and above, or exactly that many stars")
            .accessibilityLabel("Star filter match")
        }
        .help(minRating == 0 ? "Filter by \(noun)" : "Showing \(minRating) stars\(match == .atLeast ? " and above" : " exactly")\(noun == "rating" ? "" : " for \(noun)"); click again to clear")
    }
}

private struct PhotoTile: View {
    let photo: Photo
    let mark: PhotoMark
    let selected: Bool
    let dropTarget: Bool
    var photoBomb: PhotoBombStatus.Chip?
    var hidden = false
    @State private var hovering = false

    /// A contact-sheet cell: every photo sits in the same quiet card, so portraits and landscapes line up in rows.
    var body: some View {
        VStack(spacing: 0) {
            Color.clear
                .aspectRatio(1.1, contentMode: .fit)
                .overlay {
                    Thumbnail(url: photo.url, hidden: hidden)
                        .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                        .padding(.horizontal, 14)
                        .padding(.top, 14)
                        .padding(.bottom, 6)
                        .opacity(mark.flag == .reject ? 0.3 : 1)
                }
                .overlay(alignment: .topLeading) {
                    if let photoBomb { PhotoBombChip(chip: photoBomb, size: 9.5).padding(6) }
                }
            HStack(spacing: 7) {
                FlagBadge(flag: mark.flag, size: 9.5)
                Stars(rating: mark.rating, size: 8.5, showEmpty: hovering || selected)
                Spacer(minLength: 4)
                Text(photo.name)
                    .font(.system(size: 10.5))
                    .foregroundStyle(hovering || selected ? .secondary : .tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(height: 26)
            .padding(.horizontal, 12)
        }
        .background(RoundedRectangle(cornerRadius: Theme.tileCorner, style: .continuous)
            .fill(selected ? Theme.accent.opacity(0.14) : (hovering ? Theme.tileHover : Theme.tile)))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.tileCorner, style: .continuous)
                .strokeBorder(selected ? Theme.accent : Theme.hairline, lineWidth: selected ? 2 : 1)
        }
        .overlay(alignment: .leading) {
            if dropTarget {
                RoundedRectangle(cornerRadius: 1, style: .continuous).fill(Theme.accent).frame(width: 4).padding(.vertical, 10).offset(x: -10)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

private struct DragPreview: View {
    let photo: Photo
    let count: Int
    /// PUBLIC-BLUR: passed in, as the drag image is drawn away from the window's environment.
    var hidden = false

    var body: some View {
        Thumbnail(url: photo.url, hidden: hidden)
            .frame(width: 120, height: 120)
            .overlay(alignment: .topTrailing) {
                if count > 1 {
                    Text("\(count)").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 2).background(Theme.accent, in: RoundedRectangle(cornerRadius: ChromeStyle.chipCorner, style: .continuous)).offset(x: 6, y: -6)
                }
            }
    }
}
