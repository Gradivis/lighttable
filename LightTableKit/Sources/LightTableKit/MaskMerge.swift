//
//  MaskMerge.swift
//  LightTableKit
//
//  Masks step 1: Keep Mine merges the document's `masks` one by one, so a mask added on the
//  other side is never lost. The engine gives a new mask the highest id + 1, so an id is used again once the highest
//  mask is deleted: the same id is the same mask only while the two still share a selection (`isSame`). Where that is
//  in doubt both are kept.
//

import Foundation

/// What Keep Mine did with their masks, for the Saved line. Nothing when I changed no mask.
public struct MaskMerge: Equatable, Sendable {
    /// Masks new on their side, kept beside mine.
    public var kept: Int
    /// Masks both sides changed, where mine was taken.
    public var replaced: Int
    /// Masks they changed and I deleted, which stay deleted.
    public var deleted: Int

    public init(kept: Int = 0, replaced: Int = 0, deleted: Int = 0) {
        self.kept = kept
        self.replaced = replaced
        self.deleted = deleted
    }

    /// Masks the app finds by these names: two of one name in a photo would confuse the brush, so theirs is renamed.
    public static let brushNames = ["Dodge", "Burn"]
    /// Lens Blur's own mask: replaced in place by a new search, so it is the same mask whatever it selects.
    public static let lensBlurSubject = "Lens Blur Subject"
}

/// The masks of the two sides as one list. `before` is what both started from.
struct MergedMasks {
    typealias Mask = [String: Any]

    /// An id in one list; `copy` tells apart masks that share one (only a hand-made file has them), so none is dropped.
    private struct Key: Hashable {
        let id: NSObject
        let copy: Int
    }

    private struct Entry {
        var mask: Mask
        var isMine: Bool
        var isNew = false
    }

    private var entries: [Entry] = []
    private var resultIDs: [Key: NSObject] = [:]
    private var replaced = 0
    private var deleted = 0
    private let changedByMe: Bool

    var list: [Mask] { entries.map(\.mask) }
    var summary: MaskMerge { changedByMe ? MaskMerge(kept: entries.count { $0.isNew }, replaced: replaced, deleted: deleted) : MaskMerge() }

    init(before: [Mask], mine: [Mask], theirs: [Mask]) {
        let (oldMasks, myMasks, theirMasks) = (Self.keyed(before), Self.keyed(mine), Self.keyed(theirs))
        let old = Dictionary(uniqueKeysWithValues: oldMasks), my = Dictionary(uniqueKeysWithValues: myMasks)
        changedByMe = Set(old.keys) != Set(my.keys) || myMasks.contains { !Self.isEqual($1, old[$0]) }

        var placed: Set<Key> = []
        for (key, their) in theirMasks {
            let (was, own) = (old[key], my[key])
            let isTheirNew = !Self.isSame(their, was)
            if let own, Self.isEqual(own, their) {
                entries.append(Entry(mask: their, isMine: false))
            } else if Self.isEqual(own, was) {
                entries.append(Entry(mask: their, isMine: false, isNew: isTheirNew))
                if isTheirNew { continue }
            } else if Self.isEqual(their, was) {
                if let own { entries.append(Entry(mask: own, isMine: true)) }
            } else if isTheirNew || own.map({ !Self.isSame($0, was) }) == true {
                entries.append(Entry(mask: their, isMine: false, isNew: true))
                continue
            } else {
                if let own {
                    replaced += 1
                    entries.append(Entry(mask: own, isMine: true))
                } else {
                    deleted += 1
                }
            }
            placed.insert(key)
            resultIDs[key] = key.id
        }

        let theirIDs = Set(theirMasks.map(\.0.id))
        var used = theirIDs.union(myMasks.map(\.0.id))
        for (key, own) in myMasks where !placed.contains(key) && !Self.isEqual(own, old[key]) {
            var mask = own
            if theirIDs.contains(key.id) {
                mask["id"] = Self.freeID(used)
                used.insert(Self.id(mask))
            }
            entries.append(Entry(mask: mask, isMine: true))
            resultIDs[key] = Self.id(mask)
        }
        renameTheirBrushMasks()
    }

