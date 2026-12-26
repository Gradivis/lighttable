//
//  EditStateTests.swift
//  LightTableKitTests
//
//  E0: the edit state is the engine's settings document with the control edits over
//  it, one undo stack of whole snapshots, and "my changes over theirs" for a document changed elsewhere.
//

import XCTest
@testable import LightTableKit

final class EditStateTests: XCTestCase {
    private let exposure = Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01,
                                   decimals: 2, track: "centered")
    private let opened = #"{"crop":{"geometry":{"angle":0,"rect":{"x0":0,"x1":1,"y0":0,"y1":1}}},"light":{"exposure":-0.3},"masks":[]}"#
    private let cropped = #"{"crop":{"geometry":{"angle":3,"rect":{"x0":0.1,"x1":0.9,"y0":0.1,"y1":0.9}}},"light":{"exposure":-0.3},"masks":[]}"#

    private func object(_ text: String?) -> NSDictionary? {
        text.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? NSDictionary }
    }

    // MARK: One undo stack of snapshots

    func testADocumentChangeAndASliderGestureAreStepsOfOneStack() {
        var history = UndoHistory(EditState(document: opened, controls: EditSettings(base: ["light.exposure": -0.3])))
        XCTAssertTrue(history.apply { $0.document = self.cropped })
        XCTAssertTrue(history.apply(gesture: "light.exposure") { $0.controls.set(self.exposure, to: 1) })
        XCTAssertTrue(history.apply(gesture: "light.exposure") { $0.controls.set(self.exposure, to: 1.5) })
        XCTAssertEqual(history.current.document, cropped)
        XCTAssertEqual(history.current.controls.overrides, ["light.exposure": 1.5])

        XCTAssertTrue(history.undo())
        XCTAssertEqual(history.current.document, cropped, "the drag was one step")
        XCTAssertEqual(history.current.controls.overrides, [:])
        XCTAssertTrue(history.undo())
        XCTAssertEqual(history.current.document, opened, "the crop comes off with its own step")
        XCTAssertFalse(history.canUndo)
        XCTAssertTrue(history.redo())
        XCTAssertEqual(history.current.document, cropped)
    }

    func testTheOldControlsOnlyHistoryIsTheSameType() {
        var history = EditHistory()
        XCTAssertTrue(history.apply { $0.set(self.exposure, to: 2) })
        XCTAssertTrue(history.undo())
        XCTAssertEqual(history.current, EditSettings())
    }

    // MARK: The document

    func testTheProfileIsReadFromTheDocument() {
        XCTAssertEqual(EditState.profileID(inSettings: #"{"profile":{"id":"lc.mono","amount":100}}"#), "lc.mono")
        XCTAssertEqual(EditState.profileID(inSettings: #"{"version":1}"#), EditSettings.unknownProfile, "fails closed, never lc.color")
        XCTAssertEqual(EditState.profileID(inSettings: #"{"profile":{"id":""}}"#), EditSettings.unknownProfile)
        XCTAssertEqual(EditState.profileID(inSettings: "not json"), EditSettings.unknownProfile)
    }

    func testMyChangesGoOverTheirs() throws {
        // Mine: the crop. Theirs (another app, meanwhile): the exposure, and a mask.
        let theirs = #"{"crop":{"geometry":{"angle":0,"rect":{"x0":0,"x1":1,"y0":0,"y1":1}}},"light":{"exposure":0.7},"masks":[{"id":"a"}]}"#
        let merged = try XCTUnwrap(EditState.changes(from: opened, to: cropped, over: theirs))
        let result = try XCTUnwrap(object(merged))
        XCTAssertEqual(result.value(forKeyPath: "crop.geometry.angle") as? Double, 3, "mine")
        XCTAssertEqual(result.value(forKeyPath: "crop.geometry.rect.x0") as? Double, 0.1, "mine")
        XCTAssertEqual(result.value(forKeyPath: "light.exposure") as? Double, 0.7, "theirs, which I did not touch")
        XCTAssertEqual((result["masks"] as? [Any])?.count, 1, "theirs")
    }

    func testAListOtherThanMasksIChangedReplacesTheirsWhole() throws {
        let mine = #"{"light":{"exposure":-0.3},"spots":[{"x":1}]}"#
        let theirs = #"{"light":{"exposure":-0.3},"spots":[{"x":2},{"x":3}]}"#
        let merged = try XCTUnwrap(EditState.changes(from: #"{"light":{"exposure":-0.3},"spots":[]}"#, to: mine, over: theirs))
        XCTAssertEqual(object(merged), object(mine), "a list is one value, as the engine's own merge has it")
    }

    func testNoChangesOfMineLeaveTheirsAsTheyAre() {
        let theirs = #"{"light":{"exposure":0.7},"masks":[]}"#
        XCTAssertEqual(EditState.changes(from: opened, to: opened, over: theirs), theirs)
        XCTAssertNil(EditState.changes(from: "not json", to: cropped, over: theirs), "nothing is guessed from a document that can't be read")
    }

    // MARK: Keys I removed (E0b): the engine leaves default values out, so a value put back to its default is a removal

    private func keepMine(_ opened: String, _ mine: String, _ theirs: String) throws -> NSDictionary {
        try XCTUnwrap(object(try XCTUnwrap(EditState.changes(from: opened, to: mine, over: theirs))))
    }

    func testAKeyIRemovedComesOffTheirs() throws {
        // Remove Hot Pixels off (omitted when false), while they raised the luminance noise reduction.
        let result = try keepMine(#"{"detail":{"nr_luminance":0,"nr_outliers":true},"light":{"exposure":-0.3}}"#,
                                  #"{"detail":{"nr_luminance":0},"light":{"exposure":-0.3}}"#,
                                  #"{"detail":{"nr_luminance":10,"nr_outliers":true},"light":{"exposure":0.7}}"#)
        XCTAssertNil(result.value(forKeyPath: "detail.nr_outliers"), "mine: off, which the engine writes by leaving it out")
        XCTAssertEqual(result.value(forKeyPath: "detail.nr_luminance") as? Double, 10, "theirs")
        XCTAssertEqual(result.value(forKeyPath: "light.exposure") as? Double, 0.7, "theirs")
    }

    func testAMasksLensBlurOffComesOffWithTheWholeList() throws {
        let opened = #"{"masks":[{"adjust":{"lens_blur":40,"lens_blur_off":true},"id":"a"}]}"#
        let mine = #"{"masks":[{"adjust":{"lens_blur":40},"id":"a"}]}"#
        let theirs = #"{"masks":[{"adjust":{"exposure":1,"lens_blur":40,"lens_blur_off":true},"id":"a"}]}"#
        let result = try keepMine(opened, mine, theirs)
        XCTAssertEqual(result, object(mine), "a list is one value: mine whole, with the switch off")
    }

    func testARemovalDeepInsideObjectsTouchesOnlyThatKey() throws {
        let result = try keepMine(#"{"a":{"b":{"c":true,"d":1}}}"#, #"{"a":{"b":{"d":1}}}"#, #"{"a":{"b":{"c":true,"d":2},"e":3}}"#)
        XCTAssertEqual(result, object(#"{"a":{"b":{"d":2},"e":3}}"#))
    }

    func testAnObjectIRemovedWholeTakesOffOnlyTheKeysTheOpenedDocumentHad() throws {
        // S-A (the HDR gate): a reset that leaves `hdr` out removes the keys I opened with, never one they added.
        XCTAssertEqual(try keepMine(#"{"o":{"a":1}}"#, #"{}"#, #"{"o":{"a":1,"b":2}}"#), object(#"{"o":{"b":2}}"#), "their b is kept")
        let result = try keepMine(#"{"hdr":{"x":1},"v":1}"#, #"{"v":1}"#, #"{"hdr":{"x":1,"y":2},"v":1}"#)
        XCTAssertEqual(result, object(#"{"hdr":{"y":2},"v":1}"#))
        XCTAssertEqual(try keepMine(#"{"hdr":{"x":1},"v":1}"#, #"{"v":1}"#, #"{"hdr":{"x":5},"v":1}"#), object(#"{"v":1}"#),
                       "a key I had is mine, as anywhere else: with nothing of theirs left the object goes whole")
    }

    func testAnObjectIRemovedWholeRecursesIntoItsObjects() throws {
        let result = try keepMine(#"{"o":{"p":{"a":1},"q":{"c":1},"l":[1]}}"#, #"{}"#,
                                  #"{"o":{"p":{"a":1,"b":2},"q":{"c":1},"l":[1,2],"n":3}}"#)
        XCTAssertEqual(result, object(#"{"o":{"p":{"b":2},"n":3}}"#), "a list I had is one value and comes off; their keys stay")
    }

    func testAnObjectIRemovedWholeThatTheyRemovedOrReplacedIsHandled() throws {
        XCTAssertEqual(try keepMine(#"{"o":{"a":1},"v":1}"#, #"{"v":1}"#, #"{"v":2}"#), object(#"{"v":2}"#), "nothing to remove, nothing made")
        XCTAssertEqual(try keepMine(#"{"o":{"a":1},"v":1}"#, #"{"v":1}"#, #"{"o":7,"v":1}"#), object(#"{"v":1}"#),
                       "a key I had that they made a number: mine (removed) wins, as for any one value")
    }

    func testAListIRemovedWholeComesOff() throws {
        let result = try keepMine(#"{"geometry":{"guides":[1],"scale":100}}"#, #"{"geometry":{"scale":100}}"#,
                                  #"{"geometry":{"guides":[1,2],"scale":90}}"#)
        XCTAssertEqual(result, object(#"{"geometry":{"scale":90}}"#))
    }

    func testAKeyAbsentOnBothSidesOfMineIsTheirs() throws {
        let result = try keepMine(#"{"light":{"exposure":-0.3}}"#, #"{"light":{"exposure":1}}"#,
                                  #"{"hdr":{"x":1},"light":{"exposure":-0.3,"whites":5}}"#)
        XCTAssertEqual(result, object(#"{"hdr":{"x":1},"light":{"exposure":1,"whites":5}}"#), "what they added and I never had is kept")
    }

    func testARemovalTheyAlsoMadeOrAnObjectTheyRemovedIsHandled() throws {
        XCTAssertEqual(try keepMine(#"{"o":{"a":1,"b":1}}"#, #"{"o":{"a":1}}"#, #"{"o":{"a":1}}"#), object(#"{"o":{"a":1}}"#))
        XCTAssertEqual(try keepMine(#"{"o":{"a":1,"b":1}}"#, #"{"o":{"a":2}}"#, #"{}"#), object(#"{"o":{"a":2}}"#),
                       "my change goes in; the removal has nothing to remove")
        XCTAssertEqual(try keepMine(#"{"o":{"a":1,"b":1}}"#, #"{"o":{"a":1}}"#, #"{}"#), object(#"{}"#),
                       "only a removal: no empty object is made where they have none")
    }

    // MARK: Masks, one by one

    /// A mask as the engine writes it, its selection told apart by `at`.
    private func mask(_ id: Int, _ name: String = "Mask", at: Double, exposure: Double = 0) -> [String: Any] {
        ["id": id, "name": name, "visible": true, "adjust": ["exposure": exposure, "amount": 100],
         "components": [["op": "add", "shape": ["kind": "radial", "center": ["x": at, "y": 0.5], "rx": 0.1, "ry": 0.1]]]]
    }

    private func brush(_ id: Int, _ name: String, strokes: [Double], exposure: Double = 0.5) -> [String: Any] {
        ["id": id, "name": name, "adjust": ["exposure": exposure],
         "components": [["shape": ["kind": "brush", "strokes": strokes.map { ["points": [[$0, 0.1], [$0, 0.9]], "size": 0.05] }]]]]
    }

    /// Lens Blur's own mask: an Object selection, no adjustments (LensBlurSubject).
    private func subject(_ id: Int, _ selection: String, exposure: Double = 0) -> [String: Any] {
        ["id": id, "name": "Lens Blur Subject", "adjust": ["exposure": exposure, "lens_blur_off": false, "amount": 100],
         "components": [["shape": ["kind": "object", "hint": [], "seg": ["side": 512, "data": selection]]]]]
    }

    private func document(_ masks: [[String: Any]]?, focus: Int? = nil) -> String {
        var object: [String: Any] = ["lens_blur": ["amount": 50]]
        object["masks"] = masks
        if let focus { object["lens_blur"] = ["amount": 50, "focus_mask": focus] }
        return EditState.canonical(object)!
    }

    private func merged(_ opened: String, _ mine: String, _ theirs: String, saved: String? = nil) throws -> EditState.Merge {
        try XCTUnwrap(EditState.merge(from: opened, saved: saved, to: mine, over: theirs))
    }

    private func assertMasks(_ merge: EditState.Merge, _ expected: [[String: Any]], focus: Int? = nil, kept: Int = 0, replaced: Int = 0, deleted: Int = 0,
                             _ message: String = "", line: UInt = #line) {
        XCTAssertEqual(object(merge.document)?["masks"] as? NSArray, expected as NSArray, message, line: line)
        XCTAssertEqual(object(merge.document)?.value(forKeyPath: "lens_blur.focus_mask") as? Int, focus, "focus \(message)", line: line)
        XCTAssertEqual(merge.masks, MaskMerge(kept: kept, replaced: replaced, deleted: deleted), message, line: line)
    }

    func testAMaskOnlyOneSideTouchedIsThatSides() throws {
        let (a, b) = (mask(1, at: 0.1), mask(2, at: 0.2))
        let (a2, b2) = (mask(1, at: 0.1, exposure: 1), mask(2, at: 0.2, exposure: -1))
        let opened = document([a, b])
        assertMasks(try merged(opened, document([a2, b]), document([a, b2])), [a2, b2], "each side changed one")
        assertMasks(try merged(opened, document([a]), document([a2, b])), [a2], "I deleted one, they changed the other")
        assertMasks(try merged(opened, document([a2]), document([mask(1, at: 0.1, exposure: 2), b2, mask(3, at: 0.3)])), [a2, mask(3, at: 0.3)],
                    kept: 1, replaced: 1, deleted: 1, "each counted as what it was")
        assertMasks(try merged(opened, document([a2, b]), document([a])), [a2], "they deleted one, I changed the other")
        assertMasks(try merged(opened, document([a, b, mask(3, at: 0.3)]), document([a, b2])), [a, b2, mask(3, at: 0.3)], "I added one")
        assertMasks(try merged(opened, document([a2, b]), document([a, b, mask(3, at: 0.3)])), [a2, b, mask(3, at: 0.3)], kept: 1, "they added one")
    }

    func testAMaskBothChangedIsMineWhole() throws {
        let opened = document([mask(1, at: 0.1)])
        let mine = mask(1, at: 0.1, exposure: 1)
        var theirs = mask(1, at: 0.1, exposure: 2)
        theirs["invert"] = true
        assertMasks(try merged(opened, document([mine]), document([theirs])), [mine], replaced: 1)
        let (more, other) = (brush(1, "Dodge", strokes: [0.1, 0.2]), brush(1, "Dodge", strokes: [0.1, 0.3]))
        assertMasks(try merged(document([brush(1, "Dodge", strokes: [0.1])]), document([more]), document([other])), [more], replaced: 1,
                    "both painted on: one mask still, by the stroke they share")
        assertMasks(try merged(opened, document([mine]), document([mine])), [mine], "the same change twice replaces nothing")
    }

    func testAMaskIDeletedAndTheyChangedStaysDeleted() throws {
        let opened = document([mask(1, at: 0.1), mask(2, at: 0.2)])
        assertMasks(try merged(opened, document([mask(2, at: 0.2)]), document([mask(1, at: 0.1, exposure: 1), mask(2, at: 0.2)])),
                    [mask(2, at: 0.2)], deleted: 1)
        let gone = try merged(document([mask(1, at: 0.1)]), document(nil), document([mask(1, at: 0.1, exposure: 1)]))
        assertMasks(gone, [], deleted: 1, "no `masks` key is an empty list")
    }

    func testAMaskTheyDeletedAndIChangedStays() throws {
        let mine = mask(1, at: 0.1, exposure: 1)
        assertMasks(try merged(document([mask(1, at: 0.1)]), document([mine]), document([])), [mine])
        assertMasks(try merged(document([mask(1, at: 0.1)]), document([mine]), document(nil)), [mine])
    }

    func testMasksBothAddedAreBothKeptAndMineIsRenumberedPastEveryID() throws {
        let one = mask(1, at: 0.1)
        assertMasks(try merged(document(nil), document([mask(1, at: 0.2)]), document([one])), [one, mask(2, at: 0.2)], kept: 1)
        // Mine are 2 and 7, theirs 2 and 3: the clash gets 8, clear of both lists; 7 clashes with nothing and stays.
        assertMasks(try merged(document([one]), document([one, mask(2, at: 0.2), mask(7, at: 0.7)]), document([one, mask(2, at: 0.3), mask(3, at: 0.4)])),
                    [one, mask(2, at: 0.3), mask(3, at: 0.4), mask(8, at: 0.2), mask(7, at: 0.7)], kept: 2)
        let same = mask(2, at: 0.2)
        assertMasks(try merged(document([one]), document([one, same]), document([one, same])), [one, same], "the very same mask is not doubled")
    }

    func testARenumberedMaskAfterTheHighestPossibleIDTakesAFreeOne() throws {
        let top = Int(UInt32.max)
        assertMasks(try merged(document(nil), document([mask(top, at: 0.1)]), document([mask(top, at: 0.2), mask(1, at: 0.3)])),
                    [mask(top, at: 0.2), mask(1, at: 0.3), mask(2, at: 0.1)], kept: 2)
    }

    func testAnIDBothReusedForANewMaskIsTwoMasks() throws {
        let opened = document([mask(3, at: 0.1)])
        assertMasks(try merged(opened, document([mask(3, at: 0.5)]), document([mask(3, at: 0.9)])), [mask(3, at: 0.9), mask(4, at: 0.5)], kept: 1)
    }

    func testAnIDOneSideReusedNeverLosesAMask() throws {
        let opened = document([mask(3, at: 0.1)])
        let (changed, new) = (mask(3, at: 0.1, exposure: 1), mask(3, at: 0.5))
        assertMasks(try merged(opened, document([changed]), document([new])), [new, mask(4, at: 0.1, exposure: 1)], kept: 1, "they reused it")
        assertMasks(try merged(opened, document([new]), document([changed])), [changed, mask(4, at: 0.5)], kept: 1, "I reused it")
        assertMasks(try merged(opened, document([]), document([new])), [new], kept: 1, "I deleted the old one, not their new one")
    }

    func testADodgeAndABurnBothAddedKeepMineUnderTheBrushsName() throws {
        for name in ["Dodge", "Burn"] {
            let (mine, theirs) = (brush(1, name, strokes: [0.1]), brush(1, name, strokes: [0.9]))
            assertMasks(try merged(document([]), document([mine]), document([theirs])),
                        [brush(1, "\(name) 2", strokes: [0.9]), brush(2, name, strokes: [0.1])], kept: 1)
            let taken = [theirs, mask(2, "\(name) 2", at: 0.5)]
            assertMasks(try merged(document([]), document([mine]), document(taken)),
                        [brush(1, "\(name) 3", strokes: [0.9]), mask(2, "\(name) 2", at: 0.5), brush(3, name, strokes: [0.1])], kept: 2,
                        "a name in use is passed over")
            let own = [mine, mask(2, "\(name) 2", at: 0.5)]
            assertMasks(try merged(document([]), document(own), document([theirs])),
                        [brush(1, "\(name) 3", strokes: [0.9]), brush(3, name, strokes: [0.1]), mask(2, "\(name) 2", at: 0.5)], kept: 1,
                        "nor one of mine")
        }
    }

    func testOnlyTheLensBlurSubjectLensBlurUsesIsKept() throws {
        let (mine, theirs) = (subject(1, "mine"), subject(1, "theirs"))
        assertMasks(try merged(document([]), document([mine], focus: 1), document([theirs], focus: 1)), [subject(2, "mine")], focus: 2)
        // I took the focus off again (or never set it), so Lens Blur uses theirs.
        assertMasks(try merged(document([]), document([mine]), document([theirs], focus: 1)), [theirs], focus: 1)
        assertMasks(try merged(document([]), document([mine], focus: 1), document([subject(1, "theirs", exposure: 1)], focus: 1)),
                    [subject(1, "theirs", exposure: 1), subject(2, "mine")], focus: 2, kept: 1, "one with adjustments is a mask like any other")
        assertMasks(try merged(document([mine], focus: 1), document([subject(1, "again")], focus: 1), document([theirs], focus: 1)),
                    [subject(1, "again")], focus: 1, replaced: 1, "found again on both sides: one mask, replaced in place by design")
    }

    func testTheFocusMaskFollowsMyRenumberedMask() throws {
        let one = mask(1, at: 0.1)
        assertMasks(try merged(document([one]), document([one, mask(2, at: 0.2)], focus: 2), document([one, mask(2, at: 0.3)])),
                    [one, mask(2, at: 0.3), mask(3, at: 0.2)], focus: 3, kept: 1)
    }

    func testTheirFocusMaskKeepsNamingTheirMask() throws {
        let one = mask(1, at: 0.1)
        assertMasks(try merged(document([one]), document([one, mask(2, at: 0.2)]), document([one, mask(2, at: 0.3)], focus: 2)),
                    [one, mask(2, at: 0.3), mask(3, at: 0.2)], focus: 2, kept: 1, "theirs already names their id")
    }

    func testTheFocusMaskIsClearedWithItsMask() throws {
        let both = [mask(1, at: 0.1), mask(2, at: 0.2)]
        assertMasks(try merged(document(both), document([both[0]]), document(both, focus: 2)), [both[0]], "I deleted the one they focus on")
        assertMasks(try merged(document(both), document(both, focus: 2), document([both[0]])), [both[0]], "they deleted the one I focus on")
        assertMasks(try merged(document(both), document(both, focus: 2), document([both[0], mask(2, at: 0.9)])), [both[0], mask(2, at: 0.9)],
                    "their new mask under its id is not the one I chose")
    }

    func testWithNoMaskOfMineChangedTheirListIsExactlyTheirs() throws {
        let opened = #"{"light":{"exposure":0},"masks":[{"id":1,"name":"Dodge"}]}"#
        let mine = #"{"light":{"exposure":1},"masks":[{"id":1,"name":"Dodge"}]}"#
        for theirs in [#"[{"id":4,"name":"Dodge"},{"id":1,"name":"Dodge"},{"id":4}]"#, "[]"] {
            let merge = try merged(opened, mine, #"{"light":{"exposure":0},"masks":\#(theirs)}"#)
            XCTAssertEqual(object(merge.document), object(#"{"light":{"exposure":1},"masks":\#(theirs)}"#))
            XCTAssertEqual(merge.masks, MaskMerge(), "nothing to say")
        }
        XCTAssertNil(object(try merged(opened, mine, #"{"light":{"exposure":0}}"#).document)?["masks"], "no key of theirs, none made")
    }

    func testAMaskISavedBeforeTheyChangedThePhotoIsNotOneTheyAdded() throws {
        // Opened with none, I painted a Dodge and it was saved; then they changed it and I painted on.
        let saved = document([brush(1, "Dodge", strokes: [0.1])])
        let mine = brush(1, "Dodge", strokes: [0.1, 0.2])
        let theirs = document([brush(1, "Dodge", strokes: [0.1], exposure: 1), mask(2, at: 0.5)])
        assertMasks(try merged(document([]), document([mine]), theirs, saved: saved), [mine, mask(2, at: 0.5)], kept: 1, replaced: 1)
        assertMasks(try merged(document([mask(9, at: 0.9)]), document([]), document([brush(1, "Dodge", strokes: [0.1]), mask(2, at: 0.5)]), saved: saved),
                    [mask(2, at: 0.5)], kept: 1, "and one I saved and then deleted does not come back")
    }

    func testMasksThatAreNotAListOfObjectsAreOneValue() throws {
        XCTAssertEqual(try keepMine(#"{"masks":[1]}"#, #"{"masks":[2]}"#, #"{"masks":[{"id":1}]}"#), object(#"{"masks":[2]}"#))
    }

    func testAMergeIsTheEnginesOwn() throws {
        let merged = try XCTUnwrap(EditState.merging(#"{"light":{"exposure":1},"masks":[{"id":"n"}]}"#, over: opened))
        XCTAssertEqual(object(merged), object(#"{"crop":{"geometry":{"angle":0,"rect":{"x0":0,"x1":1,"y0":0,"y1":1}}},"light":{"exposure":1},"masks":[{"id":"n"}]}"#))
        XCTAssertNil(EditState.merging("[]", over: opened))
    }

    func testDocumentsAreCompactWithSortedKeys() {
        XCTAssertEqual(EditState.canonical(#"{ "b": 1, "a": {"d": "x/y", "c": [2, 1]} }"#), #"{"a":{"c":[2,1],"d":"x/y"},"b":1}"#)
        XCTAssertNil(EditState.canonical("[1]"), "a document is an object")
    }
}
