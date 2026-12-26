//
//  ArtemisAskTests.swift
//  LightTableTests
//
//  ASK-UX: every "Artemis asks" question reads as a question, one fact per line, one photo
//  per line, a small footer, and file internals only under Details. Programmatic only: the sheet is not clicked.
//

import XCTest

final class ArtemisAskTests: XCTestCase {
    func testPlainIsOneFactPerLineWithTheFooterAndDetailsLast() {
        let ask = ArtemisAsk(title: "Record a Pexels licence?",
                             facts: [.init("Photo", "5DM02552"), .init("Buyer", "Pexels (free site)")],
                             sections: [.init("Left out (1)", ["X: no original"])],
                             footer: "Only the licence record changes. Nothing is deleted.", details: ["5DM02552 from 5DM02552.CR2 e002fe81"])
        XCTAssertEqual(ask.plain.components(separatedBy: "\n"), [
            "Record a Pexels licence?", "Photo: 5DM02552", "Buyer: Pexels (free site)", "Left out (1):", "- X: no original",
            "Only the licence record changes. Nothing is deleted.", "Details: 5DM02552 from 5DM02552.CR2 e002fe81",
        ])
    }

    func testCleanedTakesControlAndFormatCharactersOutOfEveryField() {
        let ask = ArtemisAsk(title: "A\u{202E}b?", facts: [.init("L\u{200B}", "v\u{0007}")], sections: [.init("H\u{202E}", ["l\u{202E}"])],
                             footer: "f\u{202E}", details: ["d\u{202E}"]).cleaned()
        XCTAssertFalse(ask.plain.replacingOccurrences(of: "\n", with: "").unicodeScalars.contains {
            [.control, .format].contains($0.properties.generalCategory)
        }, ask.plain)
        XCTAssertEqual(ask.title, "Ab?")
    }

    func testDaysAndLinksReadAsPeopleWriteThem() {
        XCTAssertEqual(ArtemisAsk.day("2026-11-25"), "25 Nov 2026")
        XCTAssertEqual(ArtemisAsk.day("2026-01-05"), "5 Jan 2026")
        XCTAssertEqual(ArtemisAsk.day("soon"), "soon")
        XCTAssertEqual(ArtemisAsk.link("https://www.pexels.com/photo/10000023/"), "pexels.com/photo/10000023")
        XCTAssertEqual(ArtemisAsk.link("ID-123"), "ID-123")
        XCTAssertEqual(ArtemisAsk.count(1, "photo"), "1 photo")
        XCTAssertEqual(ArtemisAsk.count(3, "photo"), "3 photos")
    }

    func testAQuestionMadeFromOneSentenceIsJustItsTitle() {
        let request = ArtemisRequest(id: "a", summary: "Assistant asks A.", action: .removeBackupDestination(id: "a"))
        XCTAssertEqual(request.summary, "Assistant asks A.")
    }

    /// No question shows a content hash outside Details.
    static func assertNoHashOutsideDetails(_ ask: ArtemisAsk, file: StaticString = #filePath, line: UInt = #line) {
        var shown = ask
        shown.details = []
        XCTAssertNil(shown.plain.range(of: #"\b[0-9a-f]{8,}\b"#, options: .regularExpression), shown.plain, file: file, line: line)
    }
}