    /// The id my mask `id` has in the list; nil when it is not in it.
    func resultID(ofMine id: NSObject) -> NSObject? { resultIDs[Key(id: id, copy: 0)] }

    func contains(_ id: NSObject) -> Bool { entries.contains { Self.id($0.mask) == id } }

    /// Both sides made Lens Blur's own mask: only the one Lens Blur uses (`focus`) is kept, as it adjusts nothing itself.
    mutating func keepOnlyLensBlurSubject(_ focus: NSObject) {
        guard let used = entries.firstIndex(where: { Self.id($0.mask) == focus && Self.isPlainSubject($0.mask) }) else { return }
        let isMine = entries[used].isMine
        guard entries.contains(where: { $0.isMine != isMine && Self.isPlainSubject($0.mask) }) else { return }
        entries[used].isNew = false
        entries.removeAll { $0.isMine != isMine && Self.isPlainSubject($0.mask) }
    }

    private mutating func renameTheirBrushMasks() {
        for name in MaskMerge.brushNames where entries.contains(where: { $0.isMine && Self.name($0.mask) == name }) {
            for index in entries.indices where !entries[index].isMine && Self.name(entries[index].mask) == name {
                let taken = Set(entries.compactMap { Self.name($0.mask) })
                var number = 2
                while taken.contains("\(name) \(number)") { number += 1 }
                entries[index].mask["name"] = "\(name) \(number)"
            }
        }
    }

    private static func keyed(_ masks: [Mask]) -> [(Key, Mask)] {
        var seen: [NSObject: Int] = [:]
        return masks.map { mask in
            let id = id(mask)
            defer { seen[id, default: 0] += 1 }
            return (Key(id: id, copy: seen[id, default: 0]), mask)
        }
    }

    private static func id(_ mask: Mask) -> NSObject { mask["id"] as? NSObject ?? NSNull() }
    private static func name(_ mask: Mask) -> String? { mask["name"] as? String }

    private static func isEqual(_ a: Mask?, _ b: Mask?) -> Bool { a as NSDictionary? == b as NSDictionary? }

    /// As the engine's `next_mask_id`: one past the highest, else the lowest free one.
    private static func freeID(_ used: Set<NSObject>) -> Int {
        let ids = Set(used.compactMap { ($0 as? NSNumber)?.intValue })
        let next = (ids.max() ?? 0) + 1
        return next <= Int(UInt32.max) ? next : (1...).first { !ids.contains($0) }!
    }

    /// Two masks of one id are one mask while they share a stroke or a shape, or neither has any.
    private static func isSame(_ a: Mask, _ b: Mask?) -> Bool {
        guard let b else { return false }
        if name(a) == MaskMerge.lensBlurSubject, name(b) == MaskMerge.lensBlurSubject { return true }
        let (mine, others) = (selections(a), selections(b))
        return mine.isEmpty && others.isEmpty || mine.contains { others.contains($0) }
    }

    /// What a mask selects with: each brush stroke, and each other shape whole.
    private static func selections(_ mask: Mask) -> [NSDictionary] {
        (mask["components"] as? [[String: Any]] ?? []).flatMap { component -> [NSDictionary] in
            guard let shape = component["shape"] as? NSDictionary else { return [] }
            return shape["strokes"] as? [NSDictionary] ?? [shape]
        }
    }

    /// Lens Blur's own mask with no adjustment of its own (every value 0 or off; `amount` only scales them).
    private static func isPlainSubject(_ mask: Mask) -> Bool {
        name(mask) == MaskMerge.lensBlurSubject
            && (mask["adjust"] as? [String: Any] ?? [:]).allSatisfy { $0.key == "amount" || ($0.value as? NSNumber)?.doubleValue == 0 }
    }
}
