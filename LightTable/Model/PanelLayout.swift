//
//  PanelLayout.swift
//  LightTable
//
//  PNL1: which loupe panels sit in the left and right sidebars, in what order,
//  how tall each is, and which are folded to their header. Kept in preferences.json under `panelLayout` (file only, like
//  `panelOrder`), versioned; keys this version doesn't know survive a save, and a value it can't read is the default
//  layout: Photo, Navigator, Vectorscope (folded), Histogram and Presets on the left, Edit alone on the right.
//  Everything here is plain logic, so it is tested without a window (PanelLayoutTests); the views are DockSidebar.swift.
// 
//

import CoreGraphics
import Foundation
import Observation

/// A panel the loupe can dock.
enum DockPanel: String, CaseIterable, Sendable {
    case photo, presets, edit, navigator, histogram, vectorscope

    var isBuilt: Bool { true }
    /// The Edit panel never folds away (earlier feedback); the others fold to their header.
    var collapsible: Bool { self != .edit }
    /// Boxed panels draw a header (grip, fold, title, menu) inside a rounded box; the Edit panel keeps its own title row.
    var boxed: Bool { self != .edit }
    var title: String { DockWords.title(self) }

    var minimumHeight: CGFloat {
        switch self {
        case .photo: 120
        case .presets: EditPanel.presetsBoxMinimumHeight
        case .edit: 240
        case .navigator: 120
        case .histogram: 80
        case .vectorscope: 100
        }
    }

    /// Its height while another panel below it takes the rest. Presets' is the fixed box height it always had.
    var defaultHeight: CGFloat {
        switch self {
        case .photo: 320
        case .presets: EditPanel.presetsBoxHeight
        case .edit: 420
        case .navigator: 200
        case .histogram: 140
        case .vectorscope: 220
        }
    }

    /// Which switch shows it: the left rail's buttons for the Photo panel, the Navigator, the Histogram and the
    /// Vectorscope, the Develop tool for the editing ones.
    func isShown(photoOpen: Bool, editorOpen: Bool, navigatorOpen: Bool = false, histogramOpen: Bool = false,
                 vectorscopeOpen: Bool = false) -> Bool {
        switch self {
        case .photo: photoOpen
        case .presets, .edit: editorOpen
        case .navigator: navigatorOpen
        case .histogram: histogramOpen
        case .vectorscope: vectorscopeOpen
        }
    }
}

enum DockSide: String, CaseIterable, Sendable {
    case left, right

    var other: DockSide { self == .left ? .right : .left }
}

/// Where a dragged panel would land: in `side`, just above `before` (nil: at the foot).
struct DockDrop: Equatable {
    var side: DockSide
    var before: DockPanel?

    /// The sidebar is the window half the pointer is in (so a hidden sidebar can still be dropped on); the place is above
    /// the first shown panel whose middle is below the pointer, the dragged one left out.
    static func target(at point: CGPoint, splitX: CGFloat, shown: [DockSide: [DockPanel]], frames: [DockPanel: CGRect],
                       dragging: DockPanel) -> DockDrop {
        let side: DockSide = point.x < splitX ? .left : .right
        let others = (shown[side] ?? []).filter { $0 != dragging }
        return DockDrop(side: side, before: others.first { (frames[$0]?.midY ?? .infinity) > point.y })
    }
}

struct PanelLayout: Equatable {
    static let preferencesKey = "panelLayout"
    static let currentVersion = 1
    /// 2: Navigator, Histogram, Vectorscope and Presets in the right sidebar. A file without it is
    /// rearranged on reading; every save carries it, so what he moves afterwards stays.
    static let arrangement = 2
    private static let rightColumn: [DockPanel] = [.navigator, .histogram, .vectorscope, .presets]
    /// The space between two panels, which is also the divider that resizes them (as between Presets and Edit before).
    static let gap: CGFloat = EditPanel.boxesSpacing
    /// A folded boxed panel: its padding and its header.
    static let collapsedHeight: CGFloat = EditPanel.presetsBoxPadding * 2 + EditPanel.presetsTitleHeight

