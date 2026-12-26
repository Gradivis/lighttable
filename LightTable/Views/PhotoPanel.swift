import SwiftUI

/// A left-docked panel whose trailing edge drags: 240 pt up to half the window, remembered per scene under `key`.
/// The mirror of `ResizableEdge`, which docks at the right.
struct ResizableLeadingPanel: ViewModifier {
    @SceneStorage private var stored: Double
    @State private var dragStart: Double?
    @State private var hovering = false

    init(key: String) {
        _stored = SceneStorage(wrappedValue: Double(EditPanel.width), key)
    }

    private var windowWidth: CGFloat { NSApp.keyWindow?.frame.width ?? 2000 }

    func body(content: Content) -> some View {
        content
            .frame(width: PhotoPanelModel.clampedWidth(CGFloat(stored), window: windowWidth))
            .overlay(alignment: .trailing) { handle }
    }

    private var handle: some View {
        PanelEdgeLine(lit: hovering || dragStart != nil, alignment: .trailing)
            .onHover { hovering = $0 }
            .pointerStyle(.columnResize)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    let start = dragStart ?? stored
                    dragStart = start
                    stored = Double(PhotoPanelModel.clampedWidth(CGFloat(start) + drag.translation.width, window: windowWidth))
                }
                .onEnded { _ in dragStart = nil })
    }
}

/// The loupe's left rail (outermost): its one button shows or hides the Photo panel, wherever that is docked (PNL1; the
/// panel itself is drawn by the loupe's sidebars, DockSidebar.swift). The panel's state is the loupe's `loupe.photoPanel`.
struct PhotoRail: View {
    @Binding var panel: PhotoPanelModel
    /// NAV1: the Navigator panel's switch (the loupe's `loupe.navigatorShown`).
    @Binding var navigatorOpen: Bool
    /// HIST1: the Histogram panel's switch (the loupe's `loupe.histogramShown`).
    @Binding var histogramOpen: Bool
    /// VEC1: the Vectorscope panel's switch (the loupe's `loupe.vectorscopeShown`).
    @Binding var vectorscopeOpen: Bool

    var body: some View {
        let open = panel.isOpen
        return VStack(spacing: 4) {
            Button { panel.isOpen.toggle() } label: {
                Image(systemName: "list.star").font(.system(size: 15, weight: .regular))
                    .frame(width: LoupeBars.railWidth, height: 40)
                    .background(Color.white.opacity(open ? 0.18 : 0), in: RoundedRectangle(cornerRadius: 6))
                    .glitchHighlight(open)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.85))
            .hoverMessage(open ? "Close the photo panel" : "Open the photo panel: rating, content rating, licensing, info")
            .accessibilityLabel(open ? "Close the photo panel" : "Open the photo panel")
            Button { navigatorOpen.toggle() } label: {
                Image(systemName: "viewfinder").font(.system(size: 15, weight: .regular))
                    .frame(width: LoupeBars.railWidth, height: 40)
                    .background(Color.white.opacity(navigatorOpen ? 0.18 : 0), in: RoundedRectangle(cornerRadius: 6))
                    .glitchHighlight(navigatorOpen)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.85))
            .hoverMessage(navigatorOpen ? "Close the navigator" : "Open the navigator: the whole photo, where you are zoomed in")
            .accessibilityLabel(navigatorOpen ? "Close the navigator" : "Open the navigator")
            Button { histogramOpen.toggle() } label: {
                Image(systemName: "chart.bar.xaxis").font(.system(size: 15, weight: .regular))
                    .frame(width: LoupeBars.railWidth, height: 40)
                    .background(Color.white.opacity(histogramOpen ? 0.18 : 0), in: RoundedRectangle(cornerRadius: 6))
                    .glitchHighlight(histogramOpen)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.85))
            .hoverMessage(histogramOpen ? HistogramWords.close : HistogramWords.openHelp)
            .accessibilityLabel(histogramOpen ? HistogramWords.close : HistogramWords.open)
            Button { vectorscopeOpen.toggle() } label: {
                Image(systemName: "scope").font(.system(size: 15, weight: .regular))
                    .frame(width: LoupeBars.railWidth, height: 40)
                    .background(Color.white.opacity(vectorscopeOpen ? 0.18 : 0), in: RoundedRectangle(cornerRadius: 6))
                    .glitchHighlight(vectorscopeOpen)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.85))
            .hoverMessage(vectorscopeOpen ? VectorscopeWords.close : VectorscopeWords.openHelp)
            .accessibilityLabel(vectorscopeOpen ? VectorscopeWords.close : VectorscopeWords.open)
            Spacer(minLength: 0)
        }
        .padding(.top, 8)
        .frame(width: LoupeBars.railWidth)
        .frame(maxHeight: .infinity)
        .glassEffect(.regular, in: Rectangle())
        .navigationTag("originalLoupe.photoRail")
    }
}

