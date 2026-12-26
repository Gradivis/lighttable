//
//  MaskPanelTests.swift
//  LightTableTests
//
//  Masks step 2B: what the Masks panel lists, the names kept for LightTable's own masks, where a
//  mask lands in the engine's list, the sliders' limits, what History calls each change, and the words. No engine;
//  MaskPanelEngineTests does the same work on the real one.
//

import CoreGraphics
import LightTableKit
import XCTest

@MainActor
final class MaskPanelTests: XCTestCase {
    typealias Mask = [String: Any]

    private func mask(_ id: Int, _ name: String, _ kinds: String..., adjust: [String: Double] = [:]) -> Mask {
        ["id": id, "name": name, "adjust": adjust, "components": kinds.map { ["shape": ["kind": $0]] }]
    }

    private func masks(_ list: [Mask]) -> PhotoMasks { PhotoMasks(document: EditState.canonical(["masks": list])) }

    // MARK: The list

    func testTheListIsTheEnginesOrderWithoutLensBlursOwnMask() {
        let read = masks([mask(4, "Sky", "linear"), mask(1, "Lens Blur Subject", "object"), mask(2, "Dodge", "brush"), mask(7, "Face", "radial"),
                          mask(3, "Mixed", "linear", "brush"), mask(9, "Tree", "subject")])
        XCTAssertEqual(read.listed.map(\.id), [4, 2, 7, 3, 9])
        XCTAssertEqual(read.listed.map(\.kind), [.linear, .brush, .radial, .other, .other])
        XCTAssertEqual(read.listed.map(\.isEditable), [true, false, true, true, true], "a kind LightTable can't draw still has its sliders")
        XCTAssertEqual(read.order, [4, 1, 2, 7, 3, 9])
        XCTAssertEqual(PhotoMasks(document: nil), PhotoMasks())
        XCTAssertEqual(PhotoMasks(document: "{}"), PhotoMasks())
    }

    func testWhatIsHiddenOrInvertedIsReadAndLeftOutMeansNeither() {
        var one = mask(1, "A", "linear", adjust: ["exposure": 1.5])
        one["visible"] = false
        one["invert"] = true
        let read = masks([one, mask(2, "B", "radial")]).listed
        XCTAssertEqual(read[0], PhotoMask(id: 1, name: "A", visible: false, invert: true, kind: .linear, adjust: ["exposure": 1.5]))
        XCTAssertEqual(read[1], PhotoMask(id: 2, name: "B", visible: true, invert: false, kind: .radial, adjust: [:]))
    }

    /// A mask is one of LightTable's own by its name and its shape together.
    func testOnlyABrushMaskOfTheirNameIsDodgeOrBurn() {
        for name in ["Dodge", "Burn", "Dodge 2", "Burn 13"] {
            XCTAssertEqual(masks([mask(1, name, "brush")]).listed.first?.kind, .brush, name)
            XCTAssertEqual(masks([mask(1, name, "linear")]).listed.first?.kind, .linear, "a preset's gradient called \(name)")
            XCTAssertEqual(masks([mask(1, name, "brush", "radial")]).listed.first?.kind, .other, name)
            XCTAssertEqual(masks([mask(1, name)]).listed.first?.kind, .other, "nothing painted: \(name)")
        }
        for name in ["dodge", "Dodge copy", "Dodge2", "Dodging", "Mask 1"] {
            XCTAssertEqual(masks([mask(1, name, "brush")]).listed.first?.kind, .other, "a brush mask the brushes don't find: \(name)")
        }
        XCTAssertEqual(masks([mask(1, "Lens Blur Subject", "radial")]).listed.map(\.kind), [.radial], "not Lens Blur's: listed")
    }

    // MARK: Order

    func testAMoveIsWorkedOutRoundAMaskThatIsNotListed() {
        let read = masks([mask(1, "A", "linear"), mask(9, "Lens Blur Subject", "object"), mask(2, "B", "linear"), mask(3, "C", "linear")])
        // The engine takes the mask out, then puts it at the place given.
        func moved(_ id: UInt32, onto target: UInt32) -> [UInt32]? {
            guard let place = read.place(of: id, onto: target) else { return nil }
            var order = read.order
            order.remove(at: order.firstIndex(of: id)!)
            order.insert(id, at: place)
            return order.filter { $0 != 9 }
        }
        XCTAssertEqual(moved(1, onto: 2), [2, 1, 3])
        XCTAssertEqual(moved(1, onto: 3), [2, 3, 1])
        XCTAssertEqual(moved(2, onto: 1), [2, 1, 3])
        XCTAssertEqual(moved(3, onto: 2), [1, 3, 2])
        XCTAssertEqual(moved(3, onto: 1), [3, 1, 2])
        XCTAssertNil(moved(2, onto: 2))
        XCTAssertNil(read.place(of: 5, onto: 1))
        XCTAssertNil(read.place(of: 1, onto: 5))
        XCTAssertEqual(read.neighbour(of: 1, by: 1), 2)
        XCTAssertEqual(read.neighbour(of: 2, by: -1), 1)
        XCTAssertNil(read.neighbour(of: 1, by: -1))
        XCTAssertNil(read.neighbour(of: 3, by: 1))
    }

