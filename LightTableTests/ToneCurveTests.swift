import XCTest

final class ToneCurveTests: XCTestCase {
    private func curve(_ pairs: [(Double, Double)]) -> ToneCurve {
        ToneCurve(pairs.map { ToneCurve.Node(x: $0.0, y: $0.1) })
    }

    func testIdentityIsEmptyOrTheTwoEnds() {
        XCTAssertTrue(ToneCurve().isIdentity)
        XCTAssertTrue(ToneCurve([]).isIdentity)
        XCTAssertFalse(curve([(0, 0), (0.5, 0.6), (1, 1)]).isIdentity)
        XCTAssertFalse(curve([(0, 0.1), (1, 1)]).isIdentity)
    }

    func testNodesAreSortedAndClamped() {
        let made = curve([(1.4, 0.5), (-0.2, 2), (0.5, 0.5)])
        XCTAssertEqual(made.nodes.map(\.x), [0, 0.5, 1])
        XCTAssertEqual(made.nodes.map(\.y), [1, 0.5, 0.5])
    }

    func testAddingPutsANodeOnTheCurveInOrder() throws {
        let added = try XCTUnwrap(ToneCurve().adding(x: 0.4))
        XCTAssertEqual(added.index, 1)
        XCTAssertEqual(added.curve.nodes[1].x, 0.4, accuracy: 1e-9)
        XCTAssertEqual(added.curve.nodes[1].y, 0.4, accuracy: 1e-6)
    }

    func testAddingRefusesANodeTooCloseOrAFullCurve() {
        XCTAssertNil(ToneCurve().adding(x: 0.01))
        let full = ToneCurve((0..<ToneCurve.maxNodes).map { ToneCurve.Node(x: Double($0) / 15, y: 0.5) })
        XCTAssertEqual(full.nodes.count, ToneCurve.maxNodes)
        XCTAssertNil(full.adding(x: 0.5 / 15 + 0.03))
    }

    func testMovingKeepsEndsInXAndStopsAtNeighbours() {
        let base = curve([(0, 0), (0.3, 0.3), (0.6, 0.6), (1, 1)])
        let end = base.moving(0, toX: 0.4, y: 0.2)
        XCTAssertEqual(end.nodes[0].x, 0)
        XCTAssertEqual(end.nodes[0].y, 0.2, accuracy: 1e-9)
        let across = base.moving(1, toX: 0.9, y: 2)
        XCTAssertEqual(across.nodes[1].x, 0.6 - ToneCurve.minGap, accuracy: 1e-9)
        XCTAssertEqual(across.nodes[1].y, 1)
        XCTAssertEqual(base.moving(2, toX: 0.0, y: 0.5).nodes[2].x, 0.3 + ToneCurve.minGap, accuracy: 1e-9)
    }

    func testRemovingKeepsTheEnds() {
        let base = curve([(0, 0), (0.5, 0.7), (1, 1)])
        XCTAssertEqual(base.removing(1).nodes.count, 2)
        XCTAssertEqual(base.removing(0), base)
        XCTAssertEqual(base.removing(2), base)
    }

    func testNodeIndexNearTakesTheClosestWithinTolerance() {
        let base = curve([(0, 0), (0.5, 0.7), (1, 1)])
        XCTAssertEqual(base.nodeIndex(near: 0.52, 0.68, tolerance: 0.05), 1)
        XCTAssertNil(base.nodeIndex(near: 0.3, 0.3, tolerance: 0.05))
    }

    func testValueFollowsTheDiagonalAndPassesThroughNodesWithoutOvershoot() {
        XCTAssertEqual(ToneCurve().value(at: 0.37), 0.37, accuracy: 1e-9)
        let s = curve([(0, 0), (0.25, 0.15), (0.75, 0.85), (1, 1)])
        XCTAssertEqual(s.value(at: 0.25), 0.15, accuracy: 1e-9)
        XCTAssertEqual(s.value(at: 0.75), 0.85, accuracy: 1e-9)
        let samples = s.samples()
        XCTAssertEqual(samples.count, 65)
        XCTAssertTrue(zip(samples, samples.dropFirst()).allSatisfy { $0.y <= $1.y + 1e-9 })
        XCTAssertTrue(samples.allSatisfy { (0...1).contains($0.y) })
    }

