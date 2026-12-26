//
//  PhotoshootPinsTests.swift
//  LightTableTests
//
//  PIN1: up to four photoshoots pinned to the top of Home whatever the sort order, kept in preferences.json's `ui` map.
//  A temporary preferences folder only.
//

import XCTest

final class PhotoshootPinsTests: XCTestCase {
    private let fm = FileManager.default

    private func shoot(_ name: String, id: String, created: TimeInterval) -> Photoshoot {
        Photoshoot(folder: URL(fileURLWithPath: "/tmp/pins/\(name)"),
                   record: PhotoshootRecord(id: id, name: name, kind: .portfolio, persona: "p", client: nil, created: Date(timeIntervalSince1970: created),
                                            finalsPath: "", photoDumpPath: "", backups: [], galleries: []))
    }

    func testPinnedOnesComeFirstInTheOrderPinnedWhateverTheSort() {
        let shoots = [shoot("Alpha", id: "a", created: 1), shoot("Bravo", id: "b", created: 3), shoot("Charlie", id: "c", created: 2)]
        for sort in PhotoshootSort.allCases {
            let sorted = sort.sorted(shoots) { $0.record.created }
            let pinned = PhotoshootPins.ordered(sorted, pins: ["c", "a"])
            XCTAssertEqual(pinned.map(\.record.id).prefix(2), ["c", "a"], "\(sort)")
            XCTAssertEqual(pinned.count, 3)
        }
        // A pin whose photoshoot is not shown is passed over.
        XCTAssertEqual(PhotoshootPins.ordered(shoots, pins: ["gone", "b"]).map(\.record.id), ["b", "a", "c"])
    }

    func testTheFifthPinIsRefusedAndAPinOfAGonePhotoshootHoldsNoPlace() {
        let listed: Set<String> = ["1", "2", "3", "4", "5"]
        var pins: [String] = []
        for id in ["1", "2", "3", "4"] { pins = PhotoshootPins.pinning(id, to: pins, listed: listed) ?? pins }
        XCTAssertEqual(pins, ["1", "2", "3", "4"])
        XCTAssertNil(PhotoshootPins.pinning("5", to: pins, listed: listed))
        XCTAssertEqual(PhotoshootPins.pinning("2", to: pins, listed: listed), pins, "pinning again changes nothing")
        XCTAssertEqual(PhotoshootPins.pinning("5", to: pins, listed: ["1", "2", "3", "5"]), ["1", "2", "3", "5"])
        XCTAssertEqual(PhotoshootPins.limit, 4)
        XCTAssertTrue(PhotoshootPins.full.contains("four"))
    }

    func testKeptInPreferencesAsReadableTextAndOtherShapesReadAsNone() throws {
        let folder = fm.testTemporaryDirectory.appending(path: "LightTablePins/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let ui = UISettings(store: PreferencesStore(folder: folder))
        XCTAssertEqual(ui.pinnedPhotoshoots, [])
        ui.pinnedPhotoshoots = ["b", "a"]
        XCTAssertEqual(UISettings(store: PreferencesStore(folder: folder)).pinnedPhotoshoots, ["b", "a"])
        let text = try String(contentsOf: folder.appending(path: PreferencesStore.fileName), encoding: .utf8)
        XCTAssertTrue(text.contains(PhotoshootPins.key), text)
        XCTAssertEqual(PhotoshootPins.ids(text: "not json"), [])
        XCTAssertEqual(PhotoshootPins.ids(text: "[1, 2]"), [])
        XCTAssertEqual(PhotoshootPins.ids(text: PhotoshootPins.text(["x", "y"])), ["x", "y"])
    }
}
