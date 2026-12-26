//
//  SidecarSeamTests.swift
//  LightTableTests
//
//  Alpha 70: SidecarWriter is the only writer of XMP sidecars: compare-and-swap on the
//  sidecar's stamp, atomic replace, unknown XML kept, never an unreadable file, one `.bak` copy; EditOwner reads the
//  edit-owner marker it leaves. Fake sidecars only, each test in its own unique temporary folder; nothing is deleted.
//

import LightTableKit
import XCTest

final class SidecarSeamTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableSidecarSeamTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private static func sidecar(_ body: String) -> String {
        """
        <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/"
            xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" xmlns:foo="urn:example:foo" foo:attr="kept">
        \(body)
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """
    }

    private static let tagged = sidecar("""
           <xmp:Rating>3</xmp:Rating>
           <xmp:Label>Red</xmp:Label>
           <dc:title><rdf:Alt><rdf:li xml:lang="x-default">Night market</rdf:li></rdf:Alt></dc:title>
           <dc:subject><rdf:Bag><rdf:li>market</rdf:li><rdf:li>night</rdf:li></rdf:Bag></dc:subject>
           <foo:Thing>unknown, kept</foo:Thing>
        """)

    private static let lightroom = sidecar("""
           <crs:ProcessVersion>15.4</crs:ProcessVersion>
           <crs:Exposure2012>+0.50</crs:Exposure2012>
        """)

    private func write(_ text: String, _ name: String = "IMG_0001.xmp") throws -> URL {
        let url = folder.appending(path: name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func text(_ url: URL) throws -> String { String(decoding: try Data(contentsOf: url), as: UTF8.self) }

    private func refusal(_ body: () throws -> Void) -> SidecarWriter.Refusal? {
        do { try body(); return nil } catch { return error as? SidecarWriter.Refusal }
    }

    private static let settings = #"{"version":1,"process":8,"light":{"exposure":0.7}}"#

    // MARK: Compare-and-swap

    func testASidecarChangedBetweenReadAndWriteIsRefusedAndLeftAsTheOtherAppWroteIt() throws {
        let url = try write(Self.tagged)
        let intruder = Self.lightroom + "\n<!-- Lightroom saved meanwhile -->"
        XCTAssertEqual(refusal {
            _ = try SidecarWriter.update(sidecar: url, expected: Cleanup.stamp(url)) { doc in
                try Data(intruder.utf8).write(to: url)
                SidecarWriter.setSettings(Self.settings, in: doc)
            }
        }, .changed)
        XCTAssertEqual(try text(url), intruder)
    }

    func testAnExpectedStampThatNoLongerMatchesIsRefused() throws {
        let url = try write(Self.tagged)
        let seen = try XCTUnwrap(Cleanup.stamp(url))
        try Data((Self.tagged + "\n").utf8).write(to: url)
        let now = try text(url)
        XCTAssertEqual(refusal { _ = try SidecarWriter.update(sidecar: url, expected: seen) { SidecarWriter.setSettings(Self.settings, in: $0) } }, .changed)
        XCTAssertEqual(try text(url), now)
        XCTAssertNoThrow(try SidecarWriter.update(sidecar: url, expected: Cleanup.stamp(url)) { SidecarWriter.setSettings(Self.settings, in: $0) })
    }

    func testAnUnreadableOrUnparsableSidecarIsNeverWritten() throws {
        XCTAssertEqual(refusal { _ = try SidecarWriter.update(sidecar: folder.appending(path: "none.xmp"), expected: nil) { _ in } }, .missing)
        let broken = try write("<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF>", "IMG_0002.xmp")
        XCTAssertNil(SidecarReader.read(broken), "the shared definition of unreadable")
        XCTAssertEqual(refusal { _ = try SidecarWriter.update(sidecar: broken, expected: Cleanup.stamp(broken)) { SidecarWriter.setSettings(Self.settings, in: $0) } }, .unreadable)
        XCTAssertEqual(try text(broken), "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF>")
        XCTAssertEqual(LightCraft.editApp(broken), .lightCraft, "editApp keeps sending an unreadable sidecar to LightCraft's export, which refuses it")
        let dir = folder.appending(path: "IMG_0003.xmp", directoryHint: .isDirectory)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        XCTAssertEqual(refusal { _ = try SidecarWriter.update(sidecar: dir, expected: nil) { _ in } }, .notAFile)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path).sorted(), ["IMG_0002.xmp", "IMG_0003.xmp"], "no .bak, no temporary file")
    }

    // MARK: What is kept

    func testUnknownXMLAndRatingLabelTitleAndKeywordsAreKept() throws {
        let url = try write(Self.tagged)
        try SidecarWriter.update(sidecar: url, expected: Cleanup.stamp(url)) { SidecarWriter.setSettings(Self.settings, in: $0) }
        let after = try text(url)
        for kept in ["<foo:Thing>unknown, kept</foo:Thing>", "foo:attr=\"kept\"", "<xmp:Rating>3</xmp:Rating>", "<xmp:Label>Red</xmp:Label>",
                     "Night market", "<rdf:li>market</rdf:li>", "<rdf:li>night</rdf:li>", "xpacket end"] {
            XCTAssertTrue(after.contains(kept), "\(kept) kept in:\n\(after)")
        }
        XCTAssertEqual(SidecarReader.read(url)?.lcSettings, Self.settings)

        try SidecarWriter.update(sidecar: url, expected: Cleanup.stamp(url)) { SidecarWriter.setRating(5, in: $0) }
        let rated = try text(url)
        XCTAssertTrue(rated.contains("<xmp:Rating>5</xmp:Rating>"))
        XCTAssertFalse(rated.contains("<xmp:Rating>3</xmp:Rating>"))
        for kept in ["<xmp:Label>Red</xmp:Label>", "Night market", "<rdf:li>night</rdf:li>", "<foo:Thing>unknown, kept</foo:Thing>"] {
            XCTAssertTrue(rated.contains(kept), kept)
        }
        XCTAssertEqual(SidecarReader.read(url)?.lcSettings, Self.settings, "a rating leaves the settings")
    }

    func testEscapedMarkupBesideACharacterReferenceStaysTextOrIsRefused() throws {
        let original = Self.sidecar("""
               <crs:Exposure2012>+0.50</crs:Exposure2012>
               <dc:description><rdf:Alt><rdf:li xml:lang="x-default">&lt;b&gt;x&lt;/b&gt; &#8364; &amp; caf&#xE9;</rdf:li></rdf:Alt></dc:description>
            """)
        let url = try write(original)
        let elementsBefore = try XMLDocument(contentsOf: url).nodes(forXPath: "//*").count
        if let refused = refusal({ _ = try SidecarWriter.update(sidecar: url, expected: Cleanup.stamp(url)) { SidecarWriter.setSettings(Self.settings, in: $0) } }) {
            XCTAssertEqual(refused, .reserialiseChanged)
            XCTAssertEqual(try text(url), original, "left byte-identical")
            XCTAssertFalse(fm.fileExists(atPath: SidecarWriter.backupURL(url).path), "no .bak")
            return
        }
        let after = try XMLDocument(contentsOf: url)
        let written = try text(url)
        XCTAssertTrue(try after.nodes(forXPath: "//*[local-name()='b']").isEmpty, "text never becomes elements:\n\(written)")
        XCTAssertEqual(try after.nodes(forXPath: "//*[local-name()='description']").first?.stringValue, "<b>x</b> € & café")
        // lc:settings plus the three lt: marker elements are the only new ones.
        XCTAssertEqual(try after.nodes(forXPath: "//*").count, elementsBefore + 4)
    }

    func testAnOrdinaryAdobeSidecarStillUpdates() throws {
        let url = try write("""
            <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
            <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 7.0-c000">
             <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
              <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/"
                xmlns:xmpMM="http://ns.adobe.com/xap/1.0/mm/" xmlns:stEvt="http://ns.adobe.com/xap/1.0/sType/ResourceEvent#"
                xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" crs:Version="15.4" crs:Exposure2012="+0.35" crs:Contrast2012="-12"
                xmp:Rating="4">
               <dc:subject><rdf:Seq><rdf:li>Lisboa</rdf:li><rdf:li>Ærø café</rdf:li><rdf:li>夜市</rdf:li></rdf:Seq></dc:subject>
               <xmpMM:History><rdf:Seq><rdf:li stEvt:action="saved" stEvt:softwareAgent="Adobe Photoshop Lightroom Classic 13.0"/></rdf:Seq></xmpMM:History>
              </rdf:Description>
             </rdf:RDF>
            </x:xmpmeta>
            <?xpacket end="w"?>
            """)
        try SidecarWriter.update(sidecar: url, expected: Cleanup.stamp(url)) { SidecarWriter.setSettings(Self.settings, in: $0) }
        let after = try text(url)
        for kept in ["crs:Exposure2012=\"+0.35\"", "crs:Contrast2012=\"-12\"", "<rdf:li>Ærø café</rdf:li>", "<rdf:li>夜市</rdf:li>",
                     "stEvt:softwareAgent=\"Adobe Photoshop Lightroom Classic 13.0\"", "xpacket end"] {
            XCTAssertTrue(after.contains(kept), "\(kept) kept in:\n\(after)")
        }
        XCTAssertEqual(SidecarReader.read(url)?.lcSettings, Self.settings)
    }

    func testSettingsAreAddedToLightCraftsOwnSidecarAndReplacedNotDuplicated() throws {
        let url = try write(LightCraftSidecarFixture.edited)
        try SidecarWriter.update(sidecar: url, expected: Cleanup.stamp(url)) { SidecarWriter.setSettings(Self.settings, in: $0) }
        try SidecarWriter.update(sidecar: url, expected: Cleanup.stamp(url)) { SidecarWriter.setSettings(Self.settings, in: $0) }
        XCTAssertEqual(try text(url).components(separatedBy: "settings>").count - 1, 2, "one lc:settings element")
        XCTAssertEqual(SidecarReader.read(url)?.lcSettings, Self.settings)
        XCTAssertTrue(LightCraft.writtenByLightCraft(url), "still LightCraft's own: the marker adds no crs:")
        let fresh = try write(Self.tagged, "IMG_0004.xmp")
        try SidecarWriter.update(sidecar: fresh, expected: Cleanup.stamp(fresh)) { SidecarWriter.setSettings(Self.settings, in: $0) }
        XCTAssertEqual(SidecarReader.read(fresh)?.lcSettings, Self.settings, "added where there was none, with its namespace")
    }

    // MARK: .bak and atomic

    func testTheBakIsACopyMadeOnceAndNeverOverwritten() throws {
        let url = try write(Self.tagged)
        try SidecarWriter.update(sidecar: url, expected: Cleanup.stamp(url)) { SidecarWriter.setRating(4, in: $0) }
        let bak = SidecarWriter.backupURL(url)
        XCTAssertEqual(bak.lastPathComponent, "IMG_0001.xmp.bak")
        XCTAssertEqual(try text(bak), Self.tagged, "the sidecar as it was before LightTable first wrote it")
        try SidecarWriter.update(sidecar: url, expected: Cleanup.stamp(url)) { SidecarWriter.setRating(1, in: $0) }
        XCTAssertEqual(try text(bak), Self.tagged, "not overwritten by the second write")
        XCTAssertTrue(try text(url).contains("<xmp:Rating>1</xmp:Rating>"), "the sidecar itself is still there, written")
    }

    func testTheWriteIsAtomicAndLeavesNothingBeside() throws {
        let url = try write(Self.tagged)
        let before = try XCTUnwrap(Cleanup.stamp(url))
        let stamp = try SidecarWriter.update(sidecar: url, expected: before) { SidecarWriter.setSettings(Self.settings, in: $0) }
        XCTAssertEqual(stamp, Cleanup.stamp(url), "the stamp returned is the file's now, for the next compare-and-swap")
        XCTAssertNotEqual(stamp.inode, before.inode, "replaced whole, not written in place")
        XCTAssertNotNil(SidecarReader.read(url))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path).sorted(), ["IMG_0001.xmp", "IMG_0001.xmp.bak"])
    }

    // MARK: Edit owner

    func testTheMarkerNamesTheOwnerUntilAnotherAppChangesTheEdits() throws {
        let url = try write(Self.lightroom)
        XCTAssertEqual(EditOwner.owner(url), .lightroom, "no marker: editApp")
        let when = Date(timeIntervalSince1970: 1_790_000_000)
        try SidecarWriter.update(sidecar: url, expected: Cleanup.stamp(url), now: when) { SidecarWriter.setSettings(Self.settings, in: $0) }
        XCTAssertEqual(EditOwner.marker(url)?.app, .lightCraft)
        XCTAssertEqual(EditOwner.marker(url)?.written, when)
        XCTAssertEqual(EditOwner.owner(url), .lightCraft)
        XCTAssertTrue(try text(url).contains("<crs:Exposure2012>+0.50</crs:Exposure2012>"), "stale crs: values are left in place")

        try SidecarWriter.update(sidecar: url, expected: Cleanup.stamp(url), owner: .lightroom) { _ in }
        XCTAssertEqual(EditOwner.owner(url), .lightroom, "the marker names whoever the seam wrote for")
        try SidecarWriter.update(sidecar: url, expected: Cleanup.stamp(url)) { _ in }
        XCTAssertEqual(EditOwner.owner(url), .lightCraft)

        // Lightroom edits afterwards and keeps LightTable's marker, as it keeps unknown XMP: its crs: change wins.
        try Data(try text(url).replacingOccurrences(of: "+0.50", with: "+1.25").utf8).write(to: url)
        XCTAssertEqual(EditOwner.owner(url), .lightroom)
        XCTAssertEqual(EditOwner.owner(nil), .none)
    }

    // MARK: Fix round A

    private static func curve(_ point: String, gap: String = "", attributes: String = #"a="1" b="2""#) -> String {
        sidecar("""
           <crs:Exposure2012>+0.50</crs:Exposure2012>
           <crs:ToneCurvePV2012>\(gap)<rdf:Seq \(attributes)>\(gap)<rdf:li>0, 0</rdf:li>\(gap)<rdf:li>\(point)</rdf:li>\(gap)</rdf:Seq>\(gap)</crs:ToneCurvePV2012>
        """)
    }

    func testACurvePointInsideAnRdfSeqChangesTheDigestAndTheOwner() throws {
        let a = try XCTUnwrap(SidecarReader.read(Data(Self.curve("128, 140").utf8)))
        let b = try XCTUnwrap(SidecarReader.read(Data(Self.curve("128, 150").utf8)))
        XCTAssertNotEqual(a.crsDigest, b.crsDigest, "a point curve edit is an adjustment")
        let respaced = try XCTUnwrap(SidecarReader.read(Data(Self.curve("128, 140", gap: "\n      ", attributes: #"b="2"  a="1""#).utf8)))
        XCTAssertEqual(a.crsDigest, respaced.crsDigest, "whitespace between elements and attribute order change nothing")

        let url = try write(Self.curve("128, 140"))
        try SidecarWriter.update(sidecar: url, expected: Cleanup.stamp(url)) { SidecarWriter.setSettings(Self.settings, in: $0) }
        XCTAssertEqual(EditOwner.owner(url), .lightCraft)
        try Data(try text(url).replacingOccurrences(of: "128, 140", with: "128, 150").utf8).write(to: url)
        XCTAssertEqual(EditOwner.owner(url), .lightroom, "Lightroom moved a curve point over LightTable's marker")
    }

    func testANilExpectedStampIsRefusedForASidecarThatExists() throws {
        let url = try write(Self.tagged)
        XCTAssertEqual(refusal { _ = try SidecarWriter.update(sidecar: url, expected: nil) { SidecarWriter.setRating(5, in: $0) } }, .expectedStampRequired)
        XCTAssertEqual(try text(url), Self.tagged)
        XCTAssertFalse(fm.fileExists(atPath: SidecarWriter.backupURL(url).path), "no .bak")
        XCTAssertEqual(refusal { _ = try SidecarWriter.update(sidecar: folder.appending(path: "none.xmp"), expected: nil) { _ in } }, .missing,
                       "no file: nil is allowed, the missing file is the only answer")
    }

    func testValidXMLThatIsNotAnXMPPacketIsRefusedBeforeAnyWrite() throws {
        let cases = [("page.xmp", "<html><body><p>not a sidecar</p></body></html>\n"),
                     ("bare.xmp", "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\"/></x:xmpmeta>\n")]
        for (name, body) in cases {
            let url = try write(body, name)
            XCTAssertNotNil(SidecarReader.read(url), "valid XML: \(name)")
            XCTAssertEqual(refusal { _ = try SidecarWriter.update(sidecar: url, expected: Cleanup.stamp(url)) { SidecarWriter.setRating(5, in: $0) } }, .notXMP, name)
            XCTAssertEqual(try text(url), body, name)
            XCTAssertFalse(fm.fileExists(atPath: SidecarWriter.backupURL(url).path), "no .bak: \(name)")
        }
        let url = try write(Self.tagged, "IMG_0005.xmp")
        // Kit seam S2: XMPPacket only sets properties, so an edit can no longer empty the packet; one that fails part way
        // (here: throws after its set) still writes nothing.
        XCTAssertEqual(refusal {
            _ = try SidecarWriter.update(sidecar: url, expected: Cleanup.stamp(url)) { doc in
                SidecarWriter.setRating(5, in: doc)
                throw SidecarWriter.Refusal.notXMP
            }
        }, .notXMP, "an edit that fails after its change")
        XCTAssertEqual(try text(url), Self.tagged)
        XCTAssertFalse(fm.fileExists(atPath: SidecarWriter.backupURL(url).path))
    }

    // MARK: Alpha 70 fixes

    func testAReserialiseThatOnlyChangesAnAttributeIsRefusedAndNothingIsWritten() throws {
        let url = try write(Self.tagged)
        let changer: (XMPPacket) -> Data = { doc in
            Data(String(decoding: SidecarWriter.serialized(doc), as: UTF8.self)
                .replacingOccurrences(of: "foo:attr=\"kept\"", with: "foo:attr=\"changed\"").utf8)
        }
        XCTAssertEqual(refusal { _ = try SidecarWriter.update(sidecar: url, expected: Cleanup.stamp(url), serialize: changer) { SidecarWriter.setRating(5, in: $0) } },
                       .reserialiseChanged)
        XCTAssertEqual(try text(url), Self.tagged)
        XCTAssertFalse(fm.fileExists(atPath: SidecarWriter.backupURL(url).path))
    }

    func testAWriteThatLandsInTheGapBeforeTheReplaceIsPutBackAndRefused() throws {
        let url = try write(Self.tagged)
        let foreign = Self.lightroom + "\n<!-- written in the gap -->"
        XCTAssertEqual(refusal {
            _ = try SidecarWriter.update(sidecar: url, expected: Cleanup.stamp(url), beforeReplace: { try? Data(foreign.utf8).write(to: url) }) {
                SidecarWriter.setRating(5, in: $0)
            }
        }, .changed)
        XCTAssertEqual(try text(url), foreign)
        let hidden = try fm.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".") && $0 != ".DS_Store" }
        XCTAssertEqual(hidden, [], "no hidden file left beside the sidecar")
    }

    // MARK: The only writer

    func testNoSourceButSidecarWriterWritesAnXMP() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "LightTable")
        let writes = try NSRegularExpression(pattern: #"(\.write\(|replaceItemAt|moveItem|copyItem|createFile|autoWrite|saveMetadata|FileHandle\(forWriting)"#)
        let walk = try XCTUnwrap(fm.enumerator(at: sources, includingPropertiesForKeys: nil))
        var found: [String] = []
        var scanned = 0
        for case let url as URL in walk where url.pathExtension == "swift" && url.lastPathComponent != "SidecarWriter.swift" {
            scanned += 1
            for (n, line) in try text(url).components(separatedBy: "\n").enumerated() {
                let code = line.trimmingCharacters(in: .whitespaces)
                guard !code.hasPrefix("//"), !code.hasPrefix("///") else { continue }
                let range = NSRange(code.startIndex..., in: code)
                if code.contains("saveMetadataToFile")
                    || (code.lowercased().contains("xmp") && writes.firstMatch(in: code, range: range) != nil) {
                    found.append("\(url.lastPathComponent):\(n + 1): \(code)")
                }
            }
        }
        XCTAssertGreaterThan(scanned, 50)
        // The one documented exemption (BLOCKING for the slice that embeds the engine): LightCraft's
        // own autoWrite, set through lightcraft-cli, writes <stem>.xmp outside this seam.
        let exempt = found.filter { $0.hasPrefix("LightCraft.swift:") && $0.contains("\"autoWrite=true\"") }
        XCTAssertEqual(exempt.count, 1, found.joined(separator: "\n"))
        XCTAssertEqual(found.count, exempt.count, "an XMP written outside SidecarWriter:\n" + found.joined(separator: "\n"))
    }

    /// The same rule across LightTableKit, which the app links: nothing in the Kit writes an XMP either.
    func testNoKitSourceWritesAnXMP() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "LightTableKit/Sources")
        let writes = try NSRegularExpression(pattern: #"(\.write\(|replaceItemAt|moveItem|copyItem|createFile|autoWrite|saveMetadata|FileHandle\(forWriting)"#)
        let walk = try XCTUnwrap(fm.enumerator(at: sources, includingPropertiesForKeys: nil))
        var found: [String] = []
        var scanned = 0
        for case let url as URL in walk where url.pathExtension == "swift" {
            scanned += 1
            for (n, line) in try text(url).components(separatedBy: "\n").enumerated() {
                let code = line.trimmingCharacters(in: .whitespaces)
                guard !code.hasPrefix("//") else { continue }
                let range = NSRange(code.startIndex..., in: code)
                if code.contains("saveMetadataToFile") || (code.lowercased().contains("xmp") && writes.firstMatch(in: code, range: range) != nil) {
                    found.append("\(url.lastPathComponent):\(n + 1): \(code)")
                }
            }
        }
        XCTAssertGreaterThan(scanned, 5, "the Kit's sources were found")
        XCTAssertEqual(found, [], "an XMP written by the Kit:\n" + found.joined(separator: "\n"))
    }
}
