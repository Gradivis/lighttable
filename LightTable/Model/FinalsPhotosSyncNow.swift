//
//  FinalsPhotosSyncNow.swift
//  LightTable
//
//  OPEN1 (8): File › Sync Finals to Photos Now runs the finals-to-Photos sync (a separate tool, not part of
//  LightTable; the menu item shows only when it is installed) at once through its installed launcher with `--now`: no settle wait, and the
//  day's pending Photos deletions are asked straight away. Run as LightTable's child, the PhotoKit confirm can show
//  (under launchd it timed out). The job's last stdout line is a JSON summary, said here in one alert. LightTable only
//  starts the launcher; it never loads, unloads or changes the launchd job.
//

import Foundation
import Observation

@MainActor
@Observable
final class FinalsPhotosSyncNow {
    static let shared = FinalsPhotosSyncNow()
    static let menuItem = "Sync Finals to Photos Now"
    static let runningMenuItem = "Syncing Finals to Photos\u{2026}"
    static let stillRunning = "Sync Finals to Photos Now is still running (Photos may be asking you to confirm removals). Its result shows here when it ends."
    /// The job's own confirm window (15 minutes, DELETE_TIMEOUT) and five minutes of imports either side.
    static let defaultTimeout: Duration = .seconds(1200)
    static let title = "Finals to Photos"
    static let defaultLauncher = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Application Support/FinalsPhotosSync/FinalsPhotosSync")
    nonisolated static let log = "~/Library/Logs/FinalsPhotosSync/sync.log"

    private(set) var running = false
    @ObservationIgnored let launcher: URL
    @ObservationIgnored let timeout: Duration

    init(launcher: URL = FinalsPhotosSyncNow.defaultLauncher, timeout: Duration = FinalsPhotosSyncNow.defaultTimeout) {
        self.launcher = launcher
        self.timeout = timeout
    }

    /// Its launcher is there: without it the menu has no item for it.
    var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: launcher.path) }

    var menuTitle: String { running ? Self.runningMenuItem : Self.menuItem }

    /// The job's summary line (finals_photos_sync.py `summary`).
    struct Summary: Decodable, Equatable {
        var imported: Int?
        var failed: Int?
        var settling: Int?
        var deleted: Int?
        var batch: String?
        var busy: Bool?
        var error: String?
        var inICloud: Int?

        enum CodingKeys: String, CodingKey {
            case imported, failed, settling, deleted, batch, busy, error
            case inICloud = "in_icloud"
        }
    }

    /// Runs the job once and returns what to tell him (a second ask while it runs says so).
    func run() async -> String {
        guard !running else { return Self.stillRunning }
        guard FileManager.default.isExecutableFile(atPath: launcher.path) else { return Self.notInstalled(launcher) }
        running = true
        defer { running = false }
        let launcher = launcher
        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        let (status, output, timedOut) = await Task.detached(priority: .userInitiated) { Self.launch(launcher, timeout: seconds) }.value
        if timedOut { return Self.timedOut(seconds) }
        return Self.message(status: status, output: output)
    }

    nonisolated static func timedOut(_ seconds: Double) -> String {
        "Sync Finals to Photos Now was stopped after \(Int(seconds / 60)) minutes without finishing. What it imported stays imported; anything left is picked up by the next run. Its log is \(log)."
    }

    nonisolated private static func launch(_ launcher: URL, timeout: Double) -> (Int32, String, Bool) {
        let process = Process()
        process.executableURL = launcher
        process.arguments = ["--now"]
        var environment = ProcessInfo.processInfo.environment
        environment["FPS_SETTLE_SECONDS"] = "0"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, "", false) }
        let stopped = Stopped()
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            guard process.isRunning else { return }
            stopped.set()
            process.terminate()
        }
        // Read as it comes, not to end of file: a stopped launcher's python child still holds the pipe open.
        let reader = pipe.fileHandleForReading
        let collected = Collected()
        reader.readabilityHandler = { collected.append($0.availableData) }
        process.waitUntilExit()
        reader.readabilityHandler = nil
        if !stopped.value { collected.append(reader.readDataToEndOfFile()) }
        return (process.terminationStatus, String(decoding: collected.data, as: UTF8.self), stopped.value)
    }

    static func notInstalled(_ launcher: URL) -> String {
        "The Finals to Photos sync is not installed (\(launcher.path) is missing), so nothing was done. It is a separate tool, not part of LightTable."
    }

    /// What the alert says for the job's exit status and output.
    nonisolated static func message(status: Int32, output: String) -> String {
        guard let line = output.split(separator: "\n").last(where: { $0.hasPrefix("{") }),
              let summary = try? JSONDecoder().decode(Summary.self, from: Data(line.utf8)) else {
            return "The Finals to Photos sync ended without a result (exit \(status)). Its log is \(log)."
        }
        if summary.busy == true { return "The scheduled Finals to Photos sync is running now. Try again in a minute; nothing else was done." }
        let counts = "\(count(summary.imported ?? 0, "final")) imported into Photos, \(summary.failed ?? 0) failed."
        if let error = summary.error { return "\(error). \(counts)" }
        var parts = [counts]
        if let deleted = summary.deleted, deleted > 0 { parts.append("\(count(deleted, "replaced or deleted final")) removed from Photos.") }
        if let batch = summary.batch, let said = batchWords(batch) { parts.append(said) }
        if let settling = summary.settling, settling > 0 { parts.append("\(count(settling, "file")) still being written.") }
        if let cloud = summary.inICloud, cloud > 0 { parts.append("\(count(cloud, "file")) still downloading from iCloud.") }
        return parts.joined(separator: " ")
    }

    /// The deletion batch's outcome (finals_photos_sync.py `report["batch"]`) in words; nil when there is nothing to say.
    nonisolated static func batchWords(_ batch: String) -> String? {
        switch batch {
        case "", "done", "nothing to delete", "not due": nil
        case "confirm timed out, kept": "The Photos removal question was not answered within 15 minutes, so those finals stay in Photos until the next Sync Now."
        case "declined or not allowed, kept": "The Photos removals were declined or not allowed, so those finals stay in Photos until the next Sync Now."
        case "no result, kept": "The Photos removals gave no result, so those finals stay in Photos until the next Sync Now."
        case "skipped, a Finals folder cannot be read": "No Photos removals were asked: a Finals folder cannot be read, so nothing could be counted as gone."
        default: "Photos removals: \(batch)."
        }
    }

    nonisolated private static func count(_ n: Int, _ noun: String) -> String { n == 1 ? "1 \(noun)" : "\(n) \(noun)s" }
}

/// Whether the timeout stopped the child (set on another queue).
private final class Stopped: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    func set() { lock.withLock { stopped = true } }
    var value: Bool { lock.withLock { stopped } }
}

private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()
    func append(_ more: Data) { lock.withLock { bytes.append(more) } }
    var data: Data { lock.withLock { bytes } }
}
