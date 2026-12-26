import XCTest
import LightTableKit

/// B4: the Straighten slider only ever tightened the crop. The engine's `CropGeometry::with_angle` never grows a crop that
/// isn't the largest of its aspect, so an angle applied over a document an earlier angle already shrank sticks. `turn`
/// here does what the engine does to such a crop: keeps it if it fits inside the turned photo, else shrinks it about its
/// centre until it does. `fold` is a Straighten value folded into the document by the next command, as `perform` does.
final class StraightenBaseTests: XCTestCase {
    private typealias Geometry = StraightenBase.Geometry
    private let (width, height) = (6000.0, 4000.0)
    private let base = Geometry(x0: 0.02, y0: 0.03, x1: 0.9, y1: 0.97, angle: 0)

    func testTheEngineAloneTightensAndSticks() {
        let turned = turn(document(base), to: 10)
        XCTAssertLessThan(width(of: turned), width(of: document(base)), "10 degrees shrinks this crop")
        XCTAssertLessThan(width(of: turn(turned, to: 0)), width(of: document(base)) - 0.01, "the bug: back at 0 it stays tight")
    }

    func testZeroTenZeroGivesTheBaseBack() {
        var bases = StraightenBase()
        let ten = fold(document(base), to: 10, &bases)
        assertInside(ten)
        let zero = fold(ten, to: 0, &bases)
        assertClose(StraightenBase.geometry(of: zero), base)
    }

    func testTheSameAngleGivesTheSameCropWhateverThePath() {
        var bases = StraightenBase()
        let direct = StraightenBase.geometry(of: turn(document(base), to: 10))
        let minus = fold(fold(document(base), to: 10, &bases), to: -10, &bases)
        assertInside(minus)
        assertClose(StraightenBase.geometry(of: minus), StraightenBase.geometry(of: turn(document(base), to: -10)))
        let back = fold(minus, to: 10, &bases)
        assertInside(back)
        assertClose(StraightenBase.geometry(of: back), direct)
    }

    func testTheLineToolStraightenCarriesTheBaseToo() {
        var bases = StraightenBase()
        var doc = document(base)
        for angle in [12.0, 25.0, -7.0, 0.0] {
            let result = turn(bases.sendable(doc), to: angle)
            bases.record(result, sent: doc, command: "crop.straighten")
            assertInside(result)
            doc = result
        }
        assertClose(StraightenBase.geometry(of: doc), base)
    }

    /// SM1: Auto straighten only changes the angle, so it keeps the base as the line tool's straighten does.
    func testAutoStraightenCarriesTheBaseLikeAStraighten() {
        XCTAssertTrue(StraightenBase.turnsAngle("crop.autoStraighten"))
        XCTAssertTrue(StraightenBase.turnsAngle("crop.straighten"))
        XCTAssertFalse(StraightenBase.setsBase("crop.autoStraighten"))
        XCTAssertTrue(StraightenBase.setsBase("crop.drag"))
        var bases = StraightenBase()
        let doc = document(base)
        let result = turn(bases.sendable(doc), to: 12)
        bases.record(result, sent: doc, command: "crop.autoStraighten")
        XCTAssertEqual(bases.base(of: result), base)
    }

    func testACropDragMakesANewBase() {
        var bases = StraightenBase()
        let ten = fold(document(base), to: 10, &bases)
        var dragged = StraightenBase.geometry(of: ten)!
        dragged.x1 -= 0.1
        let result = StraightenBase.replacing(dragged, in: ten)!
        bases.record(result, sent: ten, command: "crop.drag")
        XCTAssertEqual(bases.sendable(result), result)
        XCTAssertEqual(bases.base(of: result), dragged)
    }

    func testTheRestOfTheDocumentIsKept() {
        let doc = StraightenBase.replacing(Geometry(x0: 0.1, y0: 0.2, x1: 0.3, y1: 0.4, angle: 5), in: document(base))!
        let object = try? JSONSerialization.jsonObject(with: Data(doc.utf8)) as? [String: Any]
        XCTAssertEqual(object?["exposure"] as? Double, 0.5)
        XCTAssertEqual(StraightenBase.geometry(of: doc), Geometry(x0: 0.1, y0: 0.2, x1: 0.3, y1: 0.4, angle: 5))
    }

    // MARK: The engine's turn, in Swift

    private func document(_ g: Geometry) -> String {
        #"{"crop":{"geometry":{"rect":{"x0":\#(g.x0),"y0":\#(g.y0),"x1":\#(g.x1),"y1":\#(g.y1)},"angle":\#(g.angle)}},"exposure":0.5}"#
    }

    private func fold(_ doc: String, to angle: Double, _ bases: inout StraightenBase) -> String {
        let result = turn(bases.sendable(doc), to: angle)
        bases.record(result, sent: doc, command: "spot.update")
        return result
    }

    private func turn(_ doc: String, to angle: Double) -> String {
        let g = StraightenBase.geometry(of: doc)!
        let s = scale(g, angle)
        let (cx, cy, hw, hh) = ((g.x0 + g.x1) / 2, (g.y0 + g.y1) / 2, (g.x1 - g.x0) / 2 * s, (g.y1 - g.y0) / 2 * s)
        return StraightenBase.replacing(Geometry(x0: cx - hw, y0: cy - hh, x1: cx + hw, y1: cy + hh, angle: angle), in: doc)!
    }

    /// The largest scale, at most 1, at which the crop shrunk about its centre lies inside the photo turned by `angle`.
    private func scale(_ g: Geometry, _ angle: Double) -> Double {
        if inside(g, angle, scale: 1) { return 1 }
        var (low, high) = (0.0, 1.0)
        for _ in 0..<60 {
            let mid = (low + high) / 2
            if inside(g, angle, scale: mid) { low = mid } else { high = mid }
        }
        return low
    }

    /// Every corner of the crop, in pixels, turned back by `angle` about the photo's centre, is on the photo.
    private func inside(_ g: Geometry, _ angle: Double, scale s: Double) -> Bool {
        let (cx, cy) = ((g.x0 + g.x1) / 2 * width, (g.y0 + g.y1) / 2 * height)
        let (hw, hh) = ((g.x1 - g.x0) / 2 * width * s, (g.y1 - g.y0) / 2 * height * s)
        let t = -angle * .pi / 180
        for (dx, dy) in [(-hw, -hh), (hw, -hh), (hw, hh), (-hw, hh)] {
            let (px, py) = (cx + dx - width / 2, cy + dy - height / 2)
            let x = px * cos(t) - py * sin(t) + width / 2
            let y = px * sin(t) + py * cos(t) + height / 2
            if x < -1e-6 || x > width + 1e-6 || y < -1e-6 || y > height + 1e-6 { return false }
        }
        return true
    }

    private func width(of doc: String) -> Double {
        let g = StraightenBase.geometry(of: doc)!
        return g.x1 - g.x0
    }

    private func assertInside(_ doc: String, file: StaticString = #filePath, line: UInt = #line) {
        let g = StraightenBase.geometry(of: doc)!
        XCTAssertTrue(inside(g, g.angle, scale: 1 - 1e-9), "the crop stays on the turned photo", file: file, line: line)
    }

    private func assertClose(_ a: Geometry?, _ b: Geometry?, file: StaticString = #filePath, line: UInt = #line) {
        guard let a, let b else { return XCTFail("no geometry", file: file, line: line) }
        for (x, y) in [(a.x0, b.x0), (a.y0, b.y0), (a.x1, b.x1), (a.y1, b.y1), (a.angle, b.angle)] {
            XCTAssertEqual(x, y, accuracy: 1e-9, file: file, line: line)
        }
    }
}
