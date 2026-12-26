//
//  SidecarWriterParityTests.swift
//  LightTableTests
//
//  Kit seam S2: LightTableKit's SidecarWriter (XMPPacket, iOS-safe) against the Mac writer it replaced (kept here as
//  LegacySidecarWriter, XMLDocument). Same sidecars in, the same XMP out: every element, attribute and text node, by
//  resolved namespace, in document order. Where the legacy writer's bytes differ it is libxml2's re-serialisation.
//

import Foundation
import LightTableKit
import XCTest

final class SidecarWriterParityTests: XCTestCase {
    private static let crs = SidecarReader.crs

    /// The shapes of sidecar the writer meets: Lightroom's attribute style, element style, LightTable's own, a first
    /// sidecar's empty packet, a foreign prefix on lc, and comments, entities and PIs.
    static let fixtures: [String: String] = [
        "lightroom": """
            <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
            <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 7.0-c000">
             <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
              <rdf:Description rdf:about=""
                xmlns:xmp="http://ns.adobe.com/xap/1.0/"
                xmlns:crs="\(crs)"
               xmp:Rating="2"
               crs:Exposure2012="+0.50"
               crs:HasCrop="False">
               <crs:ToneCurvePV2012>
                <rdf:Seq>
                 <rdf:li>0, 0</rdf:li>
                 <rdf:li>255, 255</rdf:li>
                </rdf:Seq>
               </crs:ToneCurvePV2012>
              </rdf:Description>
             </rdf:RDF>
            </x:xmpmeta>
            <?xpacket end="w"?>
            """,
        "elements": """
            <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:crs="\(crs)">
            <xmp:Rating>4</xmp:Rating>
            <crs:Temperature>5200</crs:Temperature>
            <!-- a note -->
            <crs:Description>Tom &amp; Jerry &#8364; &lt;b&gt;</crs:Description>
            </rdf:Description>
            <rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:format>image/x-canon-cr3</dc:format></rdf:Description>
            </rdf:RDF></x:xmpmeta>
            """,
        "lighttable": """
            <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" \
            xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:lc="\(SidecarReader.lc)" xmlns:lt="\(SidecarReader.lt)"><lc:settings>{"old":true}</lc:settings>\
            <lt:editor>lightcraft</lt:editor><lt:edited>2026-01-01T00:00:00Z</lt:edited><lt:crs>abc</lt:crs><lt:neuralStrokes/></rdf:Description></rdf:RDF></x:xmpmeta>
            """,
        "rdfRoot": """
            <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:lc="urn:someone-else" lc:settings="theirs"/></rdf:RDF>
            """,
    ]

    private static let edits: [(String, (XMPPacket) -> Void, (XMLDocument) -> Void)] = [
        ("settings", { SidecarWriter.setSettings(#"{"a":"<1 & \"2\">"}"#, in: $0) }, { LegacySidecarWriter.setSettings(#"{"a":"<1 & \"2\">"}"#, in: $0) }),
        ("neural", { SidecarWriter.setNeural(#"{"v":1,"strokes":[]}"#, in: $0); SidecarWriter.setSettings("{}", in: $0) },
         { LegacySidecarWriter.setNeural(#"{"v":1,"strokes":[]}"#, in: $0); LegacySidecarWriter.setSettings("{}", in: $0) }),
        ("rating", { SidecarWriter.setRating(5, in: $0) }, { LegacySidecarWriter.setRating(5, in: $0) }),
    ]

    private func folder() throws -> URL {
        let url = FileManager.default.testTemporaryDirectory.appending(path: "SidecarWriterParity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// Every element (namespace URI + local name), its attributes (resolved, sorted, namespace declarations left out) and
    /// its text, in document order.
    private func canonical(_ data: Data) throws -> [String] {
        let doc = try XMLDocument(data: data, options: [.nodePreserveWhitespace])
        func walk(_ node: XMLNode) -> [String] {
            switch node.kind {
            case .element:
                let element = node as! XMLElement
                let name = "<{\(element.uri ?? "")}\(element.localName ?? "")"
                let attributes = (element.attributes ?? []).map { "@{\($0.uri ?? "")}\($0.localName ?? "")=\($0.stringValue ?? "")" }.sorted()
                return [name] + attributes + (element.children ?? []).flatMap(walk) + [">"]
            case .text: return ["\"" + (node.stringValue ?? "")]
            default: return []
            }
        }
        return (doc.children ?? []).flatMap(walk)
    }

    func testTheKitWriterWritesWhatTheMacWriterWrote() throws {
        let dir = try folder()
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        var identical = 0
        for (name, text) in Self.fixtures.sorted(by: { $0.key < $1.key }) {
            for (edit, kit, legacy) in Self.edits {
                let a = dir.appending(path: "\(name)-\(edit)-kit.xmp"), b = dir.appending(path: "\(name)-\(edit)-mac.xmp")
                try Data(text.utf8).write(to: a)
                try Data(text.utf8).write(to: b)
                try SidecarWriter.update(sidecar: a, expected: PathStamp.of(a), now: when, edit: kit)
                try LegacySidecarWriter.update(sidecar: b, expected: Cleanup.stamp(b), now: when, edit: legacy)
                let (kitOut, macOut) = (try Data(contentsOf: a), try Data(contentsOf: b))
                XCTAssertEqual(try canonical(kitOut), try canonical(macOut), "\(name) / \(edit)")
                let (r1, r2) = (try XCTUnwrap(SidecarReader.read(kitOut)), try XCTUnwrap(SidecarReader.read(macOut)))
                XCTAssertEqual(r1.lcSettings, r2.lcSettings, "\(name) / \(edit)")
                XCTAssertEqual(r1.lt, r2.lt, "\(name) / \(edit)")
                XCTAssertEqual(r1.crsValues, r2.crsValues, "\(name) / \(edit)")
                XCTAssertEqual(EditOwner.owner(a), EditOwner.owner(b), "\(name) / \(edit)")
                if kitOut == macOut { identical += 1 }
            }
        }
        // Not asserted: libxml2 re-serialises (quotes, empty tags), the kit keeps the file's own bytes.
        print("SidecarWriterParity: \(identical) of \(Self.fixtures.count * Self.edits.count) byte-identical")
    }

    func testAFirstSidecarIsTheSameFromBoth() throws {
        let dir = try folder()
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        let (a, b) = (dir.appending(path: "first-kit.xmp"), dir.appending(path: "first-mac.xmp"))
        try SidecarWriter.create(sidecar: a, now: when) { SidecarWriter.setSettings(#"{"v":1}"#, in: $0); SidecarWriter.setNeural(nil, in: $0) }
        try LegacySidecarWriter.create(sidecar: b, now: when) { LegacySidecarWriter.setSettings(#"{"v":1}"#, in: $0); LegacySidecarWriter.setNeural(nil, in: $0) }
        XCTAssertEqual(try canonical(Data(contentsOf: a)), try canonical(Data(contentsOf: b)))
    }
}
