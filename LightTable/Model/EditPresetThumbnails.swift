//
//  EditPresetThumbnails.swift
//  LightTable
//
//  UI-4: the Presets strip's thumbnails, each the current photo with one preset on it at 100 percent, rendered small and
//  only when a thumbnail scrolls into view. One render is in flight at a time, newest ask first, and none while a slider
//  moves or the panel is asking the session for something, so the editor's own pictures are never held up. The engine
//  render is awaited off the main thread; only the small picture is turned into an NSImage here. Nothing is written.
//  OPEN1: a thumbnail is made once for the photo (its first load) and again only when the
//  photo's Exposure changes; a crop or any other edit leaves it as it is, so the list no longer follows the crop.
//

import AppKit
import Foundation
import LightTableKit
import Observation

@MainActor
@Observable
final class EditPresetThumbnails {
    static let edge = 192
    static let maxEntries = 80
    static let retry: Duration = .milliseconds(300)

    struct Entry {
        var picture: NSImage
        var original: String
        var exposure: Double?
        var stamp: Double
    }

    private(set) var entries: [String: Entry] = [:]

    @ObservationIgnored var produce: EditPresetPreview.Produce?
    @ObservationIgnored var isBusy: () -> Bool = { false }
    @ObservationIgnored private var order: [String] = []
    @ObservationIgnored private var wanted: [(preset: EditPreset, session: EditSession)] = []
    @ObservationIgnored private var pump: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    /// The picture for a preset, if one has been made for this photo.
    func picture(for preset: EditPreset, original: URL) -> NSImage? {
        entries[preset.id].flatMap { $0.original == original.path ? $0.picture : nil }
    }

    /// A thumbnail is on screen: make its picture unless one for these very edits is already kept.
    func want(_ preset: EditPreset, session: EditSession) {
        guard produce != nil else { return }
        if let kept = entries[preset.id], isCurrent(kept, preset: preset, session: session) { return }
        wanted.removeAll { $0.preset.id == preset.id }
        wanted.append((preset, session))
        if pump == nil { pump = Task { await drain() } }
    }

    /// The panel left the photo, closed, or the preset list was read again.
    func reset() {
        generation &+= 1
        pump = nil
        wanted = []
        entries = [:]
        order = []
    }

    func settle() async { await pump?.value }

    private func isCurrent(_ entry: Entry, preset: EditPreset, session: EditSession) -> Bool {
        entry.original == session.original.path && entry.exposure == Self.exposure(of: session) && entry.stamp == Self.stamp(of: preset)
    }

    static let exposureControl = "light.exposure"

    /// The photo's Exposure as the editor shows it (nil: at its default). The only edit a thumbnail follows.
    static func exposure(of session: EditSession) -> Double? {
        session.edits.overrides[exposureControl] ?? session.edits.base[exposureControl]
    }

    /// What a thumbnail is made again for: another photo or another Exposure.
    static func renderKey(of session: EditSession) -> String {
        let exposureText = exposure(of: session).map { String($0) } ?? "-"
        return "\(session.original.path)#\(exposureText)"
    }

    private static func stamp(of preset: EditPreset) -> Double {
        (try? preset.file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
    }

    /// One render at a time, the thumbnail that came into view last first.
    private func drain() async {
        let mine = generation
        while mine == generation, let ask = wanted.last {
            let session = ask.session
            guard !session.interacting, !session.stepHeld, !isBusy() else {
                try? await Task.sleep(for: Self.retry)
                continue
            }
            wanted.removeLast()
            let exposure = Self.exposure(of: session)
            let stamp = Self.stamp(of: ask.preset)
            guard let produce, let made = await produce(session, ask.preset, EditPresetPanel.defaultAmount),
                  mine == generation, Self.exposure(of: session) == exposure,
                  let cg = EditPanel.image(made) else { continue }
            let picture = NSImage(cgImage: cg, size: NSSize(width: made.width, height: made.height))
            if entries[ask.preset.id] == nil { order.append(ask.preset.id) }
            entries[ask.preset.id] = Entry(picture: picture, original: session.original.path, exposure: exposure, stamp: stamp)
            while order.count > Self.maxEntries { entries[order.removeFirst()] = nil }
        }
        if mine == generation { pump = nil }
    }
}
