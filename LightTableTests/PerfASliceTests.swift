//
//  PerfASliceTests.swift
//  LightTableTests
//
//  PERF-A: the loupe's ask values (EditPicture, PrefetchAsk, ProofAsk) no longer change twice in a frame by their own
//  doing. Views are not in the test bundle: the logic is tested, the wiring is read from the source.
//

import AppKit
import LightTableKit
import XCTest

final class PerfASliceTests: XCTestCase {
    private func loupeSource() throws -> String {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: repo.appending(path: "LightTable/Views/OriginalLoupe.swift"), encoding: .utf8)
    }

    /// The render box before the settle is the wanted box of an unmeasured view, which is the old square: seeding
    /// `fitBox` from the measured area therefore changes nothing the asks see.
    func testAnUnmeasuredViewWantsTheOldSquare() {
        XCTAssertEqual(FitRenderSize.box(view: .zero, scale: 2), FitRenderSize.Box(square: EditPanel.renderLongEdge))
    }

    func testTheRenderBoxFollowsTheWantedBoxUntilSettled() throws {
        let source = try loupeSource()
        XCTAssertTrue(source.contains("private var renderBox: FitRenderSize.Box { fitBox ?? wantedBox }"))
    }

    func testProofAskIgnoresThePictureWhileProofingIsOff() throws {
        let image = NSImage(size: NSSize(width: 4, height: 4))
        XCTAssertNil(SoftProofAsk.source(proofing: false, of: image))
        XCTAssertNil(SoftProofAsk.source(proofing: true, of: nil))
        XCTAssertEqual(SoftProofAsk.source(proofing: true, of: image), ObjectIdentifier(image))
        let source = try loupeSource()
        XCTAssertEqual(source.components(separatedBy: "SoftProofAsk.source(proofing: proofing != nil").count - 1, 2)
    }

    func testARenderFailureIsOnlyClearedWhenThereIsOne() throws {
        var failure = OriginalLoupeModel.RenderFailure()
        XCTAssertFalse(failure.pending)
        failure.failed(for: "a", draft: false)
        XCTAssertTrue(failure.pending)
        failure.submitted()
        XCTAssertFalse(failure.pending)
        let source = try loupeSource()
        XCTAssertTrue(source.contains("if renderFailure.pending { renderFailure.submitted() }"))
        XCTAssertTrue(source.contains("{ if edited != nil { edited = nil } }"))
    }
}
