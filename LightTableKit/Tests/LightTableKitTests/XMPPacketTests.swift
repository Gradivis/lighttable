//
//  XMPPacketTests.swift
//  LightTableKitTests
//
//  Kit seam S2: the iOS-safe sidecar writer. Every byte outside the property set stays as it was; what is set reads back
//  through SidecarReader exactly; the writer's guards refuse as they did with XMLDocument.
//

import Foundation
import XCTest
@testable import LightTableKit

final class XMPPacketTests: XCTestCase {
    /// As Lightroom writes one: properties as attributes, a curve as elements, a comment and an entity.
    static let lightroom = """
        <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 7.0-c000 1.000000, 0000/00/00-00:00:00        ">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <!-- kept as it is -->
          <rdf:Description rdf:about=""
            xmlns:xmp="http://ns.adobe.com/xap/1.0/"
            xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
            xmlns:dc="http://purl.org/dc/elements/1.1/"
           xmp:Rating="3"
           crs:Exposure2012="+0.50"
           crs:Description="Tom &amp; Jerry">
           <crs:ToneCurvePV2012>
            <rdf:Seq>
             <rdf:li>0, 0</rdf:li>
             <rdf:li>255, 255</rdf:li>
            </rdf:Seq>
           </crs:ToneCurvePV2012>
           <dc:title><rdf:Alt><rdf:li xml:lang="x-default">&lt;b&gt;x&lt;/b&gt; &#8364;</rdf:li></rdf:Alt></dc:title>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """

    private func packet(_ text: String) throws -> XMPPacket { try XCTUnwrap(XMPPacket(Data(text.utf8))) }

    private func text(_ packet: XMPPacket) -> String { String(decoding: packet.data, as: UTF8.self) }

