//
//  LightroomCropTests.swift
//  LightTableKitTests
//
//  #2687 (docs/CROP-PLAN.md): Lightroom's crop in the engine's frame, for a photo in the Normal orientation, checked
//  against the engine's own catalog import tests (lightcraft 361e3bc, crates/engine/src/lightroom_catalog/tests.rs:
//  `catalog_crops_without_has_crop_are_imported`, `straightened_catalog_crops_round_trip`,
//  `straightened_catalog_crops_match_lightroom_exports`, the last one from a real Lightroom Classic catalog and the
//  JPEGs Lightroom exported from it) and against EditGeometry (itself checked against the engine's pictures).
//

import CoreGraphics
import XCTest
@testable import LightTableKit

final class LightroomCropTests: XCTestCase {
    private typealias Geometry = LightroomCrop.Geometry

    private func assertClose(_ a: Geometry, _ b: Geometry, accuracy: Double = 1e-9, line: UInt = #line) {
        for (x, y, name) in [(a.x0, b.x0, "x0"), (a.y0, b.y0, "y0"), (a.x1, b.x1, "x1"), (a.y1, b.y1, "y1"), (a.angle, b.angle, "angle")] {
            XCTAssertEqual(x, y, accuracy: accuracy, name, line: line)
        }
    }

    func testAnUnstraightenedCropIsUnchanged() {
        let crop = Geometry(x0: 0.1, y0: 0.2, x1: 0.6, y1: 0.9, angle: 0)
        XCTAssertEqual(LightroomCrop.normal(crop, aspect: 1.5), crop)
    }

    func testTheAngleTurnsTheOtherWay() {
        XCTAssertEqual(LightroomCrop.normal(Geometry(x0: 0, y0: 0, x1: 1, y1: 1, angle: -1.5), aspect: 1.5).angle, 1.5)
        XCTAssertEqual(LightroomCrop.normal(Geometry(x0: 0.2, y0: 0.1, x1: 0.8, y1: 0.9, angle: 3), aspect: 1.5).angle, -3)
    }

    /// The engine test's `lightroom_crop` for the Normal orientation: the crs corners and angle Lightroom stores for a
    /// LightCraft crop, on a stored image of aspect `w` (height 1).
    private func lightroom(_ g: Geometry, w: Double) -> Geometry {
        let toSource = { (x: Double, y: Double) -> (Double, Double) in
            let theta = -g.angle * .pi / 180
            let (dx, dy) = (x - w / 2, y - 0.5)
            return (dx * cos(theta) - dy * sin(theta) + w / 2, dx * sin(theta) + dy * cos(theta) + 0.5)
        }
        let corners = [toSource(g.x0 * w, g.y0), toSource(g.x1 * w, g.y0), toSource(g.x1 * w, g.y1), toSource(g.x0 * w, g.y1)]
        let i = (0..<4).first { (j: Int) -> Bool in
            let (a, b) = (corners[j], corners[(j + 2) % 4])
            return a.0 < b.0 && a.1 < b.1
        }!
        let (tl, br) = (corners[i], corners[(i + 2) % 4])
        return Geometry(x0: tl.0 / w, y0: tl.1, x1: br.0 / w, y1: br.1, angle: -g.angle)
    }

    func testAStraightenedCropRoundTripsAsTheEnginesOwnTestDoes() {
        for angle in [6.5, -6.5] {
            let g = Geometry(x0: 0.2, y0: 0.15, x1: 0.7, y1: 0.8, angle: angle)
            assertClose(LightroomCrop.normal(lightroom(g, w: 1.5), aspect: 1.5), g)
        }
    }

    func testARealLightroomExportsSizeIsReproduced() {
        let crop = Geometry(x0: 0.05499, y0: 0.197966, x1: 0.94501, y1: 0.802034, angle: -9.34444)
        let g = LightroomCrop.normal(crop, aspect: 9504 / 6336)
        let (w, h) = ((g.x1 - g.x0) * 9504, (g.y1 - g.y0) * 6336)
        XCTAssertEqual(w, 7725, accuracy: 3, "Lightroom exported 7725 x 5150")
        XCTAssertEqual(h, 5150, accuracy: 3)
        let wrong = LightroomCrop.normal(Geometry(x0: crop.x0, y0: crop.y0, x1: crop.x1, y1: crop.y1, angle: -crop.angle), aspect: 9504 / 6336)
        XCTAssertGreaterThan(abs((wrong.x1 - wrong.x0) * 9504 - 7725), 100, "the other sign is far from Lightroom's export")
    }

    /// What the crs values mean, said in the stored image's pixels: the crop's top-left corner at (Left, Top), its
    /// bottom-right at (Right, Bottom), its top edge turned by CropAngle (clockwise, y down), the sign Lightroom's own
    /// export pins (test above). EditGeometry with the corrected crop draws exactly that rectangle.
    func testTheCorrectedCropFramesTheRectangleLightroomMeant() {
        let source = CGSize(width: 400, height: 300)
        let crop = Geometry(x0: 0.2, y0: 0.1, x1: 0.8, y1: 0.9, angle: 3)
        let g = LightroomCrop.normal(crop, aspect: 400.0 / 300)
        let geometry = EditGeometry(source: source, crop: CGRect(x: g.x0, y: g.y0, width: g.x1 - g.x0, height: g.y1 - g.y0), angle: g.angle)
        let out = CGSize(width: 1000, height: 1000 * (g.y1 - g.y0) * 300 / ((g.x1 - g.x0) * 400))
        let tl = geometry.source(fromOutput: .zero, size: out)
        let br = geometry.source(fromOutput: CGPoint(x: out.width, y: out.height), size: out)
        let tr = geometry.source(fromOutput: CGPoint(x: out.width, y: 0), size: out)
        XCTAssertEqual(tl.x, 80, accuracy: 1e-6)
        XCTAssertEqual(tl.y, 30, accuracy: 1e-6)
        XCTAssertEqual(br.x, 320, accuracy: 1e-6)
        XCTAssertEqual(br.y, 270, accuracy: 1e-6)
        XCTAssertEqual(atan2(tr.y - tl.y, tr.x - tl.x) * 180 / .pi, 3, accuracy: 1e-6, "the top edge turned by CropAngle")
    }
}
