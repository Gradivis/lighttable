//
//  NeuralProofTests.swift
//  LightTableTests
//
//  Neural slice 3b, the two proofs 3a left open.
//  A: NeuralSettingsHash strips exactly the crop paths the REAL engine writes. The linked-in engine (as in
//     EditGeometryEngineTests) runs the app's own crop commands (`crop.set`, `crop.straighten`, `crop.aspect`) on a
//     made-up PNG, and its documents are compared and hashed.
//  B: a fresh `lt:neuralStrokes` written through SidecarWriter.update lands in the lt namespace, changes nothing else,
//     survives a later save, and reuses a root declaration rather than adding a second one.
//  Temporary folders only; nothing is deleted.
//

import CoreGraphics
import Foundation
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

// MARK: - A: the hash against the real engine

@MainActor
final class NeuralHashEngineProofTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!
    private var engine: EmbeddedRenderEngine!

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableNeural3bHash/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config", directoryHint: .isDirectory))
    }

    private func makePNG() throws -> URL {
        let width = 120, height = 80
        var pixels = (0..<(width * height)).map { UInt8(40 + ($0 % width)) }
        let context = try XCTUnwrap(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let url = folder.appending(path: "picture.png")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    private func hash(_ document: String) -> String {
        NeuralSettingsHash.hash(of: EditState(document: document, controls: EditSettings()), engineVersion: "0.21.1")
    }

    /// Every leaf of a JSON object as `a.b.c`, arrays and nulls being leaves.
    private func leaves(_ text: String) throws -> [String: NSObject] {
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        var out: [String: NSObject] = [:]
        func walk(_ value: Any, _ path: String) {
            if let dictionary = value as? [String: Any], !dictionary.isEmpty {
                for (key, child) in dictionary { walk(child, path.isEmpty ? key : "\(path).\(key)") }
            } else {
                out[path] = value as? NSObject ?? NSNull()
            }
        }
        walk(object, "")
        return out
    }

    /// The leaf paths whose value differs between two documents.
    private func changed(_ a: String, _ b: String) throws -> Set<String> {
        let x = try leaves(a), y = try leaves(b)
        return Set(x.keys).union(y.keys).filter { path in
            guard let one = x[path], let two = y[path] else { return true }
            return !one.isEqual(two)
        }
    }

    /// Crop rect, straighten angle and aspect lock, as the real engine writes them.
    private static let cropPaths: [String] = ["crop.geometry.rect", "crop.geometry.angle", "crop.aspect"]

    private func isCropPath(_ path: String) -> Bool {
        Self.cropPaths.contains { path == $0 || path.hasPrefix($0 + ".") }
    }

    func testTheHashIgnoresTheRealEnginesCropStraightenAndAspectButNotExposure() async throws {
        let url = try makePNG()
        let base = try await engine.settings(of: url, overrides: [:])
        func run(_ document: String, _ command: String, _ params: String) async throws -> String {
            try await engine.developed(of: url, overrides: [:], profile: nil, document: document, command: (command, params)).document
        }
        let cropped = try await run(base, "crop.set", #"{"rect":[0.1,0.2,0.8,0.9],"angle":0}"#)
        let straightened = try await run(cropped, "crop.straighten", #"{"angle":4.5}"#)
        let locked = try await run(straightened, "crop.aspect", #"{"aspect":"\#(CropShape.sixteenNine.param)"}"#)
        let exposed = try await engine.developed(of: url, overrides: ["light.exposure": 1], profile: nil, document: base, command: nil).document

        // The commands really changed the document, and only at the crop paths.
        let byCrop = try changed(base, cropped), byAngle = try changed(cropped, straightened), byAspect = try changed(straightened, locked)
        XCTAssertTrue(byCrop.contains { $0.hasPrefix("crop.geometry.rect") }, "crop.set moved the rect: \(byCrop.sorted())")
        XCTAssertTrue(byAngle.contains("crop.geometry.angle"), "crop.straighten turned it: \(byAngle.sorted())")
        XCTAssertTrue(byAspect.contains { $0.hasPrefix("crop.aspect") }, "crop.aspect locked it: \(byAspect.sorted())")
        for (name, paths) in [("crop.set", byCrop), ("crop.straighten", byAngle), ("crop.aspect", byAspect)] {
            XCTAssertEqual(paths.filter { !isCropPath($0) }.sorted(), [], "\(name) wrote outside the stripped crop paths")
        }
        let angle = try leaves(straightened)["crop.geometry.angle"] as? NSNumber
        XCTAssertEqual(abs(angle?.doubleValue ?? 0), 4.5, accuracy: 1e-9, "the straighten angle is stored at crop.geometry.angle")

        let start = hash(base)
        XCTAssertEqual(hash(cropped), start, "crop rect")
        XCTAssertEqual(hash(straightened), start, "straighten")
        XCTAssertEqual(hash(locked), start, "aspect lock")
        XCTAssertFalse(try changed(base, exposed).isEmpty, "the exposure is in the engine's document")
        XCTAssertNotEqual(hash(exposed), start, "exposure")
    }
}

/// The same proof without the engine, on the `lc:settings` LightCraft 0.21.1 itself wrote (LightCraftSidecarFixture),
/// changed only at the paths it stores the crop in.
final class NeuralHashFixtureProofTests: XCTestCase {
    private func hash(_ object: NSDictionary) throws -> String {
        let text = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        return NeuralSettingsHash.hash(of: EditState(document: text, controls: EditSettings()), engineVersion: "0.21.1")
    }

    private func settings() throws -> NSMutableDictionary {
        let text = try XCTUnwrap(SidecarReader.read(Data(LightCraftSidecarFixture.edited.utf8))?.lcSettings)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8), options: .mutableContainers) as? NSMutableDictionary)
    }

    func testTheEngineWrittenCropPathsAreTheOnesStripped() throws {
        let real = try settings()
        XCTAssertNotNil(real.value(forKeyPath: "crop.geometry.rect.x0") as? NSNumber, "rect corners at crop.geometry.rect.{x0,y0,x1,y1}")
        XCTAssertNotNil(real.value(forKeyPath: "crop.geometry.angle") as? NSNumber, "straighten at crop.geometry.angle")
        XCTAssertTrue(real.value(forKeyPath: "crop.aspect") is NSNull, "aspect lock at crop.aspect, null when free")
        XCTAssertNotNil(real.value(forKeyPath: "geometry.rotate"), "the perspective `geometry` section is separate and not stripped")
        let start = try hash(real)

        let moved = try settings()
        moved.setValue(["x0": 0.1, "y0": 0.2, "x1": 0.8, "y1": 0.9], forKeyPath: "crop.geometry.rect")
        moved.setValue(4.5, forKeyPath: "crop.geometry.angle")
        moved.setValue([16, 9], forKeyPath: "crop.aspect")
        XCTAssertEqual(try hash(moved), start, "crop, straighten and aspect")

        let exposed = try settings()
        exposed.setValue(1.0, forKeyPath: "light.exposure")
        XCTAssertNotEqual(try hash(exposed), start, "exposure")
        let perspective = try settings()
        perspective.setValue(2.0, forKeyPath: "geometry.rotate")
        XCTAssertNotEqual(try hash(perspective), start, "a transform rotate is a develop edit, not the crop")
    }
}

// MARK: - B: the lt namespace on a fresh element

final class NeuralSidecarNamespaceProofTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!
    private var sidecar: URL { folder.appending(path: "IMG_0001.xmp") }

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableNeural3bSidecar/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func stroke(_ id: String) -> NeuralStroke {
        NeuralStroke(id: id, points: [[0.1, 0.2], [0.3, 0.4]], size: 40, feather: 0.5, model: .init(id: "lama", version: "1", adapter: "coreml"),
                     basis: .init(w: 600, h: 400), rect: [10, 20, 100, 80], settingsHash: "abc", created: "2026-11-28T10:00:00Z")
    }

    private func update(_ edit: (XMPPacket) throws -> Void) throws {
        try SidecarWriter.update(sidecar: sidecar, expected: Cleanup.stamp(sidecar), edit: edit)
    }

    private func written() throws -> String { String(decoding: try Data(contentsOf: sidecar), as: UTF8.self) }

    private func elements(_ text: String) throws -> [XMLElement] {
        let doc = try XMLDocument(data: Data(text.utf8))
        var out: [XMLElement] = []
        func walk(_ node: XMLNode) {
            if let element = node as? XMLElement { out.append(element) }
            node.children?.forEach(walk)
        }
        doc.rootElement().map(walk)
        return out
    }

    /// Every property outside the lt namespace: namespace, local name, attributes (not declarations) and leaf text.
    private func others(_ text: String) throws -> [String] {
        try elements(text).filter { $0.uri != SidecarReader.lt }.map { element in
            let attributes = (element.attributes ?? []).filter { $0.uri != SidecarReader.lt }
                .map { "@\($0.uri ?? "")|\($0.localName ?? "")=\($0.stringValue ?? "")" }.sorted()
            let leaf = (element.children ?? []).contains { $0 is XMLElement } ? "" : (element.stringValue ?? "")
            return "\(element.uri ?? "")|\(element.localName ?? "") \(attributes) \(leaf)"
        }
    }

    func testAFreshElementInARealFormatSidecarLandsInTheLtNamespaceAndChangesNothingElse() throws {
        let original = LightCraftSidecarFixture.edited
        XCTAssertFalse(original.contains(SidecarReader.lt), "the fixture starts with no lt namespace anywhere")
        try Data(original.utf8).write(to: sidecar)
        let before = try XCTUnwrap(SidecarReader.read(sidecar))
        let json = NeuralStrokesFile.encode([stroke("a")])
        try update { SidecarWriter.setNeural(json, in: $0) }

        let text = try written()
        let after = try XCTUnwrap(SidecarReader.read(sidecar))
        XCTAssertEqual(after.ltNeural, json)
        let element = try XCTUnwrap(try elements(text).first { $0.localName == "neuralStrokes" })
        XCTAssertEqual(element.uri, SidecarReader.lt, "re-parsed in http://ns.lighttable.app/lt/1.0/")
        XCTAssertEqual(text.components(separatedBy: "xmlns:lt=").count - 1, 1, "declared once")
        XCTAssertEqual(after.lcSettings, before.lcSettings)
        XCTAssertEqual(after.crsDigest, before.crsDigest)
        XCTAssertEqual(try others(text), try others(original), "every crs/lc/xmp/dc value as it was")

        // A later save that only touches the settings or the rating keeps the strokes.
        try update { SidecarWriter.setRating(3, in: $0) }
        try update { SidecarWriter.setSettings(before.lcSettings ?? "{}", in: $0) }
        XCTAssertEqual(SidecarReader.read(sidecar)?.ltNeural, json, "kept by an older-style save")
        XCTAssertEqual(try written().components(separatedBy: "xmlns:lt=").count - 1, 1)
    }

    func testARootDeclarationIsReusedWithoutADuplicate() throws {
        let original = LightCraftSidecarFixture.edited.replacingOccurrences(
            of: #"<x:xmpmeta xmlns:x="adobe:ns:meta/""#, with: #"<x:xmpmeta xmlns:x="adobe:ns:meta/" xmlns:lt="\#(SidecarReader.lt)""#)
        XCTAssertNotEqual(original, LightCraftSidecarFixture.edited, "the root now declares lt")
        try Data(original.utf8).write(to: sidecar)
        let json = NeuralStrokesFile.encode([stroke("a"), stroke("b")])
        try update { SidecarWriter.setNeural(json, in: $0) }

        let text = try written()
        XCTAssertEqual(SidecarReader.read(sidecar)?.ltNeural, json)
        XCTAssertEqual(text.components(separatedBy: "xmlns:lt=").count - 1, 1, "only the root's declaration")
        let element = try XCTUnwrap(try elements(text).first { $0.localName == "neuralStrokes" })
        XCTAssertEqual(element.uri, SidecarReader.lt)
        XCTAssertEqual(element.prefix, "lt")
        XCTAssertEqual(try others(text), try others(original))
    }
}
