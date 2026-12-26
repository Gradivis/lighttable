//
//  FileReads.swift
//  LightTable
//
//  Alpha 53: every JSON record LightTable reads (picks.json, photoshoot.json, client.json,
//  documents.json, gallery.json and the rest) notes here on entry, before any coordinator is asked (review fix 8), as do
//  `JSONFile.read`, `JSONFile.isBlank` and the gallery's own reader. Debug builds record the ones made on the main
//  thread; the app never acts on it; the tests read it to prove that opening a photoshoot, switching Originals | Finals,
//  redrawing, launch and coming to the front never block on a file.
//

import Foundation

enum FileReads {
    #if DEBUG
    /// The tests' hold on a read in flight (any thread), to send something else in while it waits.
    nonisolated(unsafe) static var hold: ((URL) -> Void)?
    private static let lock = NSLock()
    nonisolated(unsafe) private static var mainThread: [String] = []
    #endif

    /// Called on entry to every JSON read, before any coordinator is asked, so a read that waits, fails or times out
    /// is counted too. Review fix 8: recorded in Debug builds only (the tests), so the shipping app keeps no list.
    static func note(_ url: URL) {
        #if DEBUG
        hold?(url)
        guard Thread.isMainThread else { return }
        lock.lock()
        mainThread.append(plain(url))
        // A Debug app left running keeps only the latest, never a list without end.
        if mainThread.count > 10_000 { mainThread.removeFirst(5_000) }
        lock.unlock()
        #endif
    }

    #if DEBUG
    /// The path without /private in front, so /private/var and /var compare alike whether or not the file exists.
    private static func plain(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        return path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
    }

    /// The paths read on the main thread since the last call, under `folder` (other tests' files are left out).
    static func takeMainThreadReads(under folder: URL) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        let prefix = plain(folder)
        let mine = mainThread.filter { $0.hasPrefix(prefix) }
        mainThread.removeAll { $0.hasPrefix(prefix) }
        return mine
    }
    #endif
}
