import XCTest
@testable import LightTableKit

final class FinalExporterTests: XCTestCase {
    func testFakeRecordsCallsAndAnswers() async {
        let fake = FakeFinalExporter { call in call.target.lastPathComponent == "b.jpg" ? .failed("no") : .done }
        let a = URL(fileURLWithPath: "/x/a.CR2"), b = URL(fileURLWithPath: "/x/b.CR2")
        let expected = ExpectedFinal(size: 3, modified: 4)
        let first = await fake.export(a, to: URL(fileURLWithPath: "/f/a.jpg"), expecting: nil)
        let second = await fake.export(b, to: URL(fileURLWithPath: "/f/b.jpg"), expecting: expected)
        XCTAssertEqual(first, .done)
        XCTAssertEqual(second, .failed("no"))
        XCTAssertEqual(fake.calls.map(\.original), [a, b])
        XCTAssertEqual(fake.calls.last?.expecting, expected)
        XCTAssertEqual(fake.calls.map(\.metadata), [.none, .none], "the old call passes no metadata")
    }

    func testMetadataIsPassedThroughTheSeam() async {
        let fake = FakeFinalExporter()
        let who = ExportMetadata(artist: "A", copyright: "B", website: "C")
        _ = await fake.export(URL(fileURLWithPath: "/x/a.CR2"), to: URL(fileURLWithPath: "/f/a.jpg"), expecting: nil, metadata: who)
        XCTAssertEqual(fake.calls.map(\.metadata), [who])
        XCTAssertEqual(ExportMetadata.none, ExportMetadata(artist: nil, copyright: nil, website: nil), "nothing built in")
    }

    func testExportSettingsDefaultsAndProblems() {
        let d = ExportSettings()
        XCTAssertEqual([d.format.rawValue, d.colourSpace.rawValue], ["jpeg", "srgb"])
        XCTAssertEqual([d.bitDepth, d.quality], [8, 98], "Q1c: 98 by default")
        XCTAssertNil(d.longEdge, "full size")
        XCTAssertNil(d.problem)
        XCTAssertEqual(ExportSettings.ColourSpace.allCases.map(\.rawValue), ["srgb", "displayP3", "adobeRgb"])
        XCTAssertNil(ExportSettings(format: .png, bitDepth: 16).problem)
        XCTAssertNotNil(ExportSettings(format: .jpeg, bitDepth: 16).problem)
        XCTAssertNotNil(ExportSettings(bitDepth: 10).problem)
        XCTAssertNotNil(ExportSettings(quality: 0).problem)
        XCTAssertNotNil(ExportSettings(quality: 101).problem)
        XCTAssertNotNil(ExportSettings(longEdge: 0).problem)
        XCTAssertNil(ExportSettings(longEdge: 1).problem)
        // LT-PNG-DITHER: off unless asked, and only for an 8-bit PNG.
        XCTAssertFalse(d.pngDither)
        XCTAssertNil(ExportSettings(format: .png, bitDepth: 8, pngDither: true).problem)
        XCTAssertNotNil(ExportSettings(format: .png, bitDepth: 16, pngDither: true).problem)
        for format in [ExportSettings.Format.jpeg, .tiff, .jxl] {
            XCTAssertNotNil(ExportSettings(format: format, bitDepth: 8, pngDither: true).problem, format.rawValue)
        }
    }

    /// S-T: a TIFF is 16-bit and LZW unless asked; 8-bit is allowed; its extensions are .tif and .tiff only.
    func testTiffDefaultsAndExtensions() {
        let t = ExportSettings(format: .tiff)
        XCTAssertEqual(t.bitDepth, 16)
        XCTAssertEqual(t.compression, .lzw)
        XCTAssertNil(t.problem)
        XCTAssertNil(ExportSettings(format: .tiff, bitDepth: 8, compression: .none).problem)
        XCTAssertNotNil(ExportSettings(format: .tiff, bitDepth: 32).problem)
        XCTAssertEqual(ExportSettings(format: .png).bitDepth, 8, "PNG stays 8-bit by default")
        XCTAssertEqual(ExportSettings.Compression.allCases.map(\.rawValue), ["none", "lzw"])
        XCTAssertEqual(ExportSettings.Format.tiff.fileExtension, "tif")
        XCTAssertEqual(ExportSettings.Format.tiff.fileExtensions, ["tif", "tiff"])
        XCTAssertEqual(ExportSettings.Format.jpeg.fileExtensions, ["jpg", "jpeg"])
    }
}
