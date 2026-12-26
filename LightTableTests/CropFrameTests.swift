//
//  CropFrameTests.swift
//  LightTableTests
//
//  Crop slice (a) step 2b: where the crop frame, its handles and the thirds are drawn over the crop-off picture, and what a
//  pointer position means for the crop. Pure maths over a settings document; no engine.
//

import CoreGraphics
import XCTest
import LightTableKit

final class CropFrameTests: XCTestCase {
    private func document(rect: [Double] = [0.25, 0.25, 0.75, 0.75], angle: Double = 0, flipH: Bool = false, flipV: Bool = false) -> String {
        """
        {"orientation":"Normal","crop":{"flip_h":\(flipH),"flip_v":\(flipV),"geometry":{"angle":\(angle),"rect":{"x0":\(rect[0]),"y0":\(rect[1]),"x1":\(rect[2]),"y1":\(rect[3])}}}}
        """
    }

    private let picture = CGSize(width: 400, height: 300)
    private let place = CGRect(x: 10, y: 20, width: 400, height: 300)

    private func frame(_ text: String) throws -> CropFrame { try XCTUnwrap(CropFrame(document: text, picture: picture, in: place)) }

    private func assertEqual(_ a: CGPoint, _ b: CGPoint, _ message: String = "", accuracy: CGFloat = 1e-6, line: UInt = #line) {
        XCTAssertEqual(a.x, b.x, accuracy: accuracy, message, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: accuracy, message, line: line)
    }

    func testAnUnturnedCropIsAnAxisAlignedFrameOverThePicture() throws {
        let f = try frame(document())
        XCTAssertEqual(f.rect, [0.25, 0.25, 0.75, 0.75])
        assertEqual(f.quad[0], CGPoint(x: 110, y: 95))
        assertEqual(f.quad[1], CGPoint(x: 310, y: 95))
        assertEqual(f.quad[2], CGPoint(x: 310, y: 245))
        assertEqual(f.quad[3], CGPoint(x: 110, y: 245))
        XCTAssertEqual(f.handles.map(\.name), CropFrame.handleNames)
        assertEqual(f.handles[1].at, CGPoint(x: 210, y: 95), "top, the middle of the top edge")
        assertEqual(f.handles[3].at, CGPoint(x: 310, y: 170), "right")
        assertEqual(f.screen(fromStraightened: CGPoint(x: 0, y: 0)), CGPoint(x: 10, y: 20))
        assertEqual(f.screen(fromStraightened: CGPoint(x: 1, y: 1)), CGPoint(x: 410, y: 320))
    }

    /// SM1: the crop's size in output pixels, from the photo's own long edge (the picture is a smaller copy of it).
    func testTheCropsSizeInPixelsScalesThePicturesShareToThePhoto() throws {
        let half = try frame(document())
        XCTAssertEqual(half.outputPixels(longEdge: 6000).map { [$0.width, $0.height] }, [3000, 2250])
        XCTAssertEqual(CropFrame.pixelsText((3000, 2250)), "3000 × 2250")
        let whole = try frame(document(rect: [0, 0, 1, 1], angle: 7))
        XCTAssertEqual(whole.outputPixels(longEdge: 4000).map { [$0.width, $0.height] }, [4000, 3000], "the rectangle, turned or not")
        XCTAssertNil(half.outputPixels(longEdge: 0))
    }

    func testAStraightenedCropIsTurnedOverTheUnturnedPicture() throws {
        let f = try frame(document(angle: 10))
        let q = f.quad
        XCTAssertNotEqual(q[0].y, q[1].y, accuracy: 1, "the top edge is tilted")
        // A clockwise angle turns the frame about the picture's centre: the centre of the crop (the picture's centre here) stays.
        let centre = CGPoint(x: (q[0].x + q[2].x) / 2, y: (q[0].y + q[2].y) / 2)
        assertEqual(centre, CGPoint(x: 210, y: 170), accuracy: 1e-6)
        XCTAssertEqual(hypot(q[1].x - q[0].x, q[1].y - q[0].y), 200, accuracy: 1e-6, "turning keeps the lengths")
    }

