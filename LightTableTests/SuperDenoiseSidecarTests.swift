//
//  SuperDenoiseSidecarTests.swift
//  LightTableTests
//
//  Slice RF2, beside SidecarWriterParityTests: Kit's SidecarWriter with `lt:superDenoise` set and not set. The key is
//  additive: a sidecar round-trips with it and without it, and every other key (lc:settings, crs:, xmp:, the other
//  lt: ones) is left as it was. Temporary folders only; nothing is deleted.
//

import Foundation
import LightTableKit
import XCTest

final class SuperDenoiseSidecarTests: XCTestCase {
    private func sidecar(_ fixture: String) throws -> URL {
        let folder = FileManager.default.testTemporaryDirectory.appending(path: "rf2-sidecar-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "IMG_0001.xmp")
        try Data(fixture.utf8).write(to: url)
        return url
    }

    private func read(_ url: URL) throws -> SidecarReader {
        try XCTUnwrap(SidecarReader.read(try Data(contentsOf: url)))
    }

    func testTheKeyIsWrittenAndReadBackAndNothingElseChanges() throws {
        for name in ["lightroom", "lighttable"] {
            let url = try sidecar(try XCTUnwrap(SidecarWriterParityTests.fixtures[name]))
            let before = try read(url)
            let json = SuperDenoiseSettings(on: true, amount: 45).json
            _ = try SidecarWriter.update(sidecar: url, expected: PathStamp.of(url)) { SidecarWriter.setSuperDenoise(json, in: $0) }
            let after = try read(url)
            XCTAssertEqual(after.ltSuperDenoise, json, name)
            XCTAssertEqual(SuperDenoiseSettings.read(after.ltSuperDenoise).settings, SuperDenoiseSettings(on: true, amount: 45), name)
            XCTAssertEqual(after.lcSettings, before.lcSettings, name)
            XCTAssertEqual(after.crsValues, before.crsValues, name)
            XCTAssertEqual(after.crsDigest, before.crsDigest, name)
            XCTAssertEqual(after.ltNeural, before.ltNeural, name)
            XCTAssertEqual(after.lt.filter { !["superDenoise", "editor", "edited", "crs"].contains($0.key) },
                           before.lt.filter { !["editor", "edited", "crs"].contains($0.key) }, name)
            let text = try String(contentsOf: url, encoding: .utf8)
            if name == "lightroom" { XCTAssertTrue(text.contains("xmp:Rating=\"2\""), "the rating stays as it was") }
        }
    }

    func testASidecarWithoutTheKeyStaysWithoutIt() throws {
        let url = try sidecar(try XCTUnwrap(SidecarWriterParityTests.fixtures["lighttable"]))
        XCTAssertNil(try read(url).ltSuperDenoise)
        _ = try SidecarWriter.update(sidecar: url, expected: PathStamp.of(url)) { SidecarWriter.setSettings("{\"new\":true}", in: $0) }
        let after = try read(url)
        XCTAssertNil(after.ltSuperDenoise)
        XCTAssertEqual(after.lcSettings, "{\"new\":true}")
    }

    func testSettingItAgainReplacesOnlyItsOwnValue() throws {
        let url = try sidecar(try XCTUnwrap(SidecarWriterParityTests.fixtures["lighttable"]))
        _ = try SidecarWriter.update(sidecar: url, expected: PathStamp.of(url)) {
            SidecarWriter.setSuperDenoise(SuperDenoiseSettings(on: true, amount: 30).json, in: $0)
        }
        let middle = try read(url)
        _ = try SidecarWriter.update(sidecar: url, expected: PathStamp.of(url)) {
            SidecarWriter.setSuperDenoise(SuperDenoiseSettings(on: false, amount: 80).json, in: $0)
        }
        let after = try read(url)
        XCTAssertEqual(SuperDenoiseSettings.read(after.ltSuperDenoise).settings, SuperDenoiseSettings(on: false, amount: 80))
        XCTAssertEqual(after.lcSettings, middle.lcSettings)
        XCTAssertEqual(after.ltNeural, middle.ltNeural)
    }

    func testAFirstSidecarCanCarryTheKey() throws {
        let folder = FileManager.default.testTemporaryDirectory.appending(path: "rf2-first-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "IMG_0002.xmp")
        _ = try SidecarWriter.create(sidecar: url) {
            SidecarWriter.setSettings("{\"a\":1}", in: $0)
            SidecarWriter.setSuperDenoise(SuperDenoiseSettings(on: true).json, in: $0)
        }
        XCTAssertEqual(SuperDenoiseSettings.read(try read(url).ltSuperDenoise).settings, SuperDenoiseSettings(on: true, amount: 30))
    }
}