/// The photo management panel: collapsible sections that can be dragged into a new order.
struct PhotoPanel: View {
    @Binding var panel: PhotoPanelModel
    let marks: OriginalLoupeModel.Marks
    let command: (OriginalLoupeModel.Command) -> Void
    /// Decision mode: the rating control's clicks decide (DK1).
    var deciding = false
    let url: URL
    var reordering = false
    /// LIC1a: nil for the example photoshoot.
    var licensing: PhotoLicensing?
    /// AN1: a final's caption and keywords, editable, at the top of Info.
    var describes = false
    var typing: Binding<String?> = .constant(nil)
    /// VC1d: the loupe's versions of the photo (the strip's), so Licensing reads again when they change.
    var versionsSeen: ImageVersions?
    /// Decision mode: the rating control's X (flag for deletion) is for originals only.
    var canFlag = true
    @State private var reorder = LiveReorderState()
    @State private var info: PhotoDetails?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(panel.order, id: \.self) { section in
                    PhotoPanelSection(section: section, panel: $panel, marks: marks, command: command, info: info,
                                      licensing: licensing, url: url, describes: describes, typing: typing, versionsSeen: versionsSeen,
                                      canFlag: canFlag, deciding: deciding, reorder: reorder, gripShown: reordering || reorder.isDragging)
                }
            }
            // PNL1: the dock's box gives the panel its padding at the sides. SCROLL1: room for the scroller, as Edit.
            .padding(.vertical, 4)
            .padding(.trailing, ChromeStyle.scrollerGutter)
            .panelScrollers()
        }
        .scrollIndicators(.automatic)
        // Once per photo, off the main thread; the last photo's facts go at once so they are never shown for the wrong one.
        .task(id: url) {
            info = nil
            let read = await Task.detached(priority: .utility) { PhotoDetails.read(url) }.value
            if !Task.isCancelled { info = read }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.trailing, 6)
        .navigationTag("originalLoupe.photoPanel")
    }
}

private struct PhotoPanelSection: View {
    let section: PhotoPanelModel.Section
    @Binding var panel: PhotoPanelModel
    let marks: OriginalLoupeModel.Marks
    let command: (OriginalLoupeModel.Command) -> Void
    let info: PhotoDetails?
    let licensing: PhotoLicensing?
    let url: URL
    let describes: Bool
    let typing: Binding<String?>
    let versionsSeen: ImageVersions?
    let canFlag: Bool
    let deciding: Bool
    let reorder: LiveReorderState
    let gripShown: Bool

    private var collapsed: Bool { panel.collapsed.contains(section) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if !collapsed { bodyContent.padding(.leading, 4).padding(.bottom, 8) }
        }
        .liveReorderRow(reorder, id: section.rawValue)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Button { panel.toggleCollapsed(section) } label: {
                HStack(spacing: 6) {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down").font(.system(size: 9, weight: .semibold)).frame(width: 10)
                    Image(systemName: section.symbol).font(.system(size: 11)).frame(width: 16)
                    // Wraps between words only: the panel's least width is measured from the longest title word.
                    Text(section.title).font(.system(size: PhotoPanelModel.titleFontSize, weight: .semibold))
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                        .layoutPriority(1)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverMessage(collapsed ? "Show \(section.title)" : "Hide \(section.title)")
            grip
        }
        .foregroundStyle(.white.opacity(0.7))
        .frame(minHeight: 26)
    }

    /// Seen only while the pointer is over the panel or a drag is under way; it holds its place so nothing shifts.
    private var grip: some View {
        Image(systemName: "line.3.horizontal").font(.system(size: 9)).foregroundStyle(Color.white.opacity(0.5))
            .frame(width: 18, height: 26)
            .contentShape(Rectangle())
            .opacity(gripShown ? 1 : 0)
            .allowsHitTesting(gripShown)
            .liveReorderGrip(reorder, id: section.rawValue, ids: panel.order.map(\.rawValue)) { from, to in
                panel.order = panel.moved(panel.order[from], toIndex: to)
            }
            .hoverMessage("Drag to change the order of this section")
    }

    @ViewBuilder
    private var bodyContent: some View {
        switch section {
        case .rating: stars
        case .contentRating: flags
        case .licensing: LicensingSection(licensing: licensing, url: url, versionsSeen: versionsSeen)
        case .info:
            VStack(alignment: .leading, spacing: 8) {
                if describes { CaptionEditor(url: url, typing: typing) }
                PhotoInfoView(info: info ?? PhotoDetails(), preset: marks.preset?.name)
            }
        }
    }

    private var stars: some View {
        RatingControl(marks: DecisionMarks(stars: marks.quality, flagged: marks.flagged), canFlag: canFlag, deciding: deciding, size: 14,
                      rate: { command(.rate($0)) }, flag: { command(.apply($0 ? .flag : .unflag)) })
    }

    private var flags: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(ContentFlag.allCases, id: \.self) { flag in
                Toggle(flag.label, isOn: Binding(get: { marks.content.contains(flag.rawValue) },
                                                 set: { command(.content(flag, $0)) }))
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    .focusable(false)
            }
        }
    }
}

/// Darkroom's photo-info look: four thin-line icons with their values between hairline dividers, then a hairline-separated list.
private struct PhotoInfoView: View {
    let info: PhotoDetails
    /// ED1: the Preset last applied in the editor, from picks.json; no row when there is none.
    var preset: String?

    private var hairline: Color { Theme.panelRule() }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(info.cells.enumerated()), id: \.offset) { index, cell in
                    if index > 0 { Rectangle().fill(hairline).frame(width: 0.5, height: 34) }
                    VStack(spacing: 3) {
                        Image(systemName: cell.symbol).font(.system(size: 15, weight: .thin))
                        Text(cell.text).font(.system(size: 11, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.6)
                        Text(cell.caption).font(.system(size: 8)).foregroundStyle(.white.opacity(0.4))
                    }
                    .frame(maxWidth: .infinity)
                    .opacity(cell.isMissing ? 0.3 : 0.85)
                }
            }
            .padding(.vertical, 8)
            ForEach(info.rows + (preset.map { [PhotoDetails.Row(key: EditWords.lastPresetInfo, value: $0)] } ?? []), id: \.key) { row in
                Rectangle().fill(hairline).frame(height: 0.5)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(row.key).font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
                    Spacer(minLength: 0)
                    Text(row.value).font(.system(size: 11, design: .monospaced)).foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.trailing).textSelection(.enabled)
                }
                .padding(.vertical, 5)
            }
        }
    }
}
