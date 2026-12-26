import XCTest

final class PhotoInfoTests: XCTestCase {
    private func sample() -> PhotoDetails {
        var info = PhotoDetails()
        info.iso = 400
        info.fNumber = 2.0
        info.exposureTime = 0.001
        info.focalLength = 47.6
        info.make = "SONY"
        info.model = "ILCE-7M4"
        info.lens = "FE 50mm F1.2 GM"
        info.pixelWidth = 5712
        info.pixelHeight = 4284
        info.fileName = "DSC00123.ARW"
        info.fileSize = 6_700_000
        info.fileType = "arw"
        info.colourProfile = "sRGB IEC61966-2.1"
        info.captured = "2026:11:15 12:05:09"
        return info
    }

    func testApertureShowsOneDecimal() {
        XCTAssertEqual(PhotoDetails.apertureText(2.0), "f/2.0")
        XCTAssertEqual(PhotoDetails.apertureText(5.6), "f/5.6")
        XCTAssertNil(PhotoDetails.apertureText(0))
        XCTAssertNil(PhotoDetails.apertureText(nil))
    }

    func testShutterIsAFractionUnderASecondAndSecondsAbove() {
        XCTAssertEqual(PhotoDetails.shutterText(0.001), "1/1000")
        XCTAssertEqual(PhotoDetails.shutterText(1.0 / 250), "1/250")
        XCTAssertEqual(PhotoDetails.shutterText(2.5), "2.5 s")
        XCTAssertEqual(PhotoDetails.shutterText(30), "30 s")
        XCTAssertEqual(PhotoDetails.shutterText(1), "1 s")
        XCTAssertNil(PhotoDetails.shutterText(0))
        XCTAssertNil(PhotoDetails.shutterText(nil))
    }

    func testFocalLengthIsRoundedToAWholeMillimetre() {
        XCTAssertEqual(PhotoDetails.focalText(47.6), "48 mm")
        XCTAssertEqual(PhotoDetails.focalText(24), "24 mm")
        XCTAssertNil(PhotoDetails.focalText(nil))
    }

    func testFileSizeUsesFixedDecimalUnits() {
        XCTAssertEqual(PhotoDetails.sizeText(6_700_000), "6.7 MB")
        XCTAssertEqual(PhotoDetails.sizeText(512), "512 B")
        XCTAssertEqual(PhotoDetails.sizeText(48_200), "48.2 KB")
        XCTAssertEqual(PhotoDetails.sizeText(2_500_000_000), "2.50 GB")
        XCTAssertNil(PhotoDetails.sizeText(nil))
    }

    func testDimensionsAndDate() {
        XCTAssertEqual(PhotoDetails.dimensionsText(5712, 4284), "5712 x 4284")
        XCTAssertNil(PhotoDetails.dimensionsText(5712, nil))
        XCTAssertEqual(PhotoDetails.dateText("2026:11:15 12:05:09"), "15 Nov 2026, 12:05")
        XCTAssertNil(PhotoDetails.dateText("garbage"))
        XCTAssertNil(PhotoDetails.dateText(nil))
    }

    func testTheFourCellsInOrderWithTheirValues() {
        let cells = sample().cells
        XCTAssertEqual(cells.map(\.text), ["400", "f/2.0", "1/1000", "48 mm"])
        XCTAssertEqual(cells.map(\.isMissing), [false, false, false, false])
        XCTAssertEqual(Set(cells.map(\.symbol)).count, 4)
    }

    func testEachCellHasItsCaption() {
        XCTAssertEqual(sample().cells.map(\.caption), ["ISO", "Aperture", "Shutter", "Focal"])
    }

    func testMissingValuesShowADashAndDimTheCell() {
        let cells = PhotoDetails().cells
        XCTAssertEqual(cells.map(\.text), ["-", "-", "-", "-"])
        XCTAssertEqual(cells.map(\.isMissing), [true, true, true, true])
        var partial = PhotoDetails()
        partial.iso = 100
        XCTAssertEqual(partial.cells.map(\.isMissing), [false, true, true, true])
    }

    func testTheListRows() {
        let rows = sample().rows
        XCTAssertEqual(rows.map(\.key), ["Date", "Dimensions", "File Name", "Size", "File Format", "Colour profile", "Camera", "Lens"])
        XCTAssertEqual(rows.map(\.value), ["15 Nov 2026, 12:05", "5712 x 4284", "DSC00123.ARW", "6.7 MB", "ARW", "sRGB IEC61966-2.1",
                                           "SONY ILCE-7M4", "FE 50mm F1.2 GM"])
        XCTAssertEqual(PhotoDetails().rows.map(\.value), Array(repeating: "-", count: 8))
    }

    func testCameraDoesNotRepeatTheMakeInTheModel() {
        var info = PhotoDetails()
        info.make = "Canon"
        info.model = "Canon EOS R5"
        XCTAssertEqual(info.rows.first { $0.key == "Camera" }?.value, "Canon EOS R5")
        info.make = "SONY"
        info.model = nil
        XCTAssertEqual(info.rows.first { $0.key == "Camera" }?.value, "SONY")
    }

    func testReadingAMissingFileGivesOnlyItsName() {
        let info = PhotoDetails.read(URL(fileURLWithPath: "/nonexistent-photoinfo-test/IMG_0001.CR3"))
        XCTAssertEqual(info.fileName, "IMG_0001.CR3")
        XCTAssertEqual(info.fileType, "cr3")
        XCTAssertNil(info.iso)
        XCTAssertNil(info.fileSize)
    }
}
