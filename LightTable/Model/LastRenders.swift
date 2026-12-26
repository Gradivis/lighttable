//
//  LastRenders.swift
//  LightTable
//
//  PERF1 (step 1): the loupe's last full render of each photo, kept in memory so a step back to it
//  paints that picture on the switch's first frame, before its session opens and its own render lands.
//
//  Never stale. A render job's arguments are the edits on top of the sidecar the engine reads, so a picture is known by
//  its job and the sidecar's stamp when it was asked. It applies only once sealed: the photo was left with that same
//  job on that same sidecar, and the step's save then left the sidecar (and the version shown) as they are now; any
//  write since (the grid's paste, another app, a later save) misses. With the photo's session open again it also needs
//  the session to hold no unsaved edit and to ask for the same frame (fit box, crop, strokes overlay, Super Denoise blend).
//
//  PERF2: one store for every developed picture the loupe keeps, its own renders and the neighbours made ahead of a step
//  (NeighbourPrefetch), under the one 256 MB limit, the oldest dropped first.
//

import Foundation
import LightTableKit

struct LastRenders<Picture> {
    /// The photo's saved edits as the disk has them: the sidecar's stamp and the version 2+ document shown.
    struct Stamp: Equatable {
        var modified: Date?
        var size: Int?
        var version: String?

        static func of(_ original: URL, version: String?) -> Stamp {
            let values = LightCraft.sidecar(of: original).flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) }
            return Stamp(modified: values?.contentModificationDate, size: values?.fileSize, version: version)
        }
    }

    /// The photo's session, when it is open: its fit job, and whether it holds edits not saved yet.
    enum Session {
        case closed
        case open(EditRenderQueue.Job, unsaved: Bool)
    }

    private struct Entry {
        var job: EditRenderQueue.Job
        var base: Stamp
        var picture: Picture
        var cost: Int
        var order: UInt64
    }

    private struct Seal {
        var job: EditRenderQueue.Job
        var before: Stamp
        var after: Stamp
    }

    /// Mac: about eight fit renders at 2560 px (plan PERF2's 256 MB).
    let limit: Int
    private var entries: [String: Entry] = [:]
    private var seals: [String: Seal] = [:]
    private var counter: UInt64 = 0
    /// The pictures' bytes held now (never above `limit`).
    private(set) var bytes = 0

    init(limit: Int = 256 << 20) { self.limit = limit }

    /// A render that landed for `key` (it may land after the photo was left), asked on the sidecar stamped `base`.
    /// Drafts, windows and the crop tool's crop-off picture are never kept: only the fit picture a step back shows.
    mutating func landed(_ picture: Picture, cost: Int, for key: String, job: EditRenderQueue.Job, base: Stamp) {
        guard !job.draft, job.region == nil, !job.cropTool, cost <= limit else { return }
        counter += 1
        entries[key] = Entry(job: job, base: base, picture: picture, cost: cost, order: counter)
        var total = entries.values.reduce(0) { $0 + $1.cost }
        while total > limit, let oldest = entries.min(by: { $0.value.order < $1.value.order }) {
            entries[oldest.key] = nil
            seals[oldest.key] = nil
            total -= oldest.value.cost
        }
        bytes = total
    }

    /// PERF2: a neighbour's picture made ahead with its saved edits only (`job`), on the sidecar stamped `stamp` before
    /// the render read it. Sealed at once, as if left unchanged, so any write since misses as for a photo left.
    mutating func prefetched(_ picture: Picture, cost: Int, for key: String, job: EditRenderQueue.Job, stamp: Stamp) {
        landed(picture, cost: cost, for: key, job: job, base: stamp)
        guard entries[key] != nil else { return }
        left(key, job: job, before: stamp, after: stamp)
    }

    /// The photo was left: `job` on the sidecar stamped `before` is what the step saved, and `after` the stamp it left.
    mutating func left(_ key: String, job: EditRenderQueue.Job, before: Stamp, after: Stamp) {
        seals[key] = Seal(job: job, before: before, after: after)
    }

    /// The picture to paint for `key` now, or nil.
    func picture(for key: String, session: Session, stamp: @autoclosure () -> Stamp) -> Picture? {
        guard let entry = entries[key], let seal = seals[key], seal.job == entry.job, seal.before == entry.base else { return nil }
        if case let .open(job, unsaved) = session {
            guard !unsaved, Self.sameFrame(job, entry.job) else { return nil }
        }
        return seal.after == stamp() ? entry.picture : nil
    }

    /// Everything but the edits: the box, the crop, the strokes overlay, the blend, draft and window.
    private static func sameFrame(_ one: EditRenderQueue.Job, _ other: EditRenderQueue.Job) -> Bool {
        var one = one
        one.arguments = other.arguments
        return one == other
    }
}
