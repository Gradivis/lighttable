//
//  CollagesView.swift
//  LightTable
//
//  COL-M2: the collage maker, its own page under Customers in the sidebar. Finals are
//  chosen from any photoshoot of the persona, laid out with CollageKit, panned, zoomed and swapped in a live preview,
//  and saved as identical copies into each involved photoshoot's Collages folder (CollageMaker.swift).
//  COL-M3: the collage tray (CollageTray.swift) is the first set of sources, chosen when it holds finals, and a collage is
//  started from it when the page opens.
//  COL-M4: a saved collage opened again from its recipe (CollageReopen.swift), an eyedropper for the background, and a
//  canvas of any size.
//

import CollageKit
import SwiftUI

struct CollagesView: View {
    @Bindable var library: Library
    @Bindable var navigator: Navigator
    @State private var document = CollageDocument(layout: CollageLayout.all[0])
    /// The tray, or one photoshoot's finals.
    private enum SourceSet: Hashable { case tray, photoshoot(String) }
    @State private var sourceSet: SourceSet?
    private var tray: CollageTray { CollageTray.shared }
    @State private var finals: [String] = []
    @State private var previews: [CollageSource: CGImage] = [:]
    @State private var selectedCell: Int?
    @State private var drag: (from: Int, base: CollageCell)?
    @State private var dropTarget: Int?
    @State private var zoomBase: Double?
    @State private var saving = false
    @State private var saved: [String] = []
    @State private var history = CollageHistory()
    /// COL-M4: the collage as started, opened or last saved: anything else on the page is unsaved work.
    @State private var clean: CollageDocument?
    /// The persona this page was opened for; the navigator has already moved on when the page goes.
    @State private var scope: PersonaScope?
    @State private var widthText = ""
    @State private var heightText = ""
    private enum SizeField { case width, height }
    @FocusState private var sizeField: SizeField?
    private var desk: CollageDesk { CollageDesk.shared }
    @Environment(\.undoManager) private var undoManager

    /// The preview's long edge, in pixels, and the long edge previews of the finals are decoded at.
    private static let previewLongEdge = 1000

    private var shoots: [Photoshoot] {
        library.allPhotoshoots.filter { library.scope(of: $0) == navigator.scope && !$0.isDemo && !library.isArchived($0) }
    }

