//
//  GridPass.swift
//  LightTable
//
//  SPEED-GRID: what the tiles of the photoshoot's grid read about the whole photoshoot, worked out once for each pass of
//  the grid instead of by every tile: the marks, the files that have gone, the finals out of date, and what the menu does
//  with the checked photos.
//

import Foundation

struct GridPass {
    let picks: Set<String>
    let flags: Set<String>
    let finalPicked: Set<String>
    let ratings: [String: Int]
    let content: [String: Set<String>]
    let missing: Set<URL>
    let staleOriginals: Set<URL>
    private let checked: Set<URL>
    private let checkedKeys: Set<String>
    /// Two or more of the checked files are JPEG finals that are shown and still there (REEL-1).
    private let reelsChecked: Bool
    /// Two or more of the checked photos are shown and still there: a stack or a trail can be made of them.
    private let stacksChecked: Bool

    init(shown: [URL], folder: URL, checked: CheckedSet, picks: Set<String>, flags: Set<String>, finalPicked: Set<String>,
         ratings: [String: Int], content: [String: Set<String>], missing: [URL], staleOriginals: Set<URL>) {
        let gone = Set(missing)
        self.picks = picks
        self.flags = flags
        self.finalPicked = finalPicked
        self.ratings = ratings
        self.content = content
        self.missing = gone
        self.staleOriginals = staleOriginals
        self.checked = checked.files
        checkedKeys = Set(checked.files.map { Originals.key($0, in: folder) })
        stacksChecked = checked.count > 1 && shown.lazy.filter { checked.contains($0) && !gone.contains($0) }.prefix(2).count == 2
        reelsChecked = stacksChecked
            && shown.lazy.filter { checked.contains($0) && !gone.contains($0) && CollageFiles.isFinal($0) }.prefix(2).count == 2
    }

    /// The keys a tile's menu acts on: every checked photo when it is one of them, else its own (`CheckedSet.menuTargets`).
    func menuKeys(_ url: URL, key: String) -> Set<String> { checked.contains(url) ? checkedKeys : [key] }

    /// Whether a tile's menu can stack: its targets are two or more photos that are there.
    func canStack(_ url: URL) -> Bool { stacksChecked && checked.contains(url) }

    /// Whether a tile's menu can make a reel: its targets hold two or more JPEG finals that are there.
    func canReel(_ url: URL) -> Bool { reelsChecked && checked.contains(url) }
}
