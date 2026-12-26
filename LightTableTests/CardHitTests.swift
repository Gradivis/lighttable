//
//  CardHitTests.swift
//  LightTableTests
//
//  CARD-HIT: Home's photoshoot, gallery and customer cards, the gallery cards of a customer page, the Presets tiles and
//  the sidebar thumbnails fill a picture into a box, and clipShape clips only the drawing, so a click could land on a
//  neighbour's overflow. The views are not compiled into the tests, so the fix is read from the source: each clip is
//  followed by a contentShape of the same rounded rectangle. Needs checking by eye.
//

import XCTest

final class CardHitTests: XCTestCase {
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    private func lines(_ file: String) throws -> [Substring] {
        try String(contentsOf: repo.appending(path: file), encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
    }

    private func assertClipHasHitShape(_ file: String, clip: String, hit: String, count: Int, line: UInt = #line) throws {
        let all = try lines(file)
        let clips = all.indices.filter { all[$0].contains(clip) }
        XCTAssertEqual(clips.count, count, file, line: line)
        for index in clips {
            XCTAssertTrue(all[index + 1].contains(hit), "\(file):\(index + 1) clip without its own hit shape", line: line)
        }
    }

    func testHomeCardsAreHitOnlyInsideTheirThumbnail() throws {
        let shape = "RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)"
        let home = try lines("LightTable/Views/HomeView.swift")
        let clips = home.indices.filter { home[$0].contains(".clipShape(\(shape))") }
        XCTAssertEqual(clips.count, 2)
        for index in clips { XCTAssertTrue(home[index + 1].contains(".contentShape(\(shape))")) }
        try assertClipHasHitShape("LightTable/Views/PersonaPicker.swift", clip: ".clipShape(\(shape))", hit: ".contentShape(\(shape))", count: 1)
    }

    func testOtherFilledThumbnailsAreHitOnlyInsideThemselves() throws {
        let tile = "RoundedRectangle(cornerRadius: Theme.tileCorner, style: .continuous)"
        try assertClipHasHitShape("LightTable/Views/ClientPage.swift", clip: ".clipShape(\(tile))", hit: ".contentShape(\(tile))", count: 1)
        try assertClipHasHitShape("LightTable/Views/PresetsView.swift", clip: ".clipShape(RoundedRectangle(cornerRadius: ChromeStyle.tileCorner))",
                                  hit: ".contentShape(RoundedRectangle(cornerRadius: ChromeStyle.tileCorner))", count: 1)
        let four = "RoundedRectangle(cornerRadius: 4, style: .continuous)"
        let theme = try lines("LightTable/Views/Theme.swift")
        let clip = try XCTUnwrap(theme.firstIndex { $0.contains(".clipShape(\(four))") })
        XCTAssertTrue(theme[clip + 1].contains(".contentShape(\(four))"))
    }
}