    private var shootID: String? { if case let .photoshoot(id) = sourceSet { id } else { nil } }
    private var shoot: Photoshoot? { shoots.first { $0.record.id == shootID } }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            sources.frame(width: 300)
            Rectangle().fill(Theme.hairline).frame(width: 1)
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("Collages").font(Theme.TypeScale.pageTitle)
                    Text("Saved into the Collages folder of every photoshoot it uses").font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                }
                controls
                preview.frame(maxWidth: .infinity, maxHeight: .infinity)
                cellControls
                ForEach(history.notes.filter { $0.holds(in: document) }.map(\.text) + saved, id: \.self) { Text($0).font(Theme.TypeScale.caption).foregroundStyle(.secondary).textSelection(.enabled) }
            }
            .padding(.horizontal, Theme.pageInset)
            .padding(.top, Theme.pageTop)
            .padding(.bottom, 20)
        }
        .background(Theme.well)
        .task(id: shootID) { await loadFinals() }
        .task(id: document.sources) { await loadPreviews() }
        .onAppear {
            if sourceSet == nil { startFromTray() }
            scope = navigator.scope
            clean = document
            // Work left unsaved is put back under the collage about to be opened, so undoing that brings it back.
            if desk.request != nil, let left = desk.left[navigator.scope] {
                document = left
                clean = nil
                selectedCell = left.firstEmpty
            }
            history.apply = { document = $0; selectedCell = nil; saved = [] }
            history.settle(document, undo: undoManager)
        }
        .task(id: desk.request) { await openRequested() }
        .onChange(of: undoManager) { _, now in history.attach(now) }
        .onChange(of: document.recipe.canvas, initial: true) { showSize() }
        .onChange(of: sizeField) { commitSize() }
        .onChange(of: document.photoshoots.isEmpty) { _, empty in if empty { desk.pickingColour = false } }
        .onChange(of: previewHidden) { if previewHidden { desk.pickingColour = false } }
        .task(id: document) {
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled, drag == nil, zoomBase == nil { history.settle(document, undo: undoManager) }
        }
        .onDisappear {
            undoManager?.removeAllActions(withTarget: history)
            desk.pickingColour = false
            if navigator.current != .collages { desk.request = nil }
            if let scope { desk.leave(document, clean: clean, scope: scope) }
        }
    }

    // MARK: COL-M4: a saved collage opened again

    /// Opens the collage asked for in place of the one on screen, as one undo step; a recipe that can't be used is said
    /// and changes nothing.
    private func openRequested() async {
        guard let url = desk.request else { return }
        let read = await Task.detached(priority: .userInitiated) { CollageReopen.read(url) }.value
        guard !Task.isCancelled else { return }
        saved = []
        switch read {
        case let .failure(refusal):
            saved = [CollageReopenWords.refused(url.lastPathComponent, reason: refusal.reason)]
        case let .success(recipe):
            let opened = CollageReopen.usable(recipe, in: shoots) { library.whyNotOfferedForCollages($0, in: navigator.scope) }
            history.open(opened.document, notes: opened.notes, over: document, undo: undoManager)
            document = opened.document
            clean = opened.document
            selectedCell = opened.document.firstEmpty
            if let first = opened.document.photoshoots.first { sourceSet = .photoshoot(first) }
        }
        // Last: this task runs again, for nothing, once it changes.
        desk.request = nil
    }

    // MARK: Sources

    private var sources: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Photoshoot", selection: $sourceSet) {
                Text(CollageTrayWords.trayItem(count: tray.items.count)).tag(SourceSet?.some(.tray))
                Divider()
                ForEach(shoots) { Text(library.summary(of: $0).name).tag(SourceSet?.some(.photoshoot($0.record.id))) }
            }
            .labelsHidden()
            Text(selectedCell.map { "Click a final to put it in cell \($0 + 1)." } ?? "Click a final to put it in the next empty cell.")
                .font(Theme.TypeScale.caption).foregroundStyle(.secondary)
            if sourceSet == .tray {
                trayGrid
            } else if shoots.isEmpty {
                Text("This persona has no photoshoot to take finals from.").font(Theme.TypeScale.caption).foregroundStyle(.secondary)
            } else if finals.isEmpty {
                Text("No JPEG finals in this photoshoot's Finals folder.").font(Theme.TypeScale.caption).foregroundStyle(.secondary)
            }
            if sourceSet != .tray { finalsGrid }
        }
        .padding(12)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var finalsGrid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 6)], spacing: 6) {
                ForEach(finals, id: \.self) { key in
                    if let shoot {
                        Thumbnail(url: URL(fileURLWithPath: shoot.record.finalsPath).appending(path: key), fill: true)
                            .frame(width: 84, height: 84).clipped()
                            .overlay { if document.sources.contains(CollageSource(photoshoot: shoot.record.id, final: key)) { Rectangle().stroke(Color.accentColor, lineWidth: 2) } }
                            .contentShape(Rectangle())
                            .onTapGesture { put(CollageSource(photoshoot: shoot.record.id, final: key)) }
                            .help(key)
                    }
                }
            }
        }
    }

    /// COL-M3: the tray's finals, from any photoshoot; one that cannot be used here is dimmed, with why.
    @ViewBuilder private var trayGrid: some View {
        if tray.items.isEmpty {
            Text(CollageTrayWords.empty).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
        } else {
            Button(CollageTrayWords.clear) { tray.clear() }.font(Theme.TypeScale.caption)
        }
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 6)], spacing: 6) {
                ForEach(tray.items, id: \.self) { source in
                    let state = CollageTray.availability(of: source, in: shoots)
                    Group {
                        if case let .ready(url) = state {
                            Thumbnail(url: url, fill: true)
                        } else {
                            Rectangle().fill(Theme.raised).overlay { Image(systemName: "questionmark").foregroundStyle(.secondary) }
                        }
                    }
                    .frame(width: 84, height: 84).clipped()
                    .opacity(state == .gone || state == .notOffered ? 0.4 : 1)
                    .overlay { if document.sources.contains(source) { Rectangle().stroke(Color.accentColor, lineWidth: 2) } }
                    .contentShape(Rectangle())
                    .onTapGesture { if case .ready = state { put(source) } }
                    .help(state == .gone ? "\(source.final): \(CollageTrayWords.gone)"
                          : state == .notOffered ? "\(source.final): \(CollageTrayWords.notOffered)" : source.final)
                    .contextMenu { Button(CollageTrayWords.remove) { tray.remove(source) } }
                }
            }
        }
    }

    /// The tray when it holds finals (a collage started from those that can be used), else the first photoshoot.
    private func startFromTray() {
        guard !tray.items.isEmpty else {
            sourceSet = shoots.first.map { .photoshoot($0.record.id) }
            return
        }
        sourceSet = .tray
        if document.photoshoots.isEmpty, let started = CollageTray.document(from: tray.items, in: shoots) {
            document = started
            selectedCell = document.firstEmpty
        }
    }

    private func put(_ source: CollageSource) {
        guard let index = selectedCell ?? document.firstEmpty else { return }
        document.place(source, at: index)
        selectedCell = document.firstEmpty
        saved = []
    }

    private func loadFinals() async {
        guard let shoot else { finals = []; return }
        let path = shoot.record.finalsPath
        finals = await Task.detached(priority: .userInitiated) {
            let folder = URL(fileURLWithPath: path)
            return Originals.list(path, including: CollageFiles.isFinal).files.map { Originals.key($0, in: folder) }
        }.value
    }

    private func loadPreviews() async {
        let shoots = shoots
        for case let source? in document.sources where previews[source] == nil {
            guard let url = CollageFiles.url(of: source, in: shoots) else { continue }
            let longEdge = Self.previewLongEdge
            let image = await Task.detached(priority: .userInitiated) { CollageFiles.decode(url, longEdge: longEdge) }.value
            guard !Task.isCancelled else { return }
            if let image { previews[source] = image }
        }
    }

    // MARK: Layout, canvas, colour, border and gutter

    /// One row, two with Save Collage staying with the layout, or as many as it takes: never wider than the page.
    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { layoutControls; finishControls; saveButton }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 14) { layoutControls; saveButton }
                HStack(spacing: 14) { finishControls }
            }
            FlowLayout(spacing: 8) { layoutControls; saveButton; finishControls }
        }
        .font(Theme.TypeScale.caption)
    }

    private var saveButton: some View {
        Button(saving ? "Saving\u{2026}" : "Save Collage") { save() }
            .buttonStyle(PrimaryButtonStyle(large: true, alwaysGlitch: true))
            .disabled(saving || document.photoshoots.isEmpty || !hasRoom)
            .help(hasRoom ? "Saves a JPEG and its recipe into the Collages folder of each photoshoot whose finals it uses"
                  : "Border and gutter leave no room for the photos at this size")
    }

    @ViewBuilder private var layoutControls: some View {
        Picker("Layout", selection: Binding(get: { document.recipe.layoutID }, set: { id in
            if let layout = CollageLayout.named(id) { document.use(layout); selectedCell = nil }
        })) {
            ForEach(CollageLayout.all) { Text(CollageEditing.name(of: $0)).tag($0.id) }
        }
        .fixedSize()
        Picker("Canvas", selection: canvasName) {
            ForEach(CollageEditing.aspects, id: \.name) { Text($0.name).tag(String?.some($0.name)) }
            Text("Custom\u{2026}").tag(String?.none)
        }
        .pickerStyle(.segmented).fixedSize()
        if canvasName.wrappedValue == nil { sizeFields }
        HStack(spacing: 6) {
            ColorPicker("Background", selection: background, supportsOpacity: false).fixedSize()
            eyedropper
        }
    }

    /// The preset on the picker, nil for a custom canvas. Custom starts from the size on screen, so nothing moves until
    /// another is typed; a preset is always at the Kit's own long edge.
    private var canvasName: Binding<String?> {
        Binding(get: { CollageEditing.preset(of: document.recipe.canvas) }, set: { name in
            if let aspect = CollageEditing.aspects.first(where: { $0.name == name })?.aspect {
                document.recipe.canvas = CollageCanvas(aspect: aspect)
            } else {
                let (w, h) = document.recipe.canvas.pixelSize
                document.recipe.canvas = CollageEditing.canvas(width: w, height: h)
            }
        })
    }

    private var sizeFields: some View {
        HStack(spacing: 4) {
            TextField("Width", text: $widthText).frame(width: 54).focused($sizeField, equals: .width)
            Text("\u{00D7}")
            TextField("Height", text: $heightText).frame(width: 54).focused($sizeField, equals: .height)
            Text(CollageEditing.sizeWords).foregroundStyle(.secondary).fixedSize()
        }
        .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).monospacedDigit()
        .onSubmit(commitSize)
        .help("The saved JPEG's width and height in pixels, \(CollageEditing.sizeWords); a size outside that is brought to the nearest one allowed")
    }

    private func showSize() {
        let (w, h) = document.recipe.canvas.pixelSize
        widthText = String(w)
        heightText = String(h)
    }

    /// The size typed becomes the canvas's: on Return, on leaving a field, and before a save.
    private func commitSize() {
        guard CollageEditing.preset(of: document.recipe.canvas) == nil else { return }
        let (w, h) = document.recipe.canvas.pixelSize
        let typed = CollageEditing.canvas(width: CollageEditing.side(widthText) ?? w, height: CollageEditing.side(heightText) ?? h)
        if typed.pixelSize != (w, h) {
            document.recipe.canvas = typed
            saved = []
        }
        showSize()
    }

    private var hasRoom: Bool { CollageEditing.hasRoom(document.recipe) }

    private var eyedropper: some View {
        Toggle(isOn: Binding(get: { desk.pickingColour }, set: { on in
            // Esc is a text field's own while one is being typed in, the search above included.
            if on {
                commitSize()
                sizeField = nil
                NSApp.keyWindow?.makeFirstResponder(nil)
            }
            desk.pickingColour = on
        })) {
            Label("Pick from a photo", systemImage: "eyedropper").labelStyle(.iconOnly)
        }
        .toggleStyle(.button)
        .disabled(previewHidden || document.photoshoots.isEmpty)
        .help(previewHidden ? "Not while Public Mode blurs the preview" : "Click a photo in the preview to take its colour for the background (Esc cancels)")
    }

    @ViewBuilder private var finishControls: some View {
        slider("Border", value: $document.recipe.borderPercent)
        slider("Gutter", value: $document.recipe.gutterPercent)
        Picker("Colour", selection: $document.recipe.colorSpace) {
            Text("sRGB").tag(CollageColorSpace.sRGB)
            Text("Display P3").tag(CollageColorSpace.displayP3)
        }
        .fixedSize()
        .help("The saved JPEG's colour space; its profile is embedded")
    }

    private func slider(_ title: String, value: Binding<Double>) -> some View {
        HStack(spacing: 6) {
            Text(title)
            Slider(value: value, in: 0...10, step: 0.5).frame(width: 90)
            Text(String(format: "%.1f%%", value.wrappedValue)).monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
        }
        .help("\(title) as a share of the canvas width")
    }

    private var background: Binding<CGColor> {
        Binding(get: {
            let c = document.recipe.background
            return CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 1)
        }, set: { color in
            guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
                  let parts = color.converted(to: sRGB, intent: .defaultIntent, options: nil)?.components, parts.count >= 3 else { return }
            document.recipe.background = CollageColor(red: Double(parts[0]), green: Double(parts[1]), blue: Double(parts[2]))
        })
    }

    // MARK: The preview: drag in a cell to pan, onto another cell to swap; pinch or the slider to zoom

    /// PUBLIC-BLUR: the collage in the making is blurred while any final placed in it is.
    private var previewHidden: Bool { library.hidesCollageSourcesInPublicMode(document.sources.compactMap { $0 }) }
    private var previewImages: [CGImage?] { document.sources.map { $0.flatMap { previews[$0] } } }

    private var previewRecipe: CollageRecipe {
        var recipe = document.recipe
        recipe.canvas.longEdge = Self.previewLongEdge
        return recipe
    }

    private var preview: some View {
        let recipe = previewRecipe
        let (w, h) = recipe.canvas.pixelSize
        let hidden = previewHidden
        return Group {
            if let rendered = recipe.render(previewImages) {
                Image(decorative: rendered, scale: 1).resizable().interpolation(.high)
                    .publicBlur(hidden: hidden)
            } else {
                Rectangle().fill(Theme.raised)
            }
        }
        .aspectRatio(CGFloat(w) / CGFloat(max(h, 1)), contentMode: .fit)
        .overlay {
            GeometryReader { geo in
                highlights(recipe, size: geo.size).contentShape(Rectangle()).gesture(gestures(recipe, size: geo.size))
                // COL-M4: over the cells, so no click meant for the eyedropper reaches them.
                if desk.pickingColour {
                    Color.clear.contentShape(Rectangle())
                        .pointerStyle(.rectSelection)
                        .gesture(SpatialTapGesture().onEnded { pickColour(at: $0.location, in: geo.size) })
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// A click off the photos picks nothing and the eyedropper stays out.
    private func pickColour(at point: CGPoint, in size: CGSize) {
        guard !previewHidden, let colour = CollageEditing.colour(at: point, in: size, recipe: previewRecipe, images: previewImages) else { return }
        document.recipe.background = colour
        desk.pickingColour = false
        saved = []
    }

    private func highlights(_ recipe: CollageRecipe, size: CGSize) -> some View {
        let scale = size.width / CGFloat(max(recipe.canvas.pixelSize.width, 1))
        return ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(Array(recipe.cellRects.enumerated()), id: \.offset) { index, rect in
                let marked = index == selectedCell || index == dropTarget
                Rectangle()
                    .stroke(marked ? Color.accentColor : Color.clear, style: StrokeStyle(lineWidth: 2, dash: index == dropTarget ? [6, 4] : []))
                    .frame(width: rect.width * scale, height: rect.height * scale)
                    .offset(x: rect.minX * scale, y: rect.minY * scale)
                    .overlay(alignment: .center) {
                        if document.sources.indices.contains(index), document.sources[index] == nil {
                            Text("\(index + 1)").font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                                .frame(width: rect.width * scale, height: rect.height * scale)
                                .offset(x: rect.minX * scale, y: rect.minY * scale)
                        }
                    }
            }
        }
    }

    private func cellSize(_ index: Int, _ recipe: CollageRecipe, size: CGSize) -> CGSize {
        let scale = size.width / CGFloat(max(recipe.canvas.pixelSize.width, 1))
        let rect = recipe.cellRects[index]
        return CGSize(width: rect.width * scale, height: rect.height * scale)
    }

    private func gestures(_ recipe: CollageRecipe, size: CGSize) -> some Gesture {
        let pan = DragGesture(minimumDistance: 0)
            .onChanged { value in
                if drag == nil {
                    guard let from = CollageEditing.cell(at: value.startLocation, in: size, recipe: recipe) else { return }
                    drag = (from, document.recipe.cells[from])
                    selectedCell = from
                }
                guard case let (from, base)? = drag else { return }
                let over = CollageEditing.cell(at: value.location, in: size, recipe: recipe)
                if let over, over != from {
                    dropTarget = over
                    document.recipe.cells[from] = base
                } else {
                    dropTarget = nil
                    guard let source = document.sources[from], let image = previews[source] else { return }
                    document.recipe.cells[from] = CollageEditing.panned(base, by: value.translation, cell: cellSize(from, recipe, size: size),
                                                                        image: CGSize(width: image.width, height: image.height))
                }
            }
            .onEnded { _ in
                if case let (from, base)? = drag, let target = dropTarget {
                    document.recipe.cells[from] = base
                    document.swap(from, target)
                    selectedCell = target
                }
                drag = nil
                dropTarget = nil
                saved = []
                history.settle(document, undo: undoManager)
            }
        let pinch = MagnifyGesture()
            .onChanged { value in
                guard let index = selectedCell, document.recipe.cells.indices.contains(index) else { return }
                if zoomBase == nil { zoomBase = document.recipe.cells[index].zoom }
                document.recipe.cells[index].zoom = (zoomBase ?? 1) * value.magnification
                document.recipe.cells[index] = document.recipe.cells[index].clamped
            }
            .onEnded { _ in
                zoomBase = nil
                history.settle(document, undo: undoManager)
            }
        return pan.simultaneously(with: pinch)
    }

    @ViewBuilder private var cellControls: some View {
        if let index = selectedCell, document.recipe.cells.indices.contains(index) {
            HStack(spacing: 10) {
                Text("Cell \(index + 1)")
                Text("Zoom")
                Slider(value: Binding(get: { document.recipe.cells[index].zoom },
                                      set: { document.recipe.cells[index].zoom = $0; document.recipe.cells[index] = document.recipe.cells[index].clamped }),
                       in: 1...CollageCell.maxZoom).frame(width: 160)
                Button("Centre") { document.recipe.cells[index].offset = .zero; document.recipe.cells[index].zoom = 1 }
                Button("Empty Cell") { document.sources[index] = nil; document.recipe.cells[index] = CollageCell() }
                    .disabled(document.sources[index] == nil)
                Spacer()
            }
            .font(Theme.TypeScale.caption)
        } else {
            Text("Drag inside a cell to move its photo, drag it onto another cell to swap them, pinch or click a cell to zoom.")
                .font(Theme.TypeScale.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Save

    private func save() {
        commitSize()
        guard hasRoom else { return }
        let document = document, shoots = shoots, scope = scope
        saving = true
        Task {
            let result = await Task.detached(priority: .userInitiated) { CollageFiles.save(document, shoots: shoots) }.value
            saved = result.lines
            if !result.written.isEmpty {
                clean = document
                if let scope { desk.saved(document, scope: scope) }
            }
            saving = false
        }
    }
}