    func testAPointGoesToTheScreenAndBackWhateverTheTurnAndFlips() throws {
        for (angle, h, v) in [(0.0, false, false), (12.0, false, false), (-7.5, true, false), (20.0, true, true), (-30.0, false, true)] {
            let f = try frame(document(rect: [0.1, 0.2, 0.8, 0.9], angle: angle, flipH: h, flipV: v))
            for p in [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.9, y: 0.3), CGPoint(x: 0, y: 1)] {
                assertEqual(f.straightened(fromScreen: f.screen(fromStraightened: p)), p, "angle \(angle) flips \(h) \(v)", accuracy: 1e-9)
            }
        }
    }

    func testAFlipMirrorsWhereTheFrameIsDrawnNotWhichHandleIsWhich() throws {
        let f = try frame(document(rect: [0.25, 0.25, 0.5, 0.75], flipH: true))
        assertEqual(f.quad[0], CGPoint(x: 410 - 100, y: 95), "the top-left corner of the rectangle shows at the right edge's mirror")
        XCTAssertEqual(f.handles[0].name, "topLeft")
        XCTAssertEqual(f.rect, [0.25, 0.25, 0.5, 0.75], "the rectangle itself is the document's")
    }

    func testAMouseDownTakesTheNearestHandleElseTheInsideElseNothing() throws {
        let f = try frame(document())
        XCTAssertEqual(f.hit(at: CGPoint(x: 112, y: 97), radius: 14), "topLeft")
        XCTAssertEqual(f.hit(at: CGPoint(x: 210, y: 100), radius: 14), "top")
        XCTAssertEqual(f.hit(at: CGPoint(x: 305, y: 170), radius: 14), "right")
        XCTAssertEqual(f.hit(at: CGPoint(x: 210, y: 170), radius: 14), CropFrame.move)
        XCTAssertNil(f.hit(at: CGPoint(x: 30, y: 30), radius: 14))
        XCTAssertNil(f.hit(at: CGPoint(x: 330, y: 170), radius: 14), "just outside, beyond the handle's reach")
    }

    func testASmallCropCanStillBeMovedFromItsMiddle() throws {
        let f = try frame(document(rect: [0.48, 0.48, 0.52, 0.52]))
        XCTAssertEqual(f.hit(at: CGPoint(x: 210, y: 170), radius: 14), CropFrame.move, "the reach is capped by the frame's size")
    }

    func testTheThirdsAreFourLinesInsideTheFrame() throws {
        let f = try frame(document())
        XCTAssertEqual(f.thirds.count, 4)
        let verticals = f.thirds.filter { abs($0.0.x - $0.1.x) < 1e-9 }.map(\.0.x).sorted()
        XCTAssertEqual(verticals.count, 2)
        XCTAssertEqual(verticals[0], 110 + 200 / 3, accuracy: 1e-6)
        XCTAssertEqual(verticals[1], 110 + 400 / 3, accuracy: 1e-6)
    }

    func testTheRectOfADocumentWithNoCropIsTheWholeFrame() {
        XCTAssertEqual(CropFrame.rect(of: nil), [0, 0, 1, 1])
        XCTAssertEqual(CropFrame.rect(of: #"{"orientation":"Normal"}"#), [0, 0, 1, 1])
        XCTAssertEqual(CropFrame.rect(of: document(rect: [0.1, 0.2, 0.3, 0.4])), [0.1, 0.2, 0.3, 0.4])
    }

    func testResetHasNothingToDoOnAWholeUnturnedFrame() {
        XCTAssertTrue(CropFrame.isUncropped(nil))
        XCTAssertTrue(CropFrame.isUncropped(document(rect: [0, 0, 1, 1])))
        XCTAssertFalse(CropFrame.isUncropped(document(rect: [0, 0, 1, 1], flipH: true)), "Reset clears the flips, so a flip is something to reset")
        XCTAssertFalse(CropFrame.isUncropped(document(rect: [0, 0, 1, 1], flipV: true)))
        XCTAssertFalse(CropFrame.isUncropped(document(rect: [0, 0, 1, 1], angle: 2)))
        XCTAssertFalse(CropFrame.isUncropped(document(rect: [0, 0.1, 1, 1])))
    }

    func testNoPictureOrNoDocumentIsNoFrame() {
        XCTAssertNil(CropFrame(document: "not json", picture: picture, in: place))
        XCTAssertNil(CropFrame(document: document(), picture: .zero, in: place))
        XCTAssertNil(CropFrame(document: document(), picture: picture, in: .zero))
    }
}