    var left: [DockPanel] = [.photo, .navigator, .vectorscope, .histogram, .presets]
    var right: [DockPanel] = [.edit]
    /// Heights he dragged to; a panel without one has its default.
    var heights: [DockPanel: CGFloat] = [:]
    var collapsed: Set<DockPanel> = [.vectorscope]

    static let standard = PanelLayout()

    init() {}

    func panels(_ side: DockSide) -> [DockPanel] { side == .left ? left : right }

    func side(of panel: DockPanel) -> DockSide? {
        left.contains(panel) ? .left : right.contains(panel) ? .right : nil
    }

    /// The panels of `side` that are showing, top to bottom.
    func shown(_ side: DockSide, photoOpen: Bool, editorOpen: Bool, navigatorOpen: Bool = false, histogramOpen: Bool = false,
               vectorscopeOpen: Bool = false) -> [DockPanel] {
        panels(side).filter {
            $0.isBuilt && $0.isShown(photoOpen: photoOpen, editorOpen: editorOpen, navigatorOpen: navigatorOpen, histogramOpen: histogramOpen,
                                     vectorscopeOpen: vectorscopeOpen)
        }
    }

    // MARK: Moving

    /// `panel` taken out of wherever it is and put in `side` just above `before` (at the foot when nil or not there).
    func moving(_ panel: DockPanel, to side: DockSide, before: DockPanel?) -> PanelLayout {
        var out = self
        out.left.removeAll { $0 == panel }
        out.right.removeAll { $0 == panel }
        var list = out.panels(side)
        if let before, before != panel, let at = list.firstIndex(of: before) { list.insert(panel, at: at) } else { list.append(panel) }
        if side == .left { out.left = list } else { out.right = list }
        return out
    }

    /// One place up or down among the panels `shown` on its side; unchanged at either end.
    func movingUp(_ panel: DockPanel, among shown: [DockPanel]) -> PanelLayout {
        guard let side = side(of: panel), let at = shown.firstIndex(of: panel), at > 0 else { return self }
        return moving(panel, to: side, before: shown[at - 1])
    }

    func movingDown(_ panel: DockPanel, among shown: [DockPanel]) -> PanelLayout {
        guard let side = side(of: panel), let at = shown.firstIndex(of: panel), at + 1 < shown.count else { return self }
        return moving(panel, to: side, before: at + 2 < shown.count ? shown[at + 2] : nil)
    }

    func togglingCollapse(_ panel: DockPanel) -> PanelLayout {
        guard panel.collapsible else { return self }
        var out = self
        if out.collapsed.contains(panel) { out.collapsed.remove(panel) } else { out.collapsed.insert(panel) }
        return out
    }

    // MARK: Heights

    /// Each of `panels` (one sidebar's shown panels, top to bottom) in `available` points, gaps included: a folded panel
    /// is its header, the last open one takes what is left (so a panel alone fills the sidebar), the others keep their
    /// height, given up from the lowest one first when the last would fall below its minimum.
    func heights(_ panels: [DockPanel], available: CGFloat) -> [DockPanel: CGFloat] {
        var out: [DockPanel: CGFloat] = [:]
        let space = available - Self.gap * CGFloat(max(panels.count - 1, 0))
        let open = panels.filter { !collapsed.contains($0) }
        for panel in panels where collapsed.contains(panel) { out[panel] = Self.collapsedHeight }
        guard let filler = open.last else { return out }
        let folded = Self.collapsedHeight * CGFloat(panels.count - open.count)
        let fixed = open.dropLast()
        for panel in fixed { out[panel] = max(panel.minimumHeight, heights[panel] ?? panel.defaultHeight) }
        let room = space - folded - filler.minimumHeight
        var excess = fixed.reduce(0) { $0 + (out[$1] ?? 0) } - room
        for panel in fixed.reversed() where excess > 0 {
            let cut = min(excess, (out[panel] ?? 0) - panel.minimumHeight)
            out[panel, default: 0] -= cut
            excess -= cut
        }
        out[filler] = max(filler.minimumHeight, space - folded - fixed.reduce(0) { $0 + (out[$1] ?? 0) })
        return out
    }

