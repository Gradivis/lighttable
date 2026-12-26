//
//  ReelVideo.swift
//  LightTable
//
//  REEL-1: a finished slideshow video from the checked JPEG finals, each photo flowing into the
//  next (ReelMorph.swift), or dissolving where the two differ too much. Silent H.264 at 30 frames a second through
//  TrailVideo.Writer, written as "Reel yyyy-MM-dd HHmm.mp4" in the photoshoot's Videos folder: a temp first, then the
//  first free name, never over anything. The finals are only read, and nothing of their metadata goes in.
//

import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import Observation

enum ReelWords {
    static let menuItem = "Make Reel…"
    static let title = "Reel"
    static let order = "Drag the photos into the order you want."
    static let shape = "Shape"
    static let seconds = "Seconds per photo"
    static let morph = "Morph seconds"
    static let timing = "The morph is part of each photo's time: a longer morph leaves less time still."
    static let layout = "Photos"
    static let fill = "Fill"
    static let fit = "Fit"
    static let layoutHelp = "Fill crops each photo at its centre to fill the frame. Fit shows the whole photo on a background."
    static let background = "Background"
    static let make = "Make Reel"
    static let needsTwo = "Check two or more JPEG finals to make a reel."
    static let preparing = "Getting ready"
    static let preparingNote = "The first reel on this Mac can take half a minute to start."
    static func length(_ seconds: Double) -> String { "Length: \(seconds.formatted(.number.precision(.fractionLength(1)))) seconds" }
    static let noUnit = "The movement between two photos could not be measured, so no reel was made. Try again."
    static let noExclusiveRename = "The drive this photoshoot is on can't promise that a new file never replaces another, so no reel was made there."
    static func inICloud(_ count: Int, of total: Int) -> String {
        "\(count) of these \(total) finals \(count == 1 ? "is" : "are") still in iCloud, not on this Mac. Download \(count == 1 ? "it" : "them") in Finder, then make the reel."
    }
    static func unmeasured(_ count: Int, of changes: Int) -> String {
        "\(count) of \(changes) \(changes == 1 ? "change" : "changes") \(count == 1 ? "is a plain dissolve" : "are plain dissolves") because the movement could not be worked out this time. Making the reel again may help."
    }
    static func made(_ name: String) -> String { "Made \(name) in this photoshoot's Videos folder." }
    static func dissolves(_ count: Int, of changes: Int) -> String {
        "\(count) of \(changes) \(changes == 1 ? "change" : "changes") \(count == 1 ? "is a plain dissolve" : "are plain dissolves"): those photos differ too much to morph."
    }
}

enum ReelShape: String, CaseIterable, Sendable {
    case story, portrait, square, wide, first

    var label: String {
        switch self {
        case .story: "9:16"
        case .portrait: "4:5"
        case .square: "1:1"
        case .wide: "16:9"
        case .first: "Match first photo"
        }
    }

    static let longEdge = 3840

    /// The video's size, always even; `first` is the first photo's upright size.
    func size(first: CGSize) -> (width: Int, height: Int) {
        switch self {
        case .story: return (1080, 1920)
        case .portrait: return (1080, 1350)
        case .square: return (1080, 1080)
        case .wide: return (1920, 1080)
        case .first:
            let scale = min(1, CGFloat(Self.longEdge) / max(first.width, first.height, 1))
            func even(_ side: CGFloat) -> Int { max(2, Int((side * scale).rounded()) / 2 * 2) }
            return (even(first.width), even(first.height))
        }
    }
}

struct ReelOptions: Equatable, Sendable {
    var shape = ReelShape.story
    /// Each photo's share of the video, its part of the morphs included (see `ReelTiming`).
    var seconds = 1.5
    var morph = 0.8
    /// False: fills the frame, cropped at the centre. True: the whole photo on the background.
    var fit = false
    var whiteBackground = false
}

/// The reel's frames. Seconds per photo INCLUDES the morph: the video is exactly photos x seconds long, photo k has the
/// slot from k x seconds to (k + 1) x seconds, and each morph is centred on the line between two slots. So a photo in the
/// middle is still for seconds - morph, and the first and last, with one morph each, for seconds - morph / 2.
struct ReelTiming: Equatable {
    static let fps = 30

