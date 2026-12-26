//
//  GridPassTests.swift
//  LightTableTests
//
//  SPEED-GRID: a tile reads the same from the grid's one pass as it did when it worked everything out itself. Synthetic
//  names only.
//

import LightTableKit
import XCTest

final class GridPassTests: XCTestCase {
    struct Tile: Equatable {
        var picked, flagged, missing, canStack: Bool
        var quality: Int
        var content: Set<String>
        var menu: Set<String>
    }

    static func missing(_ i: ShownInputs) -> [URL] {
        OriginalsFilter.missingShown(i.filter, i.files, in: i.folder, picks: i.picks, flags: i.flags).map { i.folder.appending(path: $0) }
    }

    static func pass(_ i: ShownInputs, _ checked: CheckedSet, shown: [URL]) -> GridPass {
        GridPass(shown: shown, folder: i.folder, checked: checked, picks: i.picks, flags: i.flags, finalPicked: [], ratings: i.ratings,
                 content: i.content, missing: missing(i), staleOriginals: [])
    }

    static func tile(_ url: URL, _ i: ShownInputs, _ checked: CheckedSet, _ pass: GridPass) -> Tile {
        let key = Originals.key(url, in: i.folder)
        return Tile(picked: pass.picks.contains(key), flagged: pass.flags.contains(key), missing: pass.missing.contains(url), canStack: pass.canStack(url),
                    quality: pass.ratings[key] ?? 0, content: pass.content[key] ?? [], menu: pass.menuKeys(url, key: key))
    }

    /// The tile as PhotoshootView worked it out before: the missing files again for each control that asks, the grid's list
    /// again for each of the three stacking items.
    static func tile(_ url: URL, _ i: ShownInputs, _ checked: CheckedSet, shown: () -> [URL]) -> Tile {
        let key = Originals.key(url, in: i.folder)
        let menu = Set(checked.menuTargets(url).map { Originals.key($0, in: i.folder) })
        let gone = (0..<8).map { _ in missing(i).contains(url) }
        let stacks = (0..<3).map { _ in shown().filter { checked.menuTargets(url).contains($0) && !missing(i).contains($0) }.count >= 2 }
        return Tile(picked: i.picks.contains(key), flagged: i.flags.contains(key), missing: gone[0], canStack: stacks[0],
                    quality: i.ratings[key] ?? 0, content: i.content[key] ?? [], menu: menu)
    }

    func testATileReadsTheSameFromThePass() {
        let folder = URL(fileURLWithPath: "/Users/Shared/gridpass-\(UUID().uuidString)/Originals", isDirectory: true)
        let keys = (0..<40).map { String(format: "2026-12-15/IMG_%04d.CR3", $0) }
        // The first three picks and the last flag have lost their files.
        let files = keys.dropFirst(3).dropLast().map { folder.appending(path: $0) }
        for filter in [OriginalsFilter.all, .picked, .flagged] {
            let i = ShownInputs(files: Array(files), folder: folder, filter: filter, picks: Set(keys.prefix(12)), flags: Set(keys.suffix(6)), notExported: [],
                                ratings: [keys[4]: 4, keys[39]: 2], content: [keys[5]: ["nudity"]], licensed: [], pending: [],
                                marksFilter: PhotoMarksFilter(), cullFilter: CullFilter(), cullMarks: CullMarks(), cullHints: true, photoSort: .initial, scores: [:])
            let shown = ShownList.compute(i)
            // None checked, one, two there, one there and one gone, one there and one hidden by the filter, all.
            let there = shown.filter { !Self.missing(i).contains($0) }, hidden = files.filter { !shown.contains($0) }
            let sets = [[], [there[0]], [there[0], there[1]], [there[0]] + Self.missing(i).prefix(1), [there[0]] + hidden.prefix(1), shown]
            for set in sets {
                var checked = CheckedSet()
                for url in set { checked.click(url, extending: false, shown: shown) }
                let pass = Self.pass(i, checked, shown: shown)
                for url in shown {
                    XCTAssertEqual(Self.tile(url, i, checked, pass), Self.tile(url, i, checked, shown: { shown }), "\(filter) \(set.count) \(url.lastPathComponent)")
                }
            }
        }
    }
}
