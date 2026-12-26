//
//  CropSuggestionLedger.swift
//  LightTable
//
//  OPEN1: a photo's crop suggestions (the suggested crop and Level) are shown once per photo,
//  ever. The first time the crop tool draws one for a photo, the photo goes in the ledger. Its pills stay up for that
//  viewing: accepting or dismissing one takes only that one, and his own edit takes only its pill (a crop drag, an
//  aspect or swap the crop pill; a level drag the Level pill); accepting a suggestion, the Straighten slider and Auto
//  take nothing. The viewing ends when the photo changes, the crop tool closes or the editor is left, and nothing
//  (a return, a duplicate version, undo, a relaunch) draws them for that photo again.
//
//  The ledger is its own file beside preferences.json, one photo path a line, appended (never a preferences.json
//  rewrite); a second LightTable's lines are read in before each append and when the crop tool opens. On first use it
//  takes in `ui.cropDismissals` (both shapes earlier builds wrote) and leaves that key as it is. The key is the
//  photo's standardised path: a Relocate or Migrate Originals shows each photo's suggestions once more.
//

import CoreGraphics
import Darwin
import Foundation
import LightTableKit
import Observation

@MainActor
@Observable
final class CropSuggestionLedger {
    static let fileName = "crop-suggestions-shown.txt"
    static let shared = CropSuggestionLedger(
        file: PreferencesStore.shared.url?.deletingLastPathComponent().appending(path: fileName),
        legacy: { UISettings.string(UISettings.cropDismissalsKey, in: .shared) })

    enum Kind: String { case crop, level }

    /// Every photo a suggestion has been drawn for (its standardised path).
    @ObservationIgnored private var seen: Set<String> = []
    /// The one viewing drawing suggestions now: its photo and the pills still up.
    private var current: (path: String, kinds: Set<Kind>)?
    @ObservationIgnored private let file: URL?
    /// How much of the file has been read, so another LightTable's lines are read in from there.
    @ObservationIgnored private var readTo: UInt64 = 0

    /// `file`: the ledger, nil for this run only. `legacy`: `ui.cropDismissals`, taken in when the file is first made.
    init(file: URL?, legacy: () -> String? = { nil }) {
        self.file = file
        guard let file else { return }
        if !FileManager.default.fileExists(atPath: file.path), let old = legacy() {
            let paths = Self.paths(old)
            if !paths.isEmpty { try? Data(paths.sorted().map { $0 + "\n" }.joined().utf8).write(to: file, options: .withoutOverwriting) }
        }
        refresh()
    }

    /// `ui.cropDismissals` as either earlier build wrote it: a JSON object of dismissed paths, or a path a line.
    nonisolated static func paths(_ text: String) -> Set<String> {
        if text.hasPrefix("{") {
            let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
            return Set((object ?? [:]).keys)
        }
        return Set(text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init))
    }

    private static func key(_ photo: URL) -> String { photo.standardizedFileURL.path }

    /// Reads in lines added since the last read (another LightTable's, or a file made afresh).
    func refresh() {
        guard let file, let handle = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        if size < readTo { readTo = 0 }
        guard size > readTo, (try? handle.seek(toOffset: readTo)) != nil, let data = try? handle.readToEnd() else { return }
        // Only whole lines; a line being written by the other LightTable is read next time.
        guard let end = data.lastIndex(of: UInt8(ascii: "\n")) else { return }
        let lines = data[data.startIndex...end]
        seen.formUnion(String(decoding: lines, as: UTF8.self).split(separator: "\n").map(String.init))
        readTo += UInt64(lines.count)
    }

    /// Whether this kind of suggestion may be drawn for the photo: the viewing drawing them keeps the pills still up; a
    /// photo never shown one may; anything else may not.
    func shows(_ kind: Kind, for photo: URL) -> Bool {
        let key = Self.key(photo)
        if let current, current.path == key { return current.kinds.contains(kind) }
        return !seen.contains(key)
    }

    /// These suggestions are drawn for the photo: the first time, it goes in the ledger (one line appended) and this
    /// becomes the viewing drawing them. A photo already in the ledger changes nothing.
    func shown(_ kinds: Set<Kind>, for photo: URL) {
        let key = Self.key(photo)
        guard !kinds.isEmpty, current?.path != key else { return }
        refresh()
        guard !seen.contains(key) else { return }
        seen.insert(key)
        current = (key, kinds)
        append(key)
    }

    /// One write with O_APPEND, so a second LightTable's line is never overwritten; a line left without its end (a
    /// write cut short) gets one first, so it can never swallow this one.
    private func append(_ key: String) {
        guard let file else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = Darwin.open(file.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard fd >= 0 else { return }
        defer { Darwin.close(fd) }
        var line = key + "\n"
        if Self.lastByte(of: file).map({ $0 != UInt8(ascii: "\n") }) == true { line = "\n" + line }
        let bytes = Array(line.utf8)
        _ = bytes.withUnsafeBufferPointer { Darwin.write(fd, $0.baseAddress, $0.count) }
        refresh()
    }

    nonisolated private static func lastByte(of file: URL) -> UInt8? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > 0, (try? handle.seek(toOffset: size - 1)) != nil else { return nil }
        return (try? handle.read(upToCount: 1))?.first
    }

    // MARK: What counts as his own edit (CropOverlay)

    /// A drag shorter than this (points) is a click: it takes no pill.
    nonisolated static let editDistance: CGFloat = 3

    /// A crop or level drag from `start` to `end` that changed something, not a click.
    nonisolated static func isEdit(from start: CGPoint, to end: CGPoint) -> Bool {
        hypot(end.x - start.x, end.y - start.y) >= editDistance
    }

    /// Picking the shape already chosen changes nothing, so it takes no pill.
    nonisolated static func isEdit(picking shape: CropShape, lock: (w: Int, h: Int)?) -> Bool { !shape.isShown(for: lock) }

    /// Accepted, dismissed, or his own edit of that kind: that pill goes for good.
    func done(_ kind: Kind, for photo: URL) {
        guard var now = current, now.path == Self.key(photo) else { return }
        now.kinds.remove(kind)
        current = now
    }

    /// The photo changed, the crop tool closed or the editor was left: nothing is drawn for that photo again.
    /// `keeping`: the photo the crop tool is open on now, whose viewing may already have begun.
    func endViewing(keeping photo: URL? = nil) {
        if let photo, current?.path == Self.key(photo) { return }
        current = nil
    }

    func hasBeenShown(_ photo: URL) -> Bool { seen.contains(Self.key(photo)) }
}
