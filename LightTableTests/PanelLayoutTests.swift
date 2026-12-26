//
//  PanelLayoutTests.swift
//  LightTableTests
//
//  PNL1: the dock layout as plain logic. The default is exactly the layout
//  before PNL1; panels move between sidebars and within one; the height is shared (a panel alone fills, minimums hold,
//  the divider moves one pair); folding; a drag's drop place; and preferences.json: a round trip, unknown keys kept, a
//  bad value read as the default. Unique temporary folders only; nothing is deleted.
//

import CoreGraphics
import LightTableKit
import SwiftUI
import XCTest

extension PanelLayout {
    /// The default before 2026-12-07, kept as a fixture: the moving, folding and height rules are tested over it.
    static var spread: PanelLayout {
        var layout = PanelLayout()
        layout.left = [.photo, .navigator]
        layout.right = [.histogram, .vectorscope, .presets, .edit]
        layout.collapsed = [.navigator]
        layout.heights = [:]
        return layout
    }
}

@MainActor
final class PanelLayoutTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTablePanelLayout/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        SaveNotice.shared.reset()
    }

    override func tearDown() { SaveNotice.shared.reset() }

    private var file: URL { folder.appending(path: PreferencesStore.fileName) }

    // MARK: The default

    func testTheDefaultHasTheViewingPanelsAndPresetsOnTheLeftAndEditAloneOnTheRight() {
        let layout = PanelLayout.standard
        XCTAssertEqual(layout.left, [.photo, .navigator, .vectorscope, .histogram, .presets])
        XCTAssertEqual(layout.right, [.edit])
        XCTAssertEqual(layout.collapsed, [.vectorscope], "Navigator, Histogram and Presets open")
        XCTAssertTrue(layout.heights.isEmpty)
        XCTAssertEqual(layout.heights([.edit], available: 570)[.edit], 570, "the sliders start at the top")
        XCTAssertEqual(PanelLayout.gap, EditPanel.boxesSpacing)
    }

    /// Sidebar heights from the smallest window (about 350) to a full screen: every panel keeps its minimum, so none
    /// draws over another; from a 1280 by 820 window (about 570) up, the left column fits without scrolling.
    func testTheDefaultLeftColumnKeepsItsMinimumsAtEverySize() {
        let layout = PanelLayout.standard, panels: [DockPanel] = [.navigator, .vectorscope, .histogram, .presets]
        for available: CGFloat in [350, 570, 780, 1100] {
            let heights = layout.heights(panels, available: available)
            for panel in panels where !layout.collapsed.contains(panel) {
                XCTAssertGreaterThanOrEqual(heights[panel] ?? 0, panel.minimumHeight, "\(panel) at \(available)")
            }
            let used = heights.values.reduce(0, +) + PanelLayout.gap * CGFloat(panels.count - 1)
            if available >= 570 { XCTAssertEqual(used, available, "\(available)") }
        }
    }

    /// The box as drawn, offered no height at all, asks for no more than the panel's minimum.
    func testThePresetsPanelsMinimumHoldsWhatItDraws() async throws {
        let raw = folder.appending(path: "A.CR3")
        try Data("raw".utf8).write(to: raw)
        let opened = try await EditSession.open(raw, catalogue: ControlCatalogue([]), environment: FakeCropEngine().environment) { true }
        let session = try XCTUnwrap(opened)
        let context = DockContext(store: DockLayoutStore(store: PreferencesStore(folder: nil)), drag: DockDragState(),
                                  reordering: false, shown: [:])
        let box = DockPanelFrame(panel: .presets, context: context) {
            PresetsView(presets: EditPresetPanel(list: { EditPresetListing() }), session: session,
                        catalogue: ControlCatalogue([]), typing: .constant(nil))
        }
        let asked = NSHostingController(rootView: box).sizeThatFits(in: CGSize(width: 280, height: 0)).height
        XCTAssertLessThanOrEqual(asked, DockPanel.presets.minimumHeight)
    }

    func testASavedLayoutIsRearrangedOnceAndThenKeptAsHeLeavesIt() throws {
        let saved: [String: Any] = ["version": 1, "left": ["photo", "navigator", "histogram", "presets"], "right": ["vectorscope", "edit"],
                                    "collapsed": ["navigator", "photo"], "heights": ["presets": 333]]
        let once = try XCTUnwrap(PanelLayout(json: saved))
        XCTAssertEqual(once.left, [.photo])
        XCTAssertEqual(once.right, [.navigator, .histogram, .vectorscope, .presets, .edit])
        XCTAssertEqual(once.collapsed, [.photo, .histogram, .vectorscope])
        XCTAssertEqual(once.heights, [.presets: 333])
        let his = once.moving(.presets, to: .left, before: nil).togglingCollapse(.histogram)
        XCTAssertEqual(PanelLayout(json: his.json), his)
    }

    func testEachPanelShowsWithItsOwnSwitchWhereverItIsDocked() {
        let layout = PanelLayout.spread
        XCTAssertEqual(layout.shown(.left, photoOpen: true, editorOpen: false), [.photo])
        XCTAssertEqual(layout.shown(.left, photoOpen: false, editorOpen: true), [])
        XCTAssertEqual(layout.shown(.right, photoOpen: true, editorOpen: false), [], "the editing panels follow the Develop tool")
        XCTAssertEqual(layout.shown(.right, photoOpen: false, editorOpen: true), [.presets, .edit])
        let moved = layout.moving(.photo, to: .right, before: nil).moving(.navigator, to: .left, before: nil)
        XCTAssertEqual(moved.shown(.right, photoOpen: true, editorOpen: false), [.photo])
        XCTAssertEqual(moved.shown(.left, photoOpen: true, editorOpen: true), [], "the Navigator waits for its own switch")
    }

    // MARK: Moving

    func testAPanelMovesToTheOtherSidebarAboveAnotherOrAtTheFoot() {
        let layout = PanelLayout.spread
        let above = layout.moving(.photo, to: .right, before: .edit)
        XCTAssertEqual(above.left, [.navigator])
        XCTAssertEqual(above.right, [.histogram, .vectorscope, .presets, .photo, .edit])
        let foot = layout.moving(.presets, to: .left, before: nil)
        XCTAssertEqual(foot.left, [.photo, .navigator, .presets])
        XCTAssertEqual(foot.right, [.histogram, .vectorscope, .edit])
        XCTAssertEqual(layout.moving(.presets, to: .left, before: .presets).left, [.photo, .navigator, .presets], "onto itself: the foot")
        XCTAssertEqual(layout.moving(.presets, to: .left, before: .edit).left, [.photo, .navigator, .presets], "a place in the other sidebar: the foot")
    }

    func testAPanelMovesWithinItsSidebar() {
        let layout = PanelLayout.spread
        XCTAssertEqual(layout.moving(.edit, to: .right, before: .presets).right, [.histogram, .vectorscope, .edit, .presets])
        XCTAssertEqual(layout.moving(.presets, to: .right, before: nil).right, [.histogram, .vectorscope, .edit, .presets])
        let shown: [DockPanel] = [.presets, .edit]
        XCTAssertEqual(layout.movingDown(.presets, among: shown).right, [.histogram, .vectorscope, .edit, .presets])
        XCTAssertEqual(layout.movingUp(.edit, among: shown).right, [.histogram, .vectorscope, .edit, .presets])
        XCTAssertEqual(layout.movingUp(.presets, among: shown), layout, "already at the top")
        XCTAssertEqual(layout.movingDown(.edit, among: shown), layout, "already at the foot")
        let three = layout.moving(.photo, to: .right, before: nil)
        XCTAssertEqual(three.movingDown(.presets, among: [.presets, .edit, .photo]).right, [.histogram, .vectorscope, .edit, .presets, .photo])
    }

    func testEveryPanelStaysInExactlyOnePlace() {
        var layout = PanelLayout.spread
        for (panel, side) in [(DockPanel.edit, DockSide.left), (.photo, .right), (.presets, .left), (.edit, .right), (.photo, .left)] {
            layout = layout.moving(panel, to: side, before: layout.panels(side).first)
            let all = layout.left + layout.right
            XCTAssertEqual(all.count, Set(all).count)
            XCTAssertEqual(Set(all), [.photo, .presets, .edit, .navigator, .histogram, .vectorscope])
        }
    }

    // MARK: Folding

    func testEditNeverFoldsAndAFoldedPanelIsItsHeader() {
        let layout = PanelLayout.spread
        XCTAssertEqual(layout.togglingCollapse(.edit), layout, "the Edit panel is not collapsible")
        let folded = layout.togglingCollapse(.presets)
        XCTAssertEqual(folded.collapsed, [.navigator, .presets])
        let heights = folded.heights([.presets, .edit], available: 900)
        XCTAssertEqual(heights[.presets], PanelLayout.collapsedHeight)
        XCTAssertEqual(heights[.edit], 900 - PanelLayout.gap - PanelLayout.collapsedHeight, "the open one takes the room")
        XCTAssertEqual(folded.togglingCollapse(.presets), layout)
    }

    // MARK: Heights

    func testAPanelAloneFillsItsSidebar() {
        let layout = PanelLayout.spread
        XCTAssertEqual(layout.heights([.photo], available: 700)[.photo], 700)
        XCTAssertEqual(layout.heights([.edit], available: 700)[.edit], 700)
        XCTAssertEqual(layout.heights([.presets], available: 700)[.presets], 700, "Presets alone fills too")
    }

    func testTheMinimumsHoldInAShortSidebar() {
        var layout = PanelLayout.spread
        layout.heights[.presets] = 600
        let heights = layout.heights([.presets, .edit], available: 600)
        XCTAssertEqual(heights[.edit], DockPanel.edit.minimumHeight, "the last one keeps its minimum")
        XCTAssertEqual(heights[.presets], 600 - PanelLayout.gap - DockPanel.edit.minimumHeight, "the one above gives the room")
        layout.heights[.presets] = 10
        XCTAssertEqual(layout.heights([.presets, .edit], available: 900)[.presets], DockPanel.presets.minimumHeight)
    }

    func testTheDividerMovesOnePairAndHoldsTheMinimums() {
        let layout = PanelLayout.spread
        let panels: [DockPanel] = [.presets, .edit]
        let down = layout.resized(below: .presets, in: panels, by: 50, available: 900)
        let heights = down.heights(panels, available: 900)
        XCTAssertEqual(heights[.presets], EditPanel.presetsBoxHeight + 50)
        XCTAssertEqual(heights[.edit], 900 - PanelLayout.gap - EditPanel.presetsBoxHeight - 50)
        let tooFar = layout.resized(below: .presets, in: panels, by: 5000, available: 900).heights(panels, available: 900)
        XCTAssertEqual(tooFar[.edit], DockPanel.edit.minimumHeight)
        let tooHigh = layout.resized(below: .presets, in: panels, by: -5000, available: 900).heights(panels, available: 900)
        XCTAssertEqual(tooHigh[.presets], DockPanel.presets.minimumHeight)

        // Three panels: the middle divider trades between the first two fixed ones; the last is unchanged.
        let three: [DockPanel] = [.photo, .presets, .edit]
        let before = layout.heights(three, available: 1200)
        let after = layout.resized(below: .photo, in: three, by: -40, available: 1200).heights(three, available: 1200)
        XCTAssertEqual(after[.photo], (before[.photo] ?? 0) - 40)
        XCTAssertEqual(after[.presets], (before[.presets] ?? 0) + 40)
        XCTAssertEqual(after[.edit], before[.edit])
    }

    func testADividerBesideOnlyFoldedPanelsMovesNothing() {
        let layout = PanelLayout.spread.moving(.photo, to: .right, before: nil).togglingCollapse(.photo)
        XCTAssertNil(layout.resizePair(below: .edit, in: [.presets, .edit, .photo]))
        XCTAssertEqual(layout.resized(below: .edit, in: [.presets, .edit, .photo], by: 30, available: 900), layout)
        XCTAssertNotNil(layout.resizePair(below: .presets, in: [.presets, .edit, .photo]))
    }

    // MARK: Dropping

    func testTheDropIsTheWindowHalfAndTheFirstPanelBelowThePointer() {
        let frames: [DockPanel: CGRect] = [.photo: CGRect(x: 0, y: 0, width: 300, height: 400),
                                           .presets: CGRect(x: 1000, y: 0, width: 300, height: 300),
                                           .edit: CGRect(x: 1000, y: 310, width: 300, height: 600)]
        let shown: [DockSide: [DockPanel]] = [.left: [.photo], .right: [.presets, .edit]]
        func drop(_ x: CGFloat, _ y: CGFloat, _ panel: DockPanel) -> DockDrop {
            DockDrop.target(at: CGPoint(x: x, y: y), splitX: 650, shown: shown, frames: frames, dragging: panel)
        }
        XCTAssertEqual(drop(1100, 100, .photo), DockDrop(side: .right, before: .presets))
        XCTAssertEqual(drop(1100, 200, .photo), DockDrop(side: .right, before: .edit))
        XCTAssertEqual(drop(1100, 800, .photo), DockDrop(side: .right, before: nil))
        XCTAssertEqual(drop(100, 50, .edit), DockDrop(side: .left, before: .photo))
        XCTAssertEqual(drop(100, 300, .edit), DockDrop(side: .left, before: nil))
        XCTAssertEqual(drop(1100, 100, .presets), DockDrop(side: .right, before: .edit), "the dragged panel is left out")
        XCTAssertEqual(drop(200, 10, .photo), DockDrop(side: .left, before: nil), "alone in its sidebar: back to the foot")
    }

    // MARK: preferences.json

    func testTheLayoutRoundTripsThroughTheFile() throws {
        let store = PreferencesStore(folder: folder)
        let dock = DockLayoutStore(store: store)
        XCTAssertEqual(dock.layout, .standard, "nothing kept yet")
        var changed = PanelLayout.spread.moving(.photo, to: .right, before: .edit).togglingCollapse(.photo)
        changed.heights[.presets] = 333
        dock.change(changed)
        XCTAssertEqual(DockLayoutStore(store: PreferencesStore(folder: folder)).layout, changed)
        let json = try XCTUnwrap(JSONFile.read(file)?[PanelLayout.preferencesKey] as? [String: Any])
        XCTAssertEqual(json["version"] as? Int, PanelLayout.currentVersion)
        XCTAssertEqual(json["left"] as? [String], ["navigator"])
        XCTAssertEqual(json["right"] as? [String], ["histogram", "vectorscope", "presets", "photo", "edit"])
        XCTAssertEqual(json["collapsed"] as? [String], ["navigator", "photo"])
        XCTAssertEqual((json["heights"] as? [String: Any])?["presets"] as? Double, 333)
    }

    func testKeysThisVersionDoesNotKnowSurviveASave() throws {
        try Data(#"{"version":1,"panelLayout":{"version":1,"arrangement":2,"left":["photo"],"right":["presets","edit"],"floating":["histogram"]}}"#.utf8)
            .write(to: file)
        let dock = DockLayoutStore(store: PreferencesStore(folder: folder))
        dock.change(dock.layout.moving(.edit, to: .left, before: nil))
        let json = try XCTUnwrap(JSONFile.read(file)?[PanelLayout.preferencesKey] as? [String: Any])
        XCTAssertEqual(json["floating"] as? [String], ["histogram"])
        XCTAssertEqual(json["left"] as? [String], ["photo", "edit"])
    }

    func testABadValueReadsAsTheDefaultLayout() throws {
        let bad: [Any?] = [nil, "left", [["photo"]], ["left": ["photo"]], ["left": "photo", "right": ["edit"]] as [String: Any],
                           ["left": ["photo", 3] as [Any], "right": ["presets", "edit"]] as [String: Any],
                           ["left": ["photo", "edit"], "right": ["edit"]],
                           ["version": 99, "left": ["edit"], "right": ["photo", "presets"]] as [String: Any],
                           ["version": "one", "left": ["edit"], "right": ["photo", "presets"]] as [String: Any]]
        for value in bad {
            XCTAssertNil(PanelLayout(json: value as Any?), "\(String(describing: value))")
        }
        try Data(#"{"version":1,"panelLayout":"not a layout"}"#.utf8).write(to: file)
        XCTAssertEqual(PanelLayout.load(from: PreferencesStore(folder: folder)), .standard)
        try Data(#"{"version":1,"panelLayout":{"left":["photo","photo"],"right":[]}}"#.utf8).write(to: file)
        XCTAssertEqual(PanelLayout.load(from: PreferencesStore(folder: folder)), .standard)
    }

    func testUnknownNamesAreSkippedAndAMissingPanelGoesBackToItsSide() throws {
        let value: [String: Any] = ["arrangement": 2, "left": ["edit", "gone"], "right": [String](),
                                    "heights": ["edit": 400, "presets": true, "gone": 3, "photo": "tall"] as [String: Any],
                                    "collapsed": ["edit", "presets", "gone"]]
        let read = try XCTUnwrap(PanelLayout(json: value))
        XCTAssertEqual(read.left, [.edit, .photo], "the Photo panel back on the left")
        XCTAssertEqual(read.right, [.navigator, .histogram, .vectorscope, .presets], "the rest back on the right")
        XCTAssertEqual(read.heights, [.edit: 400], "only numbers for known panels")
        XCTAssertEqual(read.collapsed, [.presets], "the Edit panel never folds")
        let navigator = try XCTUnwrap(PanelLayout(json: ["arrangement": 2, "left": ["photo", "navigator"], "right": ["presets", "edit"]] as [String: Any]))
        XCTAssertEqual(navigator.left, [.photo, .navigator], "the Navigator is kept in its place")
    }
}