    enum Frame: Equatable {
        case still(Int)
        /// From photo `from` to the next; `t` is above 0 and below 1.
        case morph(from: Int, t: Double)
    }

    let photos: Int
    let slot: Int
    let morph: Int
    var total: Int { photos * slot }

    init(photos: Int, options: ReelOptions) {
        self.photos = photos
        slot = max(2, Int((options.seconds * Double(Self.fps)).rounded()))
        // At least one still frame of every photo.
        morph = min(max(0, Int((options.morph * Double(Self.fps)).rounded())), slot - 1)
    }

    func frame(_ index: Int) -> Frame {
        // The line nearest to this frame, and how far past its morph's first frame it is.
        let line = min(max((index + slot / 2) / slot, 1), max(photos - 1, 1))
        let into = index - (line * slot - morph / 2)
        if photos > 1, into >= 0, into < morph { return .morph(from: line - 1, t: Double(into + 1) / Double(morph + 1)) }
        return .still(min(index / slot, photos - 1))
    }

    /// Slow at both ends, for the movement and the blend alike.
    static func eased(_ t: Double) -> Double { t * t * (3 - 2 * t) }
}

/// The photoshoot a reel goes to.
struct ReelPlace: Equatable, Sendable {
    var shootFolder: URL
    var record: PhotoshootRecord
    var isDemo = false
    var isArchived = false

    /// The Videos folder, made if missing; or why no reel may be written.
    func folder() -> Result<URL, CollageFiles.Refusal> {
        if isDemo { return .failure(.init(reason: "This photoshoot is an example, so no video is written in it.")) }
        if isArchived { return .failure(.init(reason: "This photoshoot is archived, so no video is written in it.")) }
        return VideosFolder.writableFolder(in: shootFolder, record: record)
    }
}

enum ReelVideo {
    enum Problem: Error, Equatable, Sendable {
        case cancelled
        case failed(String)

        var words: String {
            switch self {
            case .cancelled: "The reel was cancelled."
            case let .failed(text): text
            }
        }
    }

    struct Made: Equatable, Sendable {
        var url: URL
        var changes: Int
        /// How many of the changes were plain dissolves because the two photos differ too much.
        var dissolves: Int
        /// How many dissolved because their movement could not be worked out.
        var unmeasured = 0
    }

    /// What a test puts in place of the Mac's own answers.
    struct Seams {
        var sight = ReelSight()
        var isInICloud: (URL) -> Bool = JSONFile.isDataless
        var tempFolder: URL? = ExportWriteGuard.tempFolder
        var volume: (URL) -> NSObject? = ReelVideo.volume
        var renamesExclusively: (URL) -> Bool = ReelVideo.renamesExclusively
    }

