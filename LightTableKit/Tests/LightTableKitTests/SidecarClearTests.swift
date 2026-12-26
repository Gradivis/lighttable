//
//  SidecarClearTests.swift
//  LightTableKitTests
//
//  HIST2 (Reset to Original): `SidecarWriter.clearLightTableEdits` takes off `lc:settings`, `lt:neuralStrokes` and
//  `lt:superDenoise` and nothing else: every `crs:` key, every unknown element, comment and byte stays exactly as it
//  was. Every file is in this run's own folder.
//

import Foundation
@testable import LightTableKit
import XCTest

final class SidecarClearTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "SidecarClear/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private var sidecar: URL { folder.appending(path: "IMG_0001.xmp") }

    private let settings = #"<lc:settings>{"light":{"exposure":1.5},"profile":{"id":"lc.vivid"}}</lc:settings>"#
    private let strokes = #"<lt:neuralStrokes>{"v":1,"strokes":[]}</lt:neuralStrokes>"#
    private let denoise = #" lt:superDenoise='{"amount":40,"on":true}'"#

    /// A Lightroom-and-LightTable sidecar: crs: as attributes and a curve as an element, an unknown namespace, a comment
    /// and odd white space, LightTable's three properties, and its marker as this clear will write it.
    private func packet(marker digest: String, edited: String, settings: String, strokes: String, denoise: String) -> String {
        """
        <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 7.0">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <!-- kept as it is -->
          <rdf:Description rdf:about=""
            xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
            xmlns:lc="http://ns.lightcraft.app/lc/1.0/"
            xmlns:lt="http://ns.lighttable.app/lt/1.0/"
            xmlns:foo="http://example.com/foo/"
            crs:Exposure2012="+0.50"   crs:Contrast2012="+12"
            crs:HasCrop="True" crs:CropTop="0.1"\(denoise)
            foo:kept="yes">
           <crs:ToneCurvePV2012><rdf:Seq><rdf:li>0, 0</rdf:li><rdf:li>255, 255</rdf:li></rdf:Seq></crs:ToneCurvePV2012>
           \(settings)
           <foo:thing a="1">  unknown &amp; kept  </foo:thing>
           \(strokes)
           <lt:editor>lightcraft</lt:editor>
           <lt:edited>\(edited)</lt:edited>
           <lt:crs>\(digest)</lt:crs>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """
    }

    func testClearingKeepsEveryCrsKeyAndUnknownByteForByte() throws {
        let probe = packet(marker: "", edited: "", settings: settings, strokes: strokes, denoise: denoise)
        let digest = try XCTUnwrap(SidecarReader.read(Data(probe.utf8))).crsDigest
        let edited = ISO8601DateFormatter().string(from: now)
        let before = packet(marker: digest, edited: edited, settings: settings, strokes: strokes, denoise: denoise)
        try Data(before.utf8).write(to: sidecar)
        let crsBefore = try XCTUnwrap(SidecarReader.read(sidecar)).crsValues

        try SidecarWriter.clearLightTableEdits(sidecar: sidecar, expected: PathStamp.of(sidecar), now: now)

        let after = try String(contentsOf: sidecar, encoding: .utf8)
        XCTAssertEqual(after, packet(marker: digest, edited: edited, settings: "", strokes: "", denoise: ""),
                       "only LightTable's three properties are gone; every other byte is as it was")
        let read = try XCTUnwrap(SidecarReader.read(sidecar))
        XCTAssertNil(read.lcSettings)
        XCTAssertNil(read.ltNeural)
        XCTAssertNil(read.ltSuperDenoise)
        XCTAssertEqual(read.crsValues.sorted(), crsBefore.sorted())
        XCTAssertEqual(try String(contentsOf: SidecarWriter.backupURL(sidecar), encoding: .utf8), before, "the .bak is the sidecar as found")
    }

    func testStrokesAndDenoiseThisBuildCantWriteAreLeft() throws {
        let newer = #"<lt:neuralStrokes>{"v":9,"strokes":[]}</lt:neuralStrokes>"#
        try Data(packet(marker: "x", edited: "y", settings: settings, strokes: newer, denoise: denoise).utf8).write(to: sidecar)
        try SidecarWriter.clearLightTableEdits(sidecar: sidecar, expected: PathStamp.of(sidecar), neural: false, superDenoise: false, now: now)
        let read = try XCTUnwrap(SidecarReader.read(sidecar))
        XCTAssertNil(read.lcSettings)
        XCTAssertEqual(read.ltNeural, #"{"v":9,"strokes":[]}"#)
        XCTAssertEqual(read.ltSuperDenoise, #"{"amount":40,"on":true}"#)
    }

    func testAChangedSidecarIsNeverCleared() throws {
        try Data(packet(marker: "x", edited: "y", settings: settings, strokes: strokes, denoise: denoise).utf8).write(to: sidecar)
        let seen = PathStamp.of(sidecar)
        try Data(packet(marker: "x", edited: "z", settings: settings, strokes: strokes, denoise: denoise).utf8).write(to: sidecar)
        let theirs = try Data(contentsOf: sidecar)
        XCTAssertThrowsError(try SidecarWriter.clearLightTableEdits(sidecar: sidecar, expected: seen, now: now)) {
            XCTAssertEqual($0 as? SidecarWriter.Refusal, .changed)
        }
        XCTAssertEqual(try Data(contentsOf: sidecar), theirs)
    }
}