    func testARatingAttributeIsRewrittenInPlaceAndNothingElseMoves() throws {
        let doc = try packet(Self.lightroom)
        XCTAssertTrue(doc.isXMP)
        SidecarWriter.setRating(5, in: doc)
        XCTAssertEqual(text(doc), Self.lightroom.replacingOccurrences(of: #"xmp:Rating="3""#, with: #"xmp:Rating="5""#))
    }

    func testANewPropertyIsAddedToTheFirstDescriptionWithItsNamespace() throws {
        let doc = try packet(Self.lightroom)
        SidecarWriter.setSettings(#"{"a":"<1 & 2>"}"#, in: doc)
        let out = text(doc)
        XCTAssertTrue(out.contains(#"xmlns:lc="http://ns.lightcraft.app/lc/1.0/""#), out)
        XCTAssertTrue(out.contains(#"<lc:settings>{"a":"&lt;1 &amp; 2&gt;"}</lc:settings>"#), out)
        XCTAssertEqual(SidecarReader.read(doc.data)?.lcSettings, #"{"a":"<1 & 2>"}"#)
        let reader = try XCTUnwrap(SidecarReader.read(doc.data))
        XCTAssertEqual(reader.crsDigest, SidecarReader.read(Data(Self.lightroom.utf8))?.crsDigest, "Adobe's adjustments untouched")
        XCTAssertTrue(out.contains("<!-- kept as it is -->") && out.contains("&lt;b&gt;x&lt;/b&gt; &#8364;") && out.contains("Tom &amp; Jerry"))
    }

    func testAnElementPropertyIsReplacedAndAnEmptyOneFilled() throws {
        let element = try packet(Self.lightroom.replacingOccurrences(of: "<crs:ToneCurvePV2012>", with: "<lc:settings xmlns:lc=\"\(SidecarReader.lc)\">old</lc:settings><crs:ToneCurvePV2012>"))
        SidecarWriter.setSettings("new", in: element)
        XCTAssertEqual(SidecarReader.read(element.data)?.lcSettings, "new")
        XCTAssertFalse(text(element).contains("old"))

        let empty = try packet(Self.lightroom.replacingOccurrences(of: "<crs:ToneCurvePV2012>", with: "<lc:settings xmlns:lc=\"\(SidecarReader.lc)\" />\n<crs:ToneCurvePV2012>"))
        SidecarWriter.setSettings("filled", in: empty)
        XCTAssertTrue(text(empty).contains(#"<lc:settings xmlns:lc="\#(SidecarReader.lc)">filled</lc:settings>"#), text(empty))
    }

    func testAPrefixBoundToAnotherNamespaceIsNotReused() throws {
        let doc = try packet(Self.lightroom.replacingOccurrences(of: #"xmlns:dc="#, with: #"xmlns:lc="urn:other" xmlns:dc="#))
        SidecarWriter.setSettings("{}", in: doc)
        XCTAssertTrue(text(doc).contains(#"xmlns:lcx="\#(SidecarReader.lc)""#))
        XCTAssertTrue(text(doc).contains("<lcx:settings>{}</lcx:settings>"))
        XCTAssertEqual(SidecarReader.read(doc.data)?.lcSettings, "{}")
    }

    func testAnEmptyDescriptionOpensForItsFirstChild() throws {
        let doc = try packet(SidecarWriter.emptyPacket)
        SidecarWriter.setSettings("{}", in: doc)
        SidecarWriter.setNeural(nil, in: doc)
        XCTAssertEqual(SidecarReader.read(doc.data)?.lcSettings, "{}")
        XCTAssertEqual(SidecarReader.read(doc.data)?.ltNeural, NeuralStrokesFile.encode([]))
        XCTAssertTrue(text(doc).hasSuffix("</rdf:Description></rdf:RDF></x:xmpmeta>"), text(doc))
    }

    func testAttributeValuesEscapeTheirOwnQuote() throws {
        let doc = try packet("<x:xmpmeta xmlns:x='adobe:ns:meta/'><rdf:RDF xmlns:rdf='\(SidecarWriter.rdf)'><rdf:Description xmlns:lt='\(SidecarReader.lt)' lt:editor='a'/></rdf:RDF></x:xmpmeta>")
        doc.set("it's \"x\"\nz", SidecarReader.lt, prefix: "lt", local: "editor")
        XCTAssertTrue(text(doc).contains("lt:editor='it&apos;s \"x\"&#10;z'"), text(doc))
        XCTAssertEqual(SidecarReader.read(doc.data)?.lt["editor"], "it's \"x\"\nz")
    }

    func testOnlyXMPPacketsAreXMPAndBrokenXMLIsRefused() throws {
        XCTAssertFalse(try packet("<a><b/></a>").isXMP)
        XCTAssertFalse(try packet("<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"/>").isXMP)
        XCTAssertNil(XMPPacket(Data("<a><b></a>".utf8)))
        XCTAssertNil(XMPPacket(Data("<a".utf8)))
        XCTAssertNil(XMPPacket(Data("".utf8)))
    }

    // MARK: SidecarWriter

    private func folder() throws -> URL {
        let url = FileManager.default.testTemporaryDirectory.appending(path: "XMPPacketTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testUpdateWritesTheEditAndTheMarkerKeepsABackupAndReturnsTheNewStamp() throws {
        let url = try folder().appending(path: "IMG_1.xmp")
        try Data(Self.lightroom.utf8).write(to: url)
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        let stamp = try SidecarWriter.update(sidecar: url, expected: PathStamp.of(url), now: when) { SidecarWriter.setSettings("{}", in: $0) }
        XCTAssertEqual(stamp, PathStamp.of(url))
        let reader = try XCTUnwrap(SidecarReader.read(url))
        XCTAssertEqual(reader.lcSettings, "{}")
        XCTAssertEqual(reader.lt["editor"], "lightcraft")
        XCTAssertEqual(reader.lt["edited"].flatMap(SidecarWriter.date), when)
        XCTAssertEqual(reader.lt["crs"], reader.crsDigest)
        XCTAssertEqual(try Data(contentsOf: SidecarWriter.backupURL(url)), Data(Self.lightroom.utf8))
        XCTAssertEqual(EditOwner.owner(url), .lightCraft)
        XCTAssertEqual(EditOwner.marker(url)?.written, when)
    }

    func testUpdateRefusesAsBefore() throws {
        let dir = try folder()
        let url = dir.appending(path: "IMG_2.xmp")
        func refusal(_ body: () throws -> Void) -> SidecarWriter.Refusal? {
            do { try body(); return nil } catch { return error as? SidecarWriter.Refusal }
        }
        XCTAssertEqual(refusal { try SidecarWriter.update(sidecar: url, expected: nil) { _ in } }, .missing)
        try Data(Self.lightroom.utf8).write(to: url)
        XCTAssertEqual(refusal { try SidecarWriter.update(sidecar: url, expected: nil) { _ in } }, .expectedStampRequired)
        var stale = try XCTUnwrap(PathStamp.of(url))
        stale.size += 1
        XCTAssertEqual(refusal { try SidecarWriter.update(sidecar: url, expected: stale) { _ in } }, .changed)
        XCTAssertEqual(refusal { try SidecarWriter.update(sidecar: url, expected: PathStamp.of(url), serialize: { _ in Data("<x/>".utf8) }) { _ in } },
                       .reserialiseChanged)
        XCTAssertEqual(refusal { try SidecarWriter.update(sidecar: url, expected: PathStamp.of(url), beforeReplace: { try? Data("<a/>".utf8).write(to: url) }) { _ in } },
                       .changed)
        try Data("<a><b/></a>".utf8).write(to: url)
        XCTAssertEqual(refusal { try SidecarWriter.update(sidecar: url, expected: PathStamp.of(url)) { _ in } }, .notXMP)
        try Data("<a><b></a>".utf8).write(to: url)
        XCTAssertEqual(refusal { try SidecarWriter.update(sidecar: url, expected: PathStamp.of(url)) { _ in } }, .unreadable)
    }

    func testCreateMakesAFirstSidecarAndNeverReplacesOne() throws {
        let dir = try folder()
        let url = dir.appending(path: "IMG_3.xmp")
        try SidecarWriter.create(sidecar: url) { SidecarWriter.setSettings(#"{"v":1}"#, in: $0) }
        XCTAssertEqual(SidecarReader.read(url)?.lcSettings, #"{"v":1}"#)
        XCTAssertEqual(SidecarReader.read(url)?.lt["editor"], "lightcraft")
        XCTAssertThrowsError(try SidecarWriter.create(sidecar: dir.appending(path: "IMG_3.XMP")) { SidecarWriter.setSettings("{}", in: $0) }) {
            XCTAssertEqual($0 as? SidecarWriter.Refusal, .exists)
        }
        XCTAssertThrowsError(try SidecarWriter.create(sidecar: dir.appending(path: "none/IMG_4.xmp")) { _ in }) {
            XCTAssertEqual($0 as? SidecarWriter.Refusal, .folderMissing)
        }
    }
}