    /// The open panels either side of the divider under `above`, nil when one side has none (nothing to resize).
    func resizePair(below above: DockPanel, in panels: [DockPanel]) -> (upper: DockPanel, lower: DockPanel)? {
        guard let at = panels.firstIndex(of: above) else { return nil }
        let upper = panels[...at].last { !collapsed.contains($0) }
        let lower = panels[(at + 1)...].first { !collapsed.contains($0) }
        guard let upper, let lower else { return nil }
        return (upper, lower)
    }

    /// The divider under `above` dragged by `delta` points (down is positive). The panel above grows; the one below gives
    /// the room (the last open one through taking what is left), each held to its minimum.
    func resized(below above: DockPanel, in panels: [DockPanel], by delta: CGFloat, available: CGFloat) -> PanelLayout {
        guard let pair = resizePair(below: above, in: panels) else { return self }
        let now = heights(panels, available: available)
        let upper = now[pair.upper] ?? pair.upper.minimumHeight
        let lower = now[pair.lower] ?? pair.lower.minimumHeight
        let change = min(max(delta, pair.upper.minimumHeight - upper), lower - pair.lower.minimumHeight)
        var out = self
        out.heights[pair.upper] = upper + change
        if pair.lower != panels.last(where: { !collapsed.contains($0) }) { out.heights[pair.lower] = lower - change }
        return out
    }

    // MARK: The file

    /// The value as preferences.json holds it; nil (the default layout) for anything it can't trust: not an object, a
    /// newer version, sides that are not lists of names, or a panel named twice. Names this version doesn't know are
    /// skipped; a built panel named nowhere goes back to its default side, above the next of its default neighbours there
    /// (so a file from before HIST1 gains the Histogram above Presets, and Edit stays the one taking the rest), else at the foot.
    init?(json: Any?) {
        guard let object = json as? [String: Any] else { return nil }
        if let version = object["version"] { guard let number = version as? Int, number <= Self.currentVersion else { return nil } }
        guard let left = object["left"] as? [Any], let right = object["right"] as? [Any] else { return nil }
        let leftNames = left.compactMap { $0 as? String }, rightNames = right.compactMap { $0 as? String }
        guard leftNames.count == left.count, rightNames.count == right.count else { return nil }
        let leftPanels = leftNames.compactMap(DockPanel.init(rawValue:)), rightPanels = rightNames.compactMap(DockPanel.init(rawValue:))
        guard Set(leftPanels + rightPanels).count == leftPanels.count + rightPanels.count else { return nil }
        self.left = leftPanels
        self.right = rightPanels
        for side in DockSide.allCases {
            // The sides a saved file was written against, so a new default moves nothing a user already has.
            let standard = side == .left ? [.photo] : Self.rightColumn + [.edit]
            for (at, panel) in standard.enumerated() where panel.isBuilt && self.side(of: panel) == nil {
                self = moving(panel, to: side, before: standard[(at + 1)...].first { panels(side).contains($0) })
            }
        }
        for (name, value) in object["heights"] as? [String: Any] ?? [:] {
            guard let panel = DockPanel(rawValue: name), let number = value as? NSNumber, number.doubleValue.isFinite,
                  CFGetTypeID(number) != CFBooleanGetTypeID() else { continue }
            heights[panel] = CGFloat(number.doubleValue)
        }
        collapsed = Set(((object["collapsed"] as? [Any]) ?? []).compactMap { ($0 as? String).flatMap(DockPanel.init(rawValue:)) }
            .filter(\.collapsible))
        if (object["arrangement"] as? Int ?? 1) < Self.arrangement {
            self.left.removeAll(where: Self.rightColumn.contains)
            self.right = Self.rightColumn + self.right.filter { !Self.rightColumn.contains($0) }
            collapsed.subtract(Self.rightColumn)
            collapsed.formUnion([.histogram, .vectorscope])
        }
    }

