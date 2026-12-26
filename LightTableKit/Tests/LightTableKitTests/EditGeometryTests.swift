//
//  EditGeometryTests.swift
//  LightTableKitTests
//
//  E0: the mapping from the photo to the straightened frame, the developed picture and a
//  zoomed window, checked against values worked out by hand from the engine's own formulas (lightcraft 361e3bc,
//  crates/geom/src/lib.rs `Orientation::map`, crates/geom/src/crop.rs `output_to_source`, crates/pipeline/src/geometry.rs
//  `Frame::out_to_oriented` and `Frame::window`), and round trips through every orientation.
//

import CoreGraphics
import XCTest
@testable import LightTableKit

final class EditGeometryTests: XCTestCase {
    private let source = CGSize(width: 6000, height: 4000)

    private func assertClose(_ a: CGPoint, _ b: CGPoint, accuracy: CGFloat = 1e-6, _ message: String = "", line: UInt = #line) {
        XCTAssertEqual(a.x, b.x, accuracy: accuracy, "x \(message)", line: line)
        XCTAssertEqual(a.y, b.y, accuracy: accuracy, "y \(message)", line: line)
    }

    // MARK: Hand-worked values

    func testACentredHalfCropScalesAndShifts() {
        let geometry = EditGeometry(source: source, crop: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
        let out = CGSize(width: 1500, height: 1000)
        assertClose(geometry.output(fromSource: CGPoint(x: 3000, y: 2000), size: out), CGPoint(x: 750, y: 500))
        assertClose(geometry.output(fromSource: CGPoint(x: 1500, y: 1000), size: out), CGPoint(x: 0, y: 0), "the crop's top left")
        assertClose(geometry.source(fromOutput: CGPoint(x: 1500, y: 1000), size: out), CGPoint(x: 4500, y: 3000), "the crop's bottom right")
    }

    func testRotate90TurnsTheSourceClockwise() {
        let geometry = EditGeometry(source: source, orientation: .rotate90)
        XCTAssertEqual(geometry.oriented, CGSize(width: 4000, height: 6000))
        assertClose(geometry.oriented(fromSource: CGPoint(x: 0, y: 0)), CGPoint(x: 4000, y: 0), "top left goes to top right")
        assertClose(geometry.oriented(fromSource: CGPoint(x: 6000, y: 0)), CGPoint(x: 4000, y: 6000))
        assertClose(geometry.source(fromOriented: CGPoint(x: 4000, y: 0)), .zero)
    }

    func testFlipHMirrorsTheStoredPixels() {
        let geometry = EditGeometry(source: source, orientation: .flipH)
        assertClose(geometry.oriented(fromSource: CGPoint(x: 100, y: 50)), CGPoint(x: 5900, y: 50))
    }

    func testAPositiveAngleTurnsClockwiseAboutTheCentre() {
        let geometry = EditGeometry(source: source, angle: 30)
        let turned = geometry.straightened(fromOriented: CGPoint(x: 3100, y: 2000))
        assertClose(turned, CGPoint(x: 3000 + 100 * cos(Double.pi / 6), y: 2000 + 100 * sin(Double.pi / 6)), "y grows downwards: clockwise")
        assertClose(geometry.straightened(fromOriented: CGPoint(x: 3000, y: 2000)), CGPoint(x: 3000, y: 2000), "the centre stays")
    }

    func testFlipsAreOnTheDevelopedPicture() {
        let out = CGSize(width: 600, height: 400)
        assertClose(EditGeometry(source: source, flipH: true).output(fromSource: .zero, size: out), CGPoint(x: 600, y: 0))
        assertClose(EditGeometry(source: source, flipV: true).output(fromSource: .zero, size: out), CGPoint(x: 0, y: 400))
    }

    func testAZoomedWindowIsAnOffsetIntoTheFrame() {
        let geometry = EditGeometry(source: source)
        let zoom = ZoomWindow(frame: CGSize(width: 3000, height: 2000), window: PixelRect(x: 1000, y: 500, width: 800, height: 600))
        assertClose(zoom.frame(fromWindow: .zero), CGPoint(x: 1000, y: 500))
        assertClose(geometry.source(fromWindow: .zero, zoom: zoom), CGPoint(x: 2000, y: 1000), "frame is half the source")
        assertClose(geometry.window(fromSource: CGPoint(x: 2000, y: 1000), zoom: zoom), .zero)
    }

    func testNormalisedImageCoordinatesAreOnTheOrientedImage() {
        let geometry = EditGeometry(source: source, orientation: .rotate90)
        assertClose(geometry.normalised(fromOriented: CGPoint(x: 1000, y: 3000)), CGPoint(x: 0.25, y: 0.5))
        assertClose(geometry.oriented(fromNormalised: CGPoint(x: 0.25, y: 0.5)), CGPoint(x: 1000, y: 3000))
    }

    func testTheCropRectangleInPixelsOfTheStraightenedFrame() {
        let geometry = EditGeometry(source: source, orientation: .rotate270, crop: CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.25))
        let rect = geometry.cropInStraightened
        XCTAssertEqual(rect.minX, 400, accuracy: 1e-9)
        XCTAssertEqual(rect.minY, 1200, accuracy: 1e-9)
        XCTAssertEqual(rect.width, 2000, accuracy: 1e-9)
        XCTAssertEqual(rect.height, 1500, accuracy: 1e-9)
    }