    static func volume(_ url: URL) -> NSObject? {
        (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
    }

    /// Whether the volume can rename a file only if nothing has the new name (RENAME_EXCL). Not known counts as no.
    static func renamesExclusively(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.volumeSupportsExclusiveRenamingKey]))?.volumeSupportsExclusiveRenaming == true
    }

    /// Where the reel is written until it is whole: LightTable's own temp folder, as exports are (EXPORT-HIDDEN: iCloud
    /// Drive marks a file hidden when it saw its dot-named temp), when that is on the target's volume, since the last
    /// step is a rename; beside the target otherwise, hidden, so videos.json's registration never sees it.
    static func temp(for target: URL, seams: Seams = Seams()) -> URL {
        let own = target.deletingLastPathComponent()
        let name = ".\(target.deletingPathExtension().lastPathComponent).lt-reel-\(UUID().uuidString).mp4"
        if let folder = seams.tempFolder, let there = seams.volume(folder), there.isEqual(seams.volume(own)) { return folder.appending(path: name) }
        return own.appending(path: name)
    }

    /// "Reel 2026-12-23 1430.mp4"; `ExportWriteGuard.publish` gives "-2", "-3" when it is taken (a link counts as taken).
    static func name(at date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        return "Reel \(formatter.string(from: date)).mp4"
    }

    /// Makes the reel from the finals in the order given. `progress(done, total)` before each frame; false cancels.
    /// Nothing is left behind on Cancel or a failure.
    static func make(_ finals: [URL], options: ReelOptions, place: ReelPlace, at date: Date = .now, timeZone: TimeZone = .current, seams: Seams = Seams(),
                     progress: @escaping (Int, Int) -> Bool = { _, _ in true }) async -> Result<Made, Problem> {
        guard finals.count >= 2, let first = finals.first else { return .failure(.failed(ReelWords.needsTwo)) }
        // Never read one that is only in iCloud: that would wait for a download in the middle of the reel.
        let away = finals.filter(seams.isInICloud).count
        guard away == 0 else { return .failure(.failed(ReelWords.inICloud(away, of: finals.count))) }
        guard let firstSize = CollageFiles.uprightSize(first) else { return .failure(.failed("\(first.lastPathComponent) could not be read.")) }
        let folder: URL
        switch place.folder() {
        case let .success(url): folder = url
        case let .failure(refusal): return .failure(.failed(refusal.reason))
        }
        // Asked before anything is drawn, so a finished reel is never lost to it.
        guard seams.renamesExclusively(folder) else { return .failure(.failed(ReelWords.noExclusiveRename)) }
        let target = folder.appending(path: name(at: date, timeZone: timeZone))
        let temp = temp(for: target, seams: seams)
        var writer: TrailVideo.Writer?
        var published = false
        // Only ever this run's own temp, by its own name.
        defer { if !published, FileManager.default.fileExists(atPath: temp.path) { try? FileManager.default.removeItem(at: temp) } }

        let timing = ReelTiming(photos: finals.count, options: options)
        var (dissolves, unmeasured) = (0, 0)
        do {
            let size = options.shape.size(first: firstSize)
            let morph = try ReelMorph(width: size.width, height: size.height, sight: seams.sight)
            try morph.prepare()
            func photo(_ index: Int) throws -> ReelMorph.Picture {
                try autoreleasepool {
                    let url = finals[index]
                    guard let shape = CollageFiles.uprightSize(url), let image = CollageFiles.decode(url, longEdge: decodeEdge(shape, for: size, fit: options.fit)) else {
                        throw Problem.failed("\(url.lastPathComponent) could not be read.")
                    }
                    return try morph.picture(image, fit: options.fit, white: options.whiteBackground)
                }
            }
            // Only the photo shown and the one after it are held.
            var (now, next): (ReelMorph.Picture, ReelMorph.Picture?) = (try photo(0), nil)
            var at = 0
            var change: ReelMorph.Change?
            var still: CVPixelBuffer?
            let video = try TrailVideo.Writer(url: temp, width: size.width, height: size.height, fps: ReelTiming.fps, reel: true)
            writer = video
            for index in 0..<timing.total {
                guard progress(index, timing.total) else { throw Problem.cancelled }
                let frame = timing.frame(index)
                if case let .still(shown) = frame, shown != at {
                    now = try next ?? photo(shown)
                    (at, next, change, still) = (shown, nil, nil, nil)
                }
                let buffer: CVPixelBuffer = try autoreleasepool {
                    switch frame {
                    case .still:
                        if let still { return still }
                        let made = try video.buffer()
                        try morph.draw(now, now, nil, at: 0, into: made)
                        still = made
                        return made
                    case let .morph(from, t):
                        let after = try next ?? photo(from + 1)
                        let how = change ?? morph.change(from: now, to: after)
                        if change == nil, how.isDissolve { if how.failed { unmeasured += 1 } else { dissolves += 1 } }
                        (next, change) = (after, how)
                        let made = try video.buffer()
                        try morph.draw(now, after, how, at: Float(ReelTiming.eased(t)), into: made)
                        return made
                    }
                }
                try await video.append(buffer, frame: index)
            }
            guard progress(timing.total, timing.total) else { throw Problem.cancelled }
            try await video.finish(frames: timing.total)
            // Once more: closing the file takes a moment, and a Cancel in it is still a Cancel.
            guard progress(timing.total, timing.total) else { throw Problem.cancelled }
        } catch {
            writer?.abandon()
            return .failure(error as? Problem ?? .failed("The reel could not be made: \(error.localizedDescription)"))
        }
        // Looked at again: the folder may have gone, or become a link, while the reel was being made.
        if case let .failure(refusal) = place.folder() { return .failure(.failed(refusal.reason)) }
        // Noted as LightTable's own before it has its name, so no look at the folder comes between: it is then listed only
        // once a backup is about to copy it, and one he deletes before that is not missed. If it can't be noted it is
        // registered as any video is. The rename keeps the size and time it is known by.
        let expected = ExportWriteGuard.freeTarget(for: target) ?? target
        func note(_ file: URL, as name: String) { try? VideosIndex.noteMade(file, as: name, in: place.shootFolder, photoshoot: place.record.id) }
        note(temp, as: expected.lastPathComponent)
        switch ExportWriteGuard.publish(temp, as: target) {
        case let .success(url):
            published = true
            unhide(url)
            if url.lastPathComponent != expected.lastPathComponent { note(url, as: url.lastPathComponent) }
            return .success(Made(url: url, changes: finals.count - 1, dissolves: dissolves, unmeasured: unmeasured))
        case let .failure(refusal): return .failure(.failed(refusal.message))
        }
    }

    /// The long edge a photo is decoded at: enough to cover the frame (or fit in it), and no more.
    static func decodeEdge(_ photo: CGSize, for frame: (width: Int, height: Int), fit: Bool) -> Int {
        let across = CGFloat(frame.width) / photo.width, down = CGFloat(frame.height) / photo.height
        let scale = min(1, fit ? min(across, down) : max(across, down))
        return min(CollageFiles.sourceLongEdge, max(1, Int((max(photo.width, photo.height) * scale).rounded(.up))))
    }

    /// For a reel whose temp had to be beside it: iCloud Drive can mark a file hidden in Finder when it saw its dot-named
    /// temp first (EXPORT-HIDDEN). Taken off the reel just made, and nothing else.
    static func unhide(_ reel: URL) {
        var info = stat()
        guard lstat(reel.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_flags & UInt32(UF_HIDDEN) != 0 else { return }
        lchflags(reel.path, info.st_flags & ~UInt32(UF_HIDDEN))
    }
}

