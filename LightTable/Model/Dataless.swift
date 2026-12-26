//
//  Dataless.swift
//  LightTable
//
//  Alpha 55: record files iCloud has evicted. On macOS 14 and later an evicted file stays
//  at its own path, dataless (`SF_DATALESS`); reading it waits for its download on whatever thread asks. So no record
//  reader reads a dataless file on its own thread: iCloud is asked to bring it back each time it is found evicted, and
//  one background coordinated read per file waits for it (a coordinated read, and reading its first byte, both make
//  the File Provider download it), with a long timeout. Meanwhile the screens say it is still downloading, never that
//  the record is empty. When it has come down, `JSONFile.downloaded` is posted (the file's URL as its object) and a
//  library that reads that file reads its records again.
//

import Foundation

/// The tests' stand-in (`pretend`, `download`) is a set of exact paths behind a lock, so it never reaches a test that
/// did not name the file, even with tests running side by side. A probe of a test's own (`init(wait:ask:timeout:)`)
/// runs the real queue with a stand-in wait and a stand-in ask.
final class DatalessProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var pretended: Set<String> = []
    private var waiting: Set<String> = []
    private var asking: Set<String> = []
    private var asked: [String: Int] = [:]
    /// The background reads waiting for downloads: at most four at once, so a photoshoot of evicted files never ties up
    /// every thread.
    private let waits: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 4
        q.qualityOfService = .utility
        return q
    }()
    /// Review fix: the asks have a queue of their own, so four stuck waits never hold them up, and a path already being
    /// asked for is not asked for again until that ask has run.
    private let asks: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .utility
        return q
    }()
    /// How long one background read waits for iCloud before giving up; the next refresh starts another.
    let timeout: TimeInterval
    private let waitForDownload: (URL, TimeInterval) -> Void
    private let requestDownload: (URL) -> Void

    init(wait: @escaping (URL, TimeInterval) -> Void = DatalessProbe.coordinatedRead,
         ask: @escaping (URL) -> Void = DatalessProbe.askICloud, timeout: TimeInterval = 600) {
        waitForDownload = wait
        requestDownload = ask
        self.timeout = timeout
    }

    /// A coordinated read that also reads the first byte, cancelled after `timeout` if it has not begun.
    static func coordinatedRead(_ url: URL, timeout: TimeInterval) {
        let coordinator = NSFileCoordinator()
        let timer = DispatchWorkItem { coordinator.cancel() }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: timer)
        var error: NSError?
        coordinator.coordinate(readingItemAt: url, options: [], error: &error) { url in
            _ = try? FileHandle(forReadingFrom: url).read(upToCount: 1)
        }
        timer.cancel()
    }

    /// Only an iCloud item is asked for (a Dropbox folder or an external drive never is); errors are ignored.
    static func askICloud(_ url: URL) {
        if FileManager.default.isUbiquitousItem(at: url) { try? FileManager.default.startDownloadingUbiquitousItem(at: url) }
    }

    private static func key(_ url: URL) -> String { url.standardizedFileURL.path }

    func isDataless(_ url: URL) -> Bool {
        let stood = lock.withLock { pretended.contains(Self.key(url)) }
        return stood || JSONFile.isDataless(url)
    }

    /// Asks iCloud for the file (unless an ask is already queued) and starts a background read waiting for it unless one
    /// already is. Never blocks the caller.
    func ask(_ url: URL) {
        let key = Self.key(url)
        let (startWait, startAsk, stood) = lock.withLock { () -> (Bool, Bool, Bool) in
            asked[key, default: 0] += 1
            let stood = pretended.contains(key)
            return (waiting.insert(key).inserted, !stood && asking.insert(key).inserted, stood)
        }
        if startAsk {
            asks.addOperation { [self] in
                requestDownload(url)
                _ = lock.withLock { asking.remove(key) }
            }
        }
        // The shared stand-in's download is finished by the test (`download`), never by reading the local file.
        guard startWait, !stood else { return }
        waits.addOperation { [self] in
            waitForDownload(url, timeout)
            finished(url)
        }
    }

    /// The wait for `url` is over: announced when the file is now on this Mac, else the next refresh asks again.
    private func finished(_ url: URL) {
        _ = lock.withLock { waiting.remove(Self.key(url)) }
        guard !isEvicted(url) else { return }
        forget(url)
        DispatchQueue.main.async { NotificationCenter.default.post(name: JSONFile.downloaded, object: url) }
    }

    private func isEvicted(_ url: URL) -> Bool { self === JSONFile.datalessProbe ? JSONFile.isEvicted(url) : isDataless(url) }

    /// The file is local again: no longer counted as asked for, so a later eviction starts afresh.
    func forget(_ url: URL) {
        let key = Self.key(url)
        lock.withLock { if asked[key] != nil { asked[key] = nil } }
    }

    // MARK: The tests' stand-in

    /// These files now count as dataless (evicted in place), as macOS 26 leaves them.
    func pretend(_ urls: [URL]) { lock.withLock { pretended.formUnion(urls.map(Self.key)) } }

    /// The download a background read waits for has finished: the file is local again. For the shared probe the wait is
    /// the test's; for a probe of a test's own, the real wait (its stand-in) ends by itself.
    func download(_ url: URL) {
        let key = Self.key(url)
        let waited = lock.withLock { () -> Bool in
            pretended.remove(key)
            return waiting.contains(key)
        }
        guard self === JSONFile.datalessProbe else { return }
        if waited { finished(url) } else { forget(url) }
    }

    /// How many times iCloud was asked for `url` since it was last local.
    func asks(_ url: URL) -> Int { lock.withLock { asked[Self.key(url)] ?? 0 } }

    /// Whether a background read is waiting for `url` now.
    func isWaiting(_ url: URL) -> Bool { lock.withLock { waiting.contains(Self.key(url)) } }
}