    // MARK: Round trips

    func testEveryStepRoundTripsThroughEveryOrientation() {
        let points = [CGPoint(x: 0, y: 0), CGPoint(x: 1234.5, y: 987.25), CGPoint(x: 6000, y: 4000), CGPoint(x: 5999, y: 1)]
        let zoom = ZoomWindow(frame: CGSize(width: 2400, height: 1800), window: PixelRect(x: 300, y: 200, width: 1000, height: 700))
        for orientation in EditGeometry.Orientation.allCases {
            for (angle, flips) in [(0.0, (false, false)), (7.5, (true, false)), (-44, (false, true)), (12, (true, true))] {
                let geometry = EditGeometry(source: source, orientation: orientation, crop: CGRect(x: 0.12, y: 0.08, width: 0.7, height: 0.8),
                                            angle: angle, flipH: flips.0, flipV: flips.1)
                for point in points {
                    let what = "\(orientation) \(angle) \(flips)"
                    assertClose(geometry.source(fromOriented: geometry.oriented(fromSource: point)), point, accuracy: 1e-6, what)
                    let oriented = geometry.oriented(fromSource: point)
                    assertClose(geometry.oriented(fromStraightened: geometry.straightened(fromOriented: oriented)), oriented, accuracy: 1e-6, what)
                    let out = CGSize(width: 1600, height: 900)
                    assertClose(geometry.source(fromOutput: geometry.output(fromSource: point, size: out), size: out), point, accuracy: 1e-6, what)
                    assertClose(geometry.source(fromWindow: geometry.window(fromSource: point, zoom: zoom), zoom: zoom), point, accuracy: 1e-6, what)
                }
            }
        }
    }

    func testOrientationMatchesTheEnginesQuarterTurnsAndFlips() {
        // Worked by hand from `Orientation::map` (flip first, then quarter turns clockwise), on a 4 x 2 grid.
        let expected: [EditGeometry.Orientation: CGPoint] = [
            .normal: CGPoint(x: 1, y: 0), .flipH: CGPoint(x: 3, y: 0), .rotate180: CGPoint(x: 3, y: 2), .flipV: CGPoint(x: 1, y: 2),
            .rotate90: CGPoint(x: 2, y: 1), .rotate270: CGPoint(x: 0, y: 3), .transpose: CGPoint(x: 0, y: 1), .transverse: CGPoint(x: 2, y: 3),
        ]
        for (orientation, point) in expected {
            let geometry = EditGeometry(source: CGSize(width: 4, height: 2), orientation: orientation)
            assertClose(geometry.oriented(fromSource: CGPoint(x: 1, y: 0)), point, "\(orientation)")
        }
    }

    // MARK: Zero sizes (E0b): an empty crop, frame or source maps to a finite point, never infinity or NaN

    private func assertFinite(_ point: CGPoint, _ message: String, line: UInt = #line) {
        XCTAssertTrue(point.x.isFinite && point.y.isFinite, "\(message): \(point)", line: line)
    }

    private func assertEveryStepIsFinite(_ geometry: EditGeometry, out: CGSize, _ what: String, line: UInt = #line) {
        let point = CGPoint(x: 10, y: 20)
        let zoom = ZoomWindow(frame: out, window: PixelRect(x: 0, y: 0, width: 10, height: 10))
        assertFinite(geometry.oriented(fromSource: point), "\(what) oriented(fromSource:)", line: line)
        assertFinite(geometry.source(fromOriented: point), "\(what) source(fromOriented:)", line: line)
        assertFinite(geometry.normalised(fromOriented: point), "\(what) normalised(fromOriented:)", line: line)
        assertFinite(geometry.oriented(fromNormalised: point), "\(what) oriented(fromNormalised:)", line: line)
        assertFinite(geometry.straightened(fromOriented: point), "\(what) straightened(fromOriented:)", line: line)
        assertFinite(geometry.oriented(fromStraightened: point), "\(what) oriented(fromStraightened:)", line: line)
        assertFinite(geometry.output(fromStraightened: point, size: out), "\(what) output(fromStraightened:)", line: line)
        assertFinite(geometry.straightened(fromOutput: point, size: out), "\(what) straightened(fromOutput:)", line: line)
        assertFinite(geometry.output(fromSource: point, size: out), "\(what) output(fromSource:)", line: line)
        assertFinite(geometry.source(fromOutput: point, size: out), "\(what) source(fromOutput:)", line: line)
        assertFinite(geometry.window(fromSource: point, zoom: zoom), "\(what) window(fromSource:)", line: line)
        assertFinite(geometry.source(fromWindow: point, zoom: zoom), "\(what) source(fromWindow:)", line: line)
    }

