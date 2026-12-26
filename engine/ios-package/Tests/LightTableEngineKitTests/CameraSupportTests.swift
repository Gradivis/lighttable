import XCTest
@testable import LightTableEngineKit

/// Opt-in: set LT_CAMCHECK_SAMPLES to a folder of public Canon raw samples. Mirrors the Mac camcheck probe.
final class CameraSupportTests: XCTestCase {
    func testCanon5DIV_B13A0729() throws { try check("B13A0729.CR2") }
    func testCanon5DIV_B13A0734() throws { try check("B13A0734.CR2") }
    func testCanon6DII() throws { try check("6DII-RAW.CR2") }
    func testCanonR6II_raw_normal() throws { try check("canon-r6m2-img_0346-raw-normal-full.cr3") }
    func testCanonR6II_raw_dual() throws { try check("canon-r6m2-img_0351-raw-dual-full.cr3") }
    func testCanonR6II_craw_normal() throws { try check("canon-r6m2-img_0361-craw-normal-full.cr3") }

    private func check(_ name: String) throws {
        let samples = ProcessInfo.processInfo.environment["LT_CAMCHECK_SAMPLES"] ?? ""
        try XCTSkipIf(samples.isEmpty, "LT_CAMCHECK_SAMPLES unset")
        let source = URL(fileURLWithPath: samples).appendingPathComponent(name)
        try XCTSkipUnless(FileManager.default.fileExists(atPath: source.path), "\(name) missing")

        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("lt-camm1-\(UUID().uuidString)")
        let models = work.appendingPathComponent("models"), dnwork = work.appendingPathComponent("dnwork")
        for dir in [work, models, dnwork] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        defer { try? fm.removeItem(at: work) }
        let raws = work.appendingPathComponent("raws"), out = work.appendingPathComponent("out")
        for dir in [raws, out] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        let copy = raws.appendingPathComponent(name)
        try fm.copyItem(at: source, to: copy)

        let session = try LightTableEngineSession(configJSON: """
            {"memoryBudgetMb":512,"configDir":"\(work.path)","lensDatabase":false,\
            "denoiseModelsDir":"\(models.path)","denoiseWorkDir":"\(dnwork.path)"}
            """)
        let reply = try session.execute("library.import", json: "{\"paths\":[\"\(copy.path)\"],\"mode\":\"add\"}")
        let id = try XCTUnwrap(firstNumber(after: "\"imported\"", in: reply), "\(name): no imported id in \(reply)")

        _ = try session.execute("library.select", json: "{\"ids\":[\(id)],\"active\":\(id)}")
        _ = try session.execute("develop.get")

        let jpeg = out.appendingPathComponent("out.jpg")
        _ = try session.execute("app.export", json: """
            {"id":\(id),"target":"\(jpeg.path)","format":"jpeg","quality":90,"longEdge":1600}
            """)
        let jpegData = try Data(contentsOf: jpeg)
        XCTAssertGreaterThan(jpegData.count, 100_000, "\(name): jpeg too small")
        XCTAssertEqual(Array(jpegData.prefix(2)), [0xFF, 0xD8], "\(name): not a JPEG")

        var pngs: [Data] = []
        for (label, denoise) in [("plain", 0), ("dn", 100)] {
            _ = try session.execute("develop.merge", json: "{\"settings\":{\"enhance\":{\"denoise\":\(denoise)}}}")
            let png = out.appendingPathComponent("\(label).png")
            _ = try session.execute("app.export", json: """
                {"id":\(id),"target":"\(png.path)","format":"png","longEdge":512}
                """)
            pngs.append(try Data(contentsOf: png))
        }
        XCTAssertNotEqual(pngs[0], pngs[1], "\(name): denoise made no difference")

        let dng = out.appendingPathComponent("x.colour.dng")
        _ = try session.execute("lt.cameraColourDng", json: "{\"id\":\(id),\"target\":\"\(dng.path)\"}")
        XCTAssertTrue(fm.fileExists(atPath: dng.path), "\(name): no colour DNG")
    }

    private func firstNumber(after key: String, in text: String) -> UInt64? {
        guard let range = text.range(of: key) else { return nil }
        let digits = text[range.upperBound...].drop { !$0.isNumber }.prefix { $0.isNumber }
        return UInt64(digits)
    }
}