/// One reel at a time, for its sheet (ReelSheet): the order and options, progress with Cancel, then the file or why not.
@MainActor
@Observable
final class ReelRun {
    static let shared = ReelRun()

    struct State: Equatable {
        var total = 0
        var done = 0
        var finished = false
        var made: ReelVideo.Made?
        var problem: String?
    }

    /// The finals waiting for the sheet, in the reel's order; empty when none is asked.
    var order: [URL] = []
    var options = ReelOptions()
    private(set) var place: ReelPlace?
    private(set) var state: State?
    @ObservationIgnored private var cancel = IngestCancel()

    var isRunning: Bool { state.map { !$0.finished } ?? false }
    var isShown: Bool { !order.isEmpty || state != nil }
    var length: Double { Double(ReelTiming(photos: order.count, options: options).total) / Double(ReelTiming.fps) }

    func ask(_ finals: [URL], place: ReelPlace) {
        guard !isRunning, finals.count >= 2 else { return }
        (order, self.place, state) = (finals, place, nil)
    }

    func move(from: IndexSet, to: Int) {
        let moved = from.map { order[$0] }
        var rest = order.enumerated().filter { !from.contains($0.offset) }.map(\.element)
        rest.insert(contentsOf: moved, at: to - from.count { $0 < to })
        order = rest
    }

    func stop() { cancel.cancel() }

    func dismiss() {
        guard !isRunning else { return }
        (order, place, state) = ([], nil, nil)
    }

    @discardableResult
    func start(seams: ReelVideo.Seams = ReelVideo.Seams()) async -> ReelVideo.Made? {
        guard !isRunning, let place, order.count >= 2 else { return nil }
        cancel = IngestCancel()
        let (cancel, finals, options) = (self.cancel, order, self.options)
        state = State()
        let result = await ReelVideo.make(finals, options: options, place: place, seams: seams) { [weak self] done, total in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                self.state?.done = done
                self.state?.total = total
            }
            return !cancel.isCancelled
        }
        switch result {
        case let .success(made):
            state?.made = made
            // iCloud Drive sets its mark a little after the rename, so the reel is looked at once more.
            Task.detached(priority: .utility) {
                try? await Task.sleep(for: .seconds(10))
                ReelVideo.unhide(made.url)
            }
        case let .failure(problem): state?.problem = problem.words
        }
        state?.finished = true
        return state?.made
    }
}
