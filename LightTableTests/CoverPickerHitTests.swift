//
//  CoverPickerHitTests.swift
//  LightTableTests
//
//  BUG-FEATURED: in Choose a Featured Image (and Choose a Cover) a filled thumbnail overflows its 3:2 tile, and
//  clipShape clips only the drawing, so a click could land on a neighbour's overflow. The views are not compiled into
//  the tests, so the fix is read from the source: each tile's hit area is its own rounded rectangle.
//

import XCTest

final class CoverPickerHitTests: XCTestCase {
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    func testEachTileIsHitOnlyInsideItself() throws {
        let source = try String(contentsOf: repo.appending(path: "LightTable/Views/SettingsTab.swift"), encoding: .utf8)
        let picker = try XCTUnwrap(source.range(of: "struct CoverPicker: View {")).upperBound
        let body = String(source[picker...].prefix(3000))
        let fill = try XCTUnwrap(body.range(of: "Thumbnail(url: choice.url, fill: true)"))
        let label = try XCTUnwrap(body.range(of: ".buttonStyle(CardButtonStyle())"))
        let between = body[fill.upperBound..<label.lowerBound]
        XCTAssertTrue(between.contains(".contentShape(RoundedRectangle(cornerRadius: ChromeStyle.corner, style: .continuous))"))
    }
}