    var json: [String: Any] {
        ["version": Self.currentVersion, "arrangement": Self.arrangement, "left": left.map(\.rawValue), "right": right.map(\.rawValue),
         "heights": Dictionary(uniqueKeysWithValues: heights.map { ($0.key.rawValue, Double($0.value)) }),
         "collapsed": collapsed.map(\.rawValue).sorted()]
    }

    static func load(from store: PreferencesStore) -> PanelLayout {
        PanelLayout(json: store.object(forKey: preferencesKey)) ?? .standard
    }

    /// Written over what the file holds, so its other keys (a newer LightTable's) stay.
    static func save(_ layout: PanelLayout, to store: PreferencesStore) {
        var out = store.object(forKey: preferencesKey) as? [String: Any] ?? [:]
        for (key, value) in layout.json { out[key] = value }
        store.set(out, forKey: preferencesKey)
    }
}

/// The live layout the loupe draws. `layout` may be set freely while a divider is dragged; `change` and `save` write it.
@MainActor @Observable
final class DockLayoutStore {
    static let shared = DockLayoutStore(store: .shared)

    @ObservationIgnored private let store: PreferencesStore
    var layout: PanelLayout

    init(store: PreferencesStore) {
        self.store = store
        layout = PanelLayout.load(from: store)
    }

    func change(_ new: PanelLayout) {
        guard new != layout else { return }
        layout = new
        save()
    }

    func save() { PanelLayout.save(layout, to: store) }
}

/// SM1: Shift+Tab hides every side panel (the loupe's sidebars, the photoshoot screen's info column) and shows them
/// again, as in Lightroom. For the running app only, never saved. Tab itself does nothing new.
@MainActor @Observable
final class SidePanels {
    static let shared = SidePanels()
    var hidden = false

    func toggle() { hidden.toggle() }

    /// Shift+Tab: AppKit's back-tab character, or a Tab with Shift held.
    nonisolated static func isToggle(characters: String, shift: Bool) -> Bool {
        characters == "\u{19}" || (characters == "\t" && shift)
    }
}

// PLACEHOLDER WORDING: The user to change.
enum DockWords {
    static func title(_ panel: DockPanel) -> String {
        switch panel {
        case .photo: "Photo"
        case .presets: EditWords.presets
        case .edit: EditWords.title
        case .navigator: "Navigator"
        case .histogram: "Histogram"
        case .vectorscope: "Vectorscope"
        }
    }

    static func moveTo(_ side: DockSide) -> String { side == .left ? "Move to Left Sidebar" : "Move to Right Sidebar" }
    static let moveUp = "Move Up"
    static let moveDown = "Move Down"
    static let collapse = "Fold Away"
    static let expand = "Unfold"
    static let reset = "Reset Panel Layout"
    static let menuHelp = "Move this panel to the other sidebar or up and down"
    static let gripHelp = "Drag to move this panel to the other sidebar or up and down"
    static func foldHelp(collapsed: Bool) -> String { collapsed ? "Show this panel" : "Fold this panel to its title" }
    static let dividerHelp = "Drag to share the height between these panels"

    static var all: [String] {
        DockPanel.allCases.map(title) + DockSide.allCases.map(moveTo)
            + [moveUp, moveDown, collapse, expand, reset, menuHelp, gripHelp, foldHelp(collapsed: true), foldHelp(collapsed: false), dividerHelp]
    }
}

/// RST1: an item of a panel's own at the top of its header menu (the Presets box's Show Presets Folder).
struct DockMenuItem: Identifiable {
    let title: String
    let run: () async -> Void
    var id: String { title }
}