    // MARK: Names

    func testTheNamesOfLightTablesOwnMasksAreRefusedAndSayWhy() {
        for name in ["Dodge", "burn", " BURN ", "Dodge 2", "dodge 12", "Burn2", "Dodge  3\n"] {
            XCTAssertEqual(MaskNames.refusal(name), MaskWords.brushName, name)
        }
        XCTAssertEqual(MaskNames.refusal(" lens blur subject"), MaskWords.lensBlurName)
        XCTAssertEqual(MaskNames.refusal("  "), MaskWords.noName)
        for name in ["Sky", "Dodge copy", "Dodge the sky", "Burn 2 more", "Sunburn", "Lens Blur Subject 2", "Dodge 2.5"] {
            XCTAssertNil(MaskNames.refusal(name), name)
        }
        for mode in DodgeBurnMode.allCases {
            XCTAssertTrue(MaskNames.isBrushMask(mode.maskName))
            XCTAssertNotNil(MaskNames.refusal(mode.maskName))
        }
        XCTAssertEqual(MaskMerge.brushNames.filter { MaskNames.refusal("\($0) 2") == nil }, [], "nor what Keep Mine calls theirs")
    }

    // MARK: Sliders

    func testTheSlidersAreTheEnginesWithItsLimits() {
        XCTAssertEqual(MaskSliders.groups.map(\.title), ["Mask", "Light", "Colour", "Detail"])
        XCTAssertEqual(MaskSliders.groups.map { $0.controls.map(\.label) }, [
            ["Amount"], ["Exposure", "Contrast", "Highlights", "Shadows", "Whites", "Blacks"], ["Temp", "Tint", "Hue", "Saturation"],
            ["Texture", "Clarity", "Sharpness", "Noise"],
        ])
        for control in MaskSliders.groups.flatMap(\.controls) {
            let (range, atRest): (ClosedRange<Double>, Double) = switch MaskSliders.key(control) {
            case "exposure": (-4...4, 0)
            case "amount": (0...200, 100)
            default: (-100...100, 0)
            }
            XCTAssertEqual(control.min...control.max, range, control.id)
            XCTAssertEqual(control.defaultValue, atRest, control.id)
            XCTAssertEqual(SliderScale.scale(forControl: control.id), .linear, "Temp is an offset here, not Kelvin")
            XCTAssertTrue(BasicSliderStyle.isBipolar(control.id, min: control.min, max: control.max, defaultValue: control.defaultValue), control.id)
            XCTAssertFalse(BasicSliderStyle.rulesAboveRow(control.id), "every row the same height")
        }
        XCTAssertEqual(BasicSliderStyle.track(forControl: "mask.temp"), .temperature)
        XCTAssertEqual(BasicSliderStyle.track(forControl: "mask.exposure"), .neutral)
        let read = masks([mask(1, "A", "linear", adjust: ["exposure": -2])]).listed[0]
        XCTAssertEqual(MaskSliders.value(MaskSliders.groups[1].controls[0], of: read), -2)
        XCTAssertEqual(MaskSliders.value(MaskSliders.amount, of: read), 100, "left out: at rest")
        XCTAssertEqual(MaskSliders.value(MaskSliders.amount, of: nil), 100)
    }

    // MARK: Where a new mask goes

