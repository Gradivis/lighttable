//
//  AlphaThirtyThreeTests.swift
//  LightTableTests
//
//  Alpha 33: Organising first, the smallest slice. An unpublished gallery is a normal state: the word "Draft" never
//  reaches the person (no chip in the gallery header, as on Home; a neutral "Local" wherever a label is still
//  needed, such as Artemis's state_label), while the sidecar keeps storing `draft` (contract). Throwaway galleries in
//  the temporary folder only.
//

import XCTest

@MainActor
final class AlphaThirtyThreeTests: XCTestCase {
    private var root: URL!
    private var library: Library!
    private var registry: ToolRegistry!
    private var gallery: Gallery!

    override func setUp() async throws {
        root = FileManager.default.testTemporaryDirectory.appending(path: "LightTableAlpha33-\(UUID().uuidString)")
        let photo = root.appending(path: "Portraits/A.jpg")
        try FileManager.default.createDirectory(at: photo.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0xFF, 0xD8, 0xFF]).write(to: photo)
        library = Library(persist: false, showDemo: false)
        let persona = library.personas.add(name: "Test Studio", id: "test")
        gallery = library.add(root.appending(path: "Portraits"), persona: persona.id)
        let tools = ArtemisTools(library: library, navigator: Navigator(start: .personas),
                                 switches: ArtemisSwitches(values: ArtemisSwitches.Values()), underSheet: { false })
        registry = try tools.makeRegistry()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testNoPublishStateIsEverLabelledDraft() {
        for state in PublishState.allCases {
            XCTAssertFalse(state.label.localizedCaseInsensitiveContains("draft"), "\(state) is labelled \(state.label)")
        }
        XCTAssertEqual(PublishState.draft.label, "Local")
    }

    func testAnUnpublishedGalleryShowsNoStateChipAndPublishedOnesDo() {
        XCTAssertFalse(PublishState.draft.showsChip)
        XCTAssertTrue(PublishState.dev.showsChip)
        XCTAssertTrue(PublishState.live.showsChip)
    }

    func testTheSidecarStillStoresDraftForAnUnpublishedGallery() throws {
        XCTAssertEqual(gallery.state, .draft)
        gallery.save()
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: gallery.sidecarURL)) as? [String: Any])
        XCTAssertEqual((raw["publish"] as? [String: Any])?["state"] as? String, "draft")
        XCTAssertEqual(Gallery(folder: gallery.folder).state, .draft, "read back as draft")
    }

    func testArtemisKeepsTheStoredValueButIsGivenANeutralLabel() async throws {
        let tool = try XCTUnwrap(registry.tools["get_publish_status"])
        guard case .ok(let status) = try await tool.run(["gallery": .string(ArtemisTools.id(of: gallery))]) else {
            return XCTFail("needs confirmation")
        }
        XCTAssertEqual(status["state"], "draft", "the contract value is unchanged")
        XCTAssertEqual(status["state_label"], "Local")
        XCTAssertTrue(tool.description.contains("never \"draft\""), "never the word draft")
    }
}