    func testAZeroWidthOrHeightCropFrameOrSourceGivesAFinitePointEveryStepBothWays() {
        let out = CGSize(width: 600, height: 400)
        for orientation in [EditGeometry.Orientation.normal, .rotate90] {
            for flips in [(false, false), (true, true)] {
                let what = "\(orientation) \(flips)"
                func geometry(source: CGSize = source, crop: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) -> EditGeometry {
                    EditGeometry(source: source, orientation: orientation, crop: crop, angle: 5, flipH: flips.0, flipV: flips.1)
                }
                assertEveryStepIsFinite(geometry(crop: CGRect(x: 0.5, y: 0.1, width: 0, height: 0.8)), out: out, "\(what) zero-width crop")
                assertEveryStepIsFinite(geometry(crop: CGRect(x: 0.1, y: 0.5, width: 0.8, height: 0)), out: out, "\(what) zero-height crop")
                assertEveryStepIsFinite(geometry(crop: CGRect(x: 0.5, y: 0.5, width: 0, height: 0)), out: out, "\(what) empty crop")
                assertEveryStepIsFinite(geometry(), out: CGSize(width: 0, height: 400), "\(what) zero-width frame")
                assertEveryStepIsFinite(geometry(), out: CGSize(width: 600, height: 0), "\(what) zero-height frame")
                assertEveryStepIsFinite(geometry(source: CGSize(width: 0, height: 4000)), out: out, "\(what) zero-width source")
                assertEveryStepIsFinite(geometry(source: CGSize(width: 6000, height: 0)), out: out, "\(what) zero-height source")
                assertEveryStepIsFinite(geometry(source: .zero), out: .zero, "\(what) nothing at all")
            }
        }
    }

    func testAnEmptyAxisMapsToItsStart() {
        // The safe value: along an axis with no length, every point is at that axis's start (before any flip).
        let thin = EditGeometry(source: source, crop: CGRect(x: 0.5, y: 0.25, width: 0, height: 0.5))
        let out = CGSize(width: 600, height: 400)
        assertClose(thin.output(fromStraightened: CGPoint(x: 3100, y: 2000), size: out), CGPoint(x: 0, y: 200))
        assertClose(thin.straightened(fromOutput: CGPoint(x: 300, y: 200), size: out), CGPoint(x: 3000, y: 2000), "the line itself")
        let whole = EditGeometry(source: source)
        assertClose(whole.straightened(fromOutput: CGPoint(x: 5, y: 200), size: CGSize(width: 0, height: 400)), CGPoint(x: 0, y: 2000))
        assertClose(EditGeometry(source: CGSize(width: 0, height: 4000)).normalised(fromOriented: CGPoint(x: 5, y: 1000)), CGPoint(x: 0, y: 0.25))
    }

    // MARK: From the settings document

    func testTheGeometryIsReadFromTheEnginesSettings() throws {
        let json = #"{"orientation":"Rotate90","crop":{"geometry":{"rect":{"x0":0.1,"y0":0.2,"x1":0.6,"y1":0.9},"angle":-3.5},"aspect":null,"flip_h":true,"flip_v":false}}"#
        let geometry = try XCTUnwrap(EditGeometry(settings: json, source: source))
        XCTAssertEqual(geometry.orientation, .rotate90)
        XCTAssertEqual(geometry.angle, -3.5)
        XCTAssertTrue(geometry.flipH)
        XCTAssertFalse(geometry.flipV)
        XCTAssertEqual(geometry.crop.minX, 0.1, accuracy: 1e-12)
        XCTAssertEqual(geometry.crop.maxY, 0.9, accuracy: 1e-12)
    }

    func testSettingsWithoutCropOrOrientationAreTheWholeUprightFrame() throws {
        let geometry = try XCTUnwrap(EditGeometry(settings: #"{"version":1}"#, source: source))
        XCTAssertEqual(geometry, EditGeometry(source: source))
        XCTAssertNil(EditGeometry(settings: "not json", source: source))
        XCTAssertNil(EditGeometry(settings: #"{"orientation":"Sideways"}"#, source: source), "an orientation the engine does not name is not guessed")
    }
}