    func testARadialsRadiiAreOfTheLongEdgeAndItsAngleTurnsWithThePhoto() throws {
        func params(_ points: [CGPoint], _ size: CGSize) throws -> [String: Any] {
            let text = try XCTUnwrap(MaskPlace.params(.radial, points: points, size: size))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        }
        let plain = try params(MaskPlace.picturePoints(.radial), CGSize(width: 600, height: 400))
        XCTAssertEqual(plain["center"] as? [Double], [0.5, 0.5])
        XCTAssertEqual(try XCTUnwrap(plain["rx"] as? Double), 0.25, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(plain["ry"] as? Double), 0.25 * 400 / 600, accuracy: 1e-9)
        XCTAssertEqual(plain["angle"] as? Double, 0)
        // Flipped left to right: the same oval, not one turned half round.
        let flipped = try params([CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.25, y: 0.5), CGPoint(x: 0.5, y: 0.75)], CGSize(width: 600, height: 400))
        XCTAssertEqual(try XCTUnwrap(flipped["angle"] as? Double), 0, accuracy: 1e-9)
        let turned = try params([CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.6, y: 0.6), CGPoint(x: 0.4, y: 0.6)], CGSize(width: 500, height: 500))
        XCTAssertEqual(try XCTUnwrap(turned["angle"] as? Double), 45, accuracy: 1e-9)
        XCTAssertNil(MaskPlace.params(.linear, points: [CGPoint(x: 0.5, y: 0.4), nil], size: CGSize(width: 3, height: 2)))
    }

    // MARK: History

    func testEachChangeIsNamedInHistory() {
        let (a, b, dodge) = (mask(1, "A", "linear"), mask(2, "B", "radial"), mask(3, "Dodge", "brush"))
        func label(_ old: [Mask], _ new: [Mask]) -> String {
            let state = { (list: [Mask]) in EditState(document: EditState.canonical(["masks": list]), controls: EditSettings()) }
            return HistorySteps.label(from: state(old), to: state(new), in: nil)
        }
        func changed(_ mask: Mask, _ key: String, _ value: Any) -> Mask { mask.merging([key: value]) { _, new in new } }
        XCTAssertEqual(label([], [a]), "Linear mask")
        XCTAssertEqual(label([a], [a, b]), "Radial mask")
        XCTAssertEqual(label([a, b], [a, changed(mask(4, "A copy", "linear"), "invert", false), b]), "Duplicate mask")
        XCTAssertEqual(label([a, b], [b]), "Delete mask")
        XCTAssertEqual(label([a, b], [b, a]), "Reorder masks")
        XCTAssertEqual(label([a, b], [changed(a, "name", "Sky"), b]), "Rename mask")
        XCTAssertEqual(label([a], [changed(a, "invert", true)]), "Invert mask")
        XCTAssertEqual(label([a], [changed(a, "visible", false)]), "Hide mask")
        XCTAssertEqual(label([changed(a, "visible", false)], [changed(a, "visible", true)]), "Show mask")
        for (key, words) in [("exposure", "Mask exposure"), ("temp", "Mask temp"), ("amount", "Mask amount"), ("noise", "Mask noise")] {
            XCTAssertEqual(label([a, b], [a, changed(b, "adjust", [key: 5])]), words)
        }
        XCTAssertEqual(label([a], [changed(a, "adjust", ["exposure": 1, "tint": 5])]), "Mask adjustments")
        XCTAssertEqual(label([a], [changed(a, "adjust", ["dehaze": 1])]), "Mask adjustments", "one the panel has no slider for")
        XCTAssertEqual(label([a], [changed(a, "components", [["shape": ["kind": "linear", "start": 1]]])]), "Linear mask", "its shape moved")
        XCTAssertEqual(label([], [dodge]), "Masks", "a brush stroke, as before")
        XCTAssertEqual(label([a], [changed(a, "invert", true), b]), "Masks", "several at once")
    }

    // MARK: Words and the dock

    func testTheWordsArePlain() {
        for words in MaskWords.all {
            XCTAssertFalse(words.contains("\u{2014}"), words)
            for word in ["project", "session", "import", " shoot ", "catalogue", "color", "component", "gradient"] {
                XCTAssertFalse(words.lowercased().contains(word), "\(words): \(word)")
            }
        }
        for words in [MaskWords.brushName, MaskWords.lensBlurName, MaskWords.noName, MaskWords.couldNot, MaskWords.choose, MaskWords.brush, MaskWords.unavailable,
                      MaskWords.drawLinear, MaskWords.drawRadial] {
            let width = (words as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 10)]).width
            XCTAssertLessThan(width, 440, "fits the note's two lines: \(words)")
        }
    }

    func testTheDockShowsOneThingAtATime() {
        let editor = LoupeEditor(sessions: EditSessions(), context: LoupeEditor.Context(
            catalogue: { throw CancellationError() }, environment: { _ in fatalError("not opened") }, confirmLightroom: { true }),
                                 preference: EditPanelPreference(load: { false }, save: { _ in }), panelOrderStore: PreferencesStore(folder: nil))
        XCTAssertEqual(editor.dockView, .develop)
        editor.dockView = .masks
        XCTAssertTrue(editor.showingMasks)
        XCTAssertFalse(editor.showingHistory)
        editor.dockView = .history
        XCTAssertFalse(editor.showingMasks)
    }

    /// The picture with a mask in red is asked for apart from the plain one, so neither is ever taken for the other.
    func testAPictureWithAMaskInRedIsAnotherJob() {
        let plain = EditRenderQueue.Job(arguments: ["a"])
        var shown = plain
        XCTAssertNil(plain.shownMask)
        shown.shownMask = 1
        XCTAssertNotEqual(plain, shown)
        var other = shown
        other.shownMask = 2
        XCTAssertNotEqual(shown, other)
    }
}
