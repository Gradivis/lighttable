//
//  DenoiseRulesTests.swift
//  LightTableTests
//
//  LL-d: the denoise rules table: matching by camera and ISO band, first rule wins, the file kept across saves.
//

import XCTest

@MainActor
final class DenoiseRulesTests: XCTestCase {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "rules-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testTheFirstMatchingRuleGivesTheAmount() {
        let rules = [DenoiseRule(camera: "Canon EOS 5D Mark III", isoFrom: 3200, isoTo: 6399, amount: 30),
                     DenoiseRule(camera: " canon eos 5d mark iii ", isoFrom: 6400, isoTo: nil, amount: 50),
                     DenoiseRule(camera: "", isoFrom: 1600, isoTo: nil, amount: 15)]
        XCTAssertEqual(DenoiseRules.amount(in: rules, model: "Canon EOS 5D Mark III", iso: 3200), 30)
        XCTAssertEqual(DenoiseRules.amount(in: rules, model: "Canon EOS 5D Mark III", iso: 6399), 30)
        XCTAssertEqual(DenoiseRules.amount(in: rules, model: "Canon EOS 5D Mark III", iso: 25600), 50)
        XCTAssertEqual(DenoiseRules.amount(in: rules, model: "X-T5", iso: 3200), 15, "any camera")
        XCTAssertNil(DenoiseRules.amount(in: rules, model: "X-T5", iso: 800))
        XCTAssertNil(DenoiseRules.amount(in: rules, model: "Canon EOS 5D Mark III", iso: nil))
        XCTAssertEqual(rules[1].summary, " canon eos 5d mark iii , ISO 6400 and above: 50")
    }

    func testRulesSaveInOrderAndKeepKeysThisVersionDoesNotKnow() throws {
        let dir = try folder()
        let url = dir.appending(path: DenoiseRules.fileName)
        try Data(#"{"version":1,"future":"kept","rules":[{"camera":"A","isoFrom":100,"amount":5,"note":"kept too"}]}"#.utf8).write(to: url)
        let store = DenoiseRules(folder: dir)
        XCTAssertEqual(store.rules.map(\.amount), [5])
        try store.save([DenoiseRule(camera: "B ", isoFrom: 3200, isoTo: 6399, amount: 40), DenoiseRule(camera: "", isoFrom: 6400, isoTo: nil, amount: 60)])
        let object = try XCTUnwrap(JSONFile.read(url))
        XCTAssertEqual(object["future"] as? String, "kept")
        let rows = try XCTUnwrap(object["rules"] as? [[String: Any]])
        XCTAssertEqual(rows[0]["note"] as? String, "kept too")
        XCTAssertEqual(rows[0]["camera"] as? String, "B")
        XCTAssertEqual(DenoiseRules(folder: dir).rules.map(\.summary), ["B, ISO 3200 to 6399: 40", "Any camera, ISO 6400 and above: 60"])
    }

    func testANewerOrUnreadableFileIsNeverWrittenOver() throws {
        let dir = try folder()
        let url = dir.appending(path: DenoiseRules.fileName)
        let newer = Data(#"{"version":2,"rules":[{"camera":"A","isoFrom":100,"amount":5}]}"#.utf8)
        try newer.write(to: url)
        let store = DenoiseRules(folder: dir)
        XCTAssertNotNil(store.problem)
        XCTAssertEqual(store.rules.count, 1, "still read")
        XCTAssertThrowsError(try store.save([]))
        XCTAssertEqual(try Data(contentsOf: url), newer)
        try Data("not json".utf8).write(to: url)
        let broken = DenoiseRules(folder: dir)
        XCTAssertNotNil(broken.problem)
        XCTAssertThrowsError(try broken.save([]))
    }
}