    func testChannelNamesAndTitles() {
        XCTAssertEqual(ToneCurve.Channel.allCases.map(\.engineName), ["master", "red", "green", "blue"])
        XCTAssertEqual(ToneCurve.Channel.allCases.map(\.title), ["RGB", "R", "G", "B"])
    }

    func testCommandParamsAreTheEnginesPointPairs() throws {
        let params = curve([(0, 0), (0.5, 0.25), (1, 1)]).commandParams(.rgb)
        XCTAssertEqual(params, #"{"channel":"master","points":[[0.00000,0.00000],[0.50000,0.25000],[1.00000,1.00000]]}"#)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(ToneCurve().commandParams(.blue).utf8)) as? [String: Any])
        XCTAssertEqual(object["channel"] as? String, "blue")
        XCTAssertEqual(ToneCurve.resetPointCurvesParams, #"{"channel":"point"}"#)
    }

    func testParseReadsAChannelFromTheDocument() {
        let document = #"{"curve":{"master":[{"x":0,"y":0.05},{"x":0.5,"y":0.55},{"x":1,"y":0.95}],"red":[],"green":[],"blue":[]}}"#
        let master = ToneCurve.parse(document: document, channel: .rgb)
        XCTAssertEqual(master.nodes.count, 3)
        XCTAssertEqual(master.nodes[1].y, 0.55, accuracy: 1e-9)
        XCTAssertTrue(ToneCurve.parse(document: document, channel: .red).isIdentity)
        XCTAssertTrue(ToneCurve.parse(document: nil, channel: .rgb).isIdentity)
        XCTAssertTrue(ToneCurve.parse(document: "not json", channel: .rgb).isIdentity)
    }

    func testRoundTripThroughCommandParamsAndDocument() throws {
        let original = curve([(0, 0), (0.2, 0.1), (0.8, 0.9), (1, 1)])
        let params = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(original.commandParams(.rgb).utf8)) as? [String: Any])
        let pairs = try XCTUnwrap(params["points"] as? [[Double]])
        let document = #"{"curve":{"master":[\#(pairs.map { "{\"x\":\($0[0]),\"y\":\($0[1])}" }.joined(separator: ","))]}}"#
        XCTAssertEqual(ToneCurve.parse(document: document, channel: .rgb), original)
    }

    func testHasEditsSeesAnyChannelAndTheToneCurveResetUsesIt() {
        let edited = #"{"curve":{"blue":[{"x":0,"y":0},{"x":0.5,"y":0.6},{"x":1,"y":1}]}}"#
        let plain = #"{"curve":{"master":[{"x":0,"y":0},{"x":1,"y":1}]}}"#
        XCTAssertTrue(ToneCurve.hasEdits(edited))
        XCTAssertFalse(ToneCurve.hasEdits(plain))
        XCTAssertFalse(ToneCurve.hasEdits(nil))
        XCTAssertTrue(LightroomLayout.hasEditsToReset(panelID: "toneCurve", controlsChanged: false, document: edited))
        XCTAssertFalse(LightroomLayout.hasEditsToReset(panelID: "toneCurve", controlsChanged: false, document: plain))
        XCTAssertFalse(LightroomLayout.hasEditsToReset(panelID: "basic", controlsChanged: false, document: edited))
        XCTAssertTrue(LightroomLayout.clearsPointCurves(panelID: "toneCurve"))
        XCTAssertFalse(LightroomLayout.clearsPointCurves(panelID: "crop"))
    }
}
