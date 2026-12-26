//
//  FilmGrainDataTests.swift
//  LightTableTests
//
//  G1c (docs/DATA-COMPATIBILITY.md), from the caller: Film Grain (`lt:grain`) in the stored
//  formats beside the sidecar: an older build's writer keeps the key, versions.json carries a grain text (a newer one
//  kept), finals.json's settingsHash and a version's preview key change with it and stay exactly as they were without
//  it, a preset carries it beside `settings` with no seed, and the CLI path is never handed it. Temporary folders only.
//

import CryptoKit
import LightTableKit
import XCTest

@MainActor
final class FilmGrainDataTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/compat/alpha-grain1")
    private let grain = GrainSettings(amount: 40, size: 30, roughness: 55, colour: 20, tone: -10, iso: 800, seed: 123_456)
    private let photo = LicencePhoto(hash: "0123abcd", path: "/shoot/2026-11-21/5DM03933.CR2")
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableG1c/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func copy(_ name: String, as target: String? = nil) throws -> URL {
        let url = folder.appending(path: target ?? name)
        try fm.copyItem(at: fixtures.appending(path: name), to: url)
        return url
    }

    private func hex12(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined() }

    // MARK: The sidecar fixture

    func testTheFixtureReadsWithItsUnknownField() throws {
        let reader = try XCTUnwrap(SidecarReader.read(fixtures.appending(path: "sidecar.xmp")))
        let reading = GrainSettings.read(reader.ltGrain)
        XCTAssertEqual(reading.grain?.seed, 123_456)
        XCTAssertTrue(reading.writable)
        XCTAssertEqual(reading.grain?.json, reader.ltGrain, "rewritten byte for byte, the unknown field included")
        XCTAssertFalse(try XCTUnwrap(reader.lcSettings).contains("grain"))
    }

    func testAnOlderBuildsWriterKeepsTheKey() throws {
        let url = try copy("sidecar.xmp")
        let before = try XCTUnwrap(SidecarReader.read(url)).ltGrain
        try LegacySidecarWriter.update(sidecar: url, expected: Cleanup.stamp(url)) {
            LegacySidecarWriter.setSettings(#"{"light":{"exposure":1}}"#, in: $0)
        }
        let after = try XCTUnwrap(SidecarReader.read(url))
        XCTAssertEqual(after.lcSettings, #"{"light":{"exposure":1}}"#)
        XCTAssertEqual(after.ltGrain, before, "an older LightTable leaves lt:grain exactly as it was")
    }

    func testANewerVersionIsRefusedAndKept() throws {
        let url = try copy("sidecar.xmp")
        let newer = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: #""v":1"#, with: #""v":2"#)
        try Data(newer.utf8).write(to: url)
        let text = try XCTUnwrap(SidecarReader.read(url)?.ltGrain)
        let reading = GrainSettings.read(text)
        XCTAssertNil(reading.grain)
        XCTAssertFalse(reading.writable)
        try SidecarWriter.clearLightTableEdits(sidecar: url, expected: PathStamp.of(url), grain: reading.writable)
        XCTAssertEqual(SidecarReader.read(url)?.ltGrain, text, "Reset by this build keeps a newer Film Grain")
    }

    // MARK: finals.json

    func testFinalsHashIsUnchangedWithoutGrainAndChangesWithIt() throws {
        let url = try copy("sidecar.xmp")
        let settings = #"{"light":{"exposure":0.5},"profile":{"id":"lc.color"}}"#
        let text = try XCTUnwrap(SidecarReader.read(url)?.ltGrain)
        XCTAssertEqual(FinalsRecord.settingsHash(sidecar: url), "lc:" + hex12(settings) + " grain:" + hex12(text))
        try SidecarWriter.update(sidecar: url, expected: PathStamp.of(url)) { SidecarWriter.setGrain(nil, in: $0) }
        XCTAssertEqual(FinalsRecord.settingsHash(sidecar: url), "lc:" + hex12(settings), "the hash every final was recorded with")

        let plain = VersionEdit(document: settings)
        XCTAssertEqual(plain.settingsHash, "v:" + plain.documentDigest)
        let grained = VersionEdit(document: settings, grain: grain.json)
        XCTAssertNotEqual(grained.settingsHash, plain.settingsHash)
        XCTAssertNotEqual(VersionEdit(document: settings, grain: GrainSettings(amount: 41, seed: 1).json).settingsHash, grained.settingsHash)
    }

    // MARK: Preview keys

    func testAVersionsPreviewKeyIsUnchangedWithoutGrain() {
        let stamp = PathStamp(regular: true, link: false, size: 1234, mtime: 1_800_000_000.5, device: 1, inode: 2)
        let document = #"{"profile":{"id":"lc.color"}}"#
        let full = SHA256.hash(data: Data(document.utf8)).map { String(format: "%02x", $0) }.joined()
        let old = "original 1234 1800000000.5 version v2 document \(full) engine \(PreviewKey.engineVersion)"
        XCTAssertEqual(PreviewKey.digest(original: stamp, version: "v2", document: document), hex12(old), "VC1b's key, unchanged")
        XCTAssertNotEqual(PreviewKey.digest(original: stamp, version: "v2", document: document, grain: grain.json), hex12(old))
    }

    // MARK: versions.json

    func testVersionsCarryAGrainTextAndKeepANewerOne() throws {
        let store = VersionStore(url: folder.appending(path: VersionFile.fileName))
        let made = try store.duplicate(photo, of: VersionFile.mainID, mainEdit: VersionEdit(document: "{}", grain: grain.json), now: now)
        XCTAssertEqual(try store.version(photo, made.id).edit.grain, grain.json, "New Version keeps the photo's Film Grain, seed included")
        try store.save(photo, made.id, document: #"{"a":1}"#, expected: 0, now: now)
        XCTAssertEqual(try store.version(photo, made.id).edit.grain, grain.json, "nil leaves it as it is")
        try store.save(photo, made.id, document: #"{"a":1}"#, grain: .some(nil), expected: 1, now: now)
        XCTAssertNil(try store.version(photo, made.id).edit.grain, "switched off: no key")

        let newer = #"{"amount":1,"seed":2,"v":2}"#
        let entry = PhotoVersion(id: "x", name: "x", created: "t", basedOn: nil, basedOnName: nil, edit: VersionEdit(document: "{}"))
        XCTAssertEqual(entry.json(over: ["grain": newer])["grain"] as? String, newer, "a newer Film Grain is kept")
        XCTAssertNil(entry.json(over: ["grain": grain.json])["grain"], "one this build reads and has switched off is taken off")
    }

    func testVersionHistoryHashIsUnchangedWithoutGrain() throws {
        let edit = VersionEdit(document: "{}", neuralStrokes: "[]", superDenoise: #"{"on":false}"#)
        let own: [Any] = ["{}", "[]", #"{"on":false}"#]
        let text = try JSONSerialization.data(withJSONObject: own, options: [.sortedKeys, .withoutEscapingSlashes])
        XCTAssertEqual(edit.historyHashes.lightTable, EditHistoryFile.hex(text))
        var grained = edit
        grained.grain = grain.json
        XCTAssertNotEqual(grained.historyHashes.lightTable, edit.historyHashes.lightTable)
    }

    // MARK: Presets

    func testAPresetCarriesGrainBesideItsSettingsWithNoSeed() throws {
        let preset = try XCTUnwrap(EditPresetLibrary.read(folder: fixtures).presets.first { $0.id == "grainy-800-a1b2c3d4" })
        XCTAssertEqual(preset.grain?.amount, 40)
        XCTAssertEqual(preset.grain?.iso, 800)
        XCTAssertEqual(preset.grain?.pasted(over: GrainSettings(seed: 31)).seed, 31, "the photo's own seed")

        let written = try EditPresetWriter.write(name: "Mine", group: "Film", settings: ["light": ["exposure": 0.3]],
                                                 ltGrain: grain.object(seed: false), to: folder)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: written)) as? [String: Any])
        let entry = try XCTUnwrap((object["presets"] as? [[String: Any]])?.first)
        let ltGrain = try XCTUnwrap(entry["ltGrain"] as? [String: Any])
        XCTAssertNil(ltGrain["seed"], "a preset never carries a seed")
        XCTAssertNil((entry["settings"] as? [String: Any])?["ltGrain"], "beside settings, never inside: the engine reads settings")
        XCTAssertEqual(EditPresetLibrary.read(folder: folder).presets.first?.grain?.amount, 40)
    }

    // MARK: The CLI path

    func testTheCLIIsNeverHandedFilmGrain() async throws {
        let raw = folder.appending(path: "IMG.CR3")
        try Data("fake raw".utf8).write(to: raw)
        let engine = CLIRenderEngine(cli: "/fake/lightcraft-cli", runner: FakeCLI().runner, temporary: folder)
        let photo = try await engine.open(raw)
        try await engine.setEdits(["--set", "light.exposure=0.50"] + EditSession.grainArguments(grain), of: photo)
        let arguments = try await engine.extraArguments(for: photo, settingsFile: folder.appending(path: "settings.json"))
        XCTAssertEqual(arguments, ["--set", "light.exposure=0.50"])
    }
}
