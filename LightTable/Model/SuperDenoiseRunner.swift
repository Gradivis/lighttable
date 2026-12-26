//
//  SuperDenoiseRunner.swift
//  LightTable
//
//  Slice RF1: runs Super Denoise (no UI yet). One run at a time: RawForge to a hidden temporary DNG beside the RAW,
//  then finish_dng.py to a second one, moved into place as `<name>.superdenoise.dng`; the temporaries go to the
//  Trash, never deleted outright. The processes start through SuperDenoiseLauncher, so tests run a fake.
//  DENOISE-EXPORT: the editor's row and the exports share one runner. A job asked for while another runs waits its turn;
//  the same photo asked for twice is one job, which stops only when everyone who asked for it has cancelled.
//

import Foundation
import ImageIO
import LightTableKit

/// How a finished child process ended.
struct SuperDenoiseExit: Equatable, Sendable {
    var status: Int32
    var standardOutput: String = ""
    /// The last few kilobytes of stderr, for an error message.
    var standardErrorTail: String = ""
}

/// Starts one child process and waits for it. `standardError` is called with each piece of stderr as it arrives.
/// Cancelling the calling task must stop the process and then throw CancellationError.
protocol SuperDenoiseLauncher: Sendable {
    func run(_ command: SuperDenoiseCommand, standardError: @escaping @Sendable (String) -> Void) async throws -> SuperDenoiseExit
}

struct SuperDenoiseProgress: Equatable, Sendable {
    enum Phase: String, Sendable {
        case settingUp = "Setting up"
        case denoising = "Denoising"
        case finishing = "Finishing"
    }
    var phase: Phase
    /// The whole job, 0...1; nil for an indeterminate bar.
    var fraction: Double?
    var text: String { phase.rawValue }
}

enum SuperDenoiseError: Error, Equatable, LocalizedError {
    case pythonMissing
    case notSetUp
    case scriptMissing
    case unsupportedPhoto(String)
    case wrongVersion(String?)
    /// `detail` is the child's stderr tail, often a Python traceback: it goes to the log, never on screen.
    case failed(step: String, status: Int32, detail: String)

    var errorDescription: String? {
        switch self {
        case .pythonMissing: return "Neural Denoise needs Python 3.11 or 3.12 (brew install python@3.12)."
        case .notSetUp: return "Neural Denoise is not set up yet."
        case .scriptMissing: return "Neural Denoise's finishing script is missing from the app."
        case .unsupportedPhoto(let detail): return SuperDenoiseFailureWords.unsupported(detail)
        case .wrongVersion(let found): return "Neural Denoise found RawForge \(found ?? "unknown"), not \(SuperDenoiseSetup.rawForgeVersion)."
        case let .failed(step, _, detail): return SuperDenoiseFailureWords.message(step: step, detail: detail)
        }
    }
}

/// Short plain words for a failed child process. The full stderr is kept in the Neural Denoise log instead.
enum SuperDenoiseFailureWords {
    static let logName = "neural-denoise.log"
    static let seeLog = "The details are in the Neural Denoise log."

    static func logHelp(_ log: URL) -> String { "Neural Denoise log: \((log.path as NSString).abbreviatingWithTildeInPath)" }

    /// Known causes first, by what the child said; otherwise which step failed.
    static func message(step: String, detail: String) -> String {
        let said = detail.lowercased()
        func heard(_ any: String...) -> Bool { any.contains { said.contains($0.lowercased()) } }
        if heard("Unsupported Bayer pattern") { return "Neural Denoise does not support this camera's sensor." }
        if heard("MemoryError", "out of memory", "Cannot allocate memory", "bad_alloc") {
            return "Neural Denoise ran out of memory. Close other apps and try again."
        }
        if heard("No space left on device") { return "There is not enough disk space for Neural Denoise." }
        if heard("Failed to download model", "ConnectionError", "NameResolutionError", "Max retries exceeded",
                 "Temporary failure in name resolution", "Could not find a version that satisfies") {
            return "Neural Denoise could not download what it needs. Check the internet connection and try again."
        }
        if heard("not verified") { return "Neural Denoise's model failed its check. Try again to download it afresh." }
        if heard("LibRawFileUnsupportedError", "LibRawIOError", "Unsupported file format", "LibRawDataError") {
            return "Neural Denoise cannot read this RAW file."
        }
        if step.hasPrefix("setting up") { return "Neural Denoise could not be set up. " + seeLog }
        return "Neural Denoise failed while \(step). " + seeLog
    }

    /// The finishing script's own one-line reason, without its "unsupported:" prefix; never a traceback.
    static func unsupported(_ detail: String) -> String {
        let line = detail.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        let reason = line.hasPrefix("unsupported: ") ? String(line.dropFirst("unsupported: ".count)) : line
        guard !reason.isEmpty, !detail.contains("Traceback") else { return "Neural Denoise cannot finish this photo." }
        return "Neural Denoise cannot finish this photo: \(reason)."
    }

    /// One log entry: when, which photo, the step and status, and everything the child said.
    static func entry(_ error: SuperDenoiseError, photo: URL?, now: Date = Date()) -> [String]? {
        let stamp = ISO8601DateFormatter().string(from: now)
        let name = photo?.path ?? "setup"
        switch error {
        case let .failed(step, status, detail):
            return ["\(stamp) \(name): failed while \(step) (status \(status))", detail, ""]
        case let .unsupportedPhoto(detail):
            return ["\(stamp) \(name): cannot finish this photo", detail, ""]
        default:
            return nil
        }
    }
}

actor SuperDenoiseRunner {
    typealias Progress = @Sendable (SuperDenoiseProgress) -> Void
    /// ND-TONE: writes the engine's DNG of a RAW (`raw`), with the colour the engine opens it with, to a new `target`.
    typealias ColourWriter = @Sendable (_ raw: URL, _ target: URL) async throws -> Void

    /// The app's engine writes it (`lt.cameraColourDng`).
    static let engineColour: ColourWriter = { raw, target in
        guard let engine = EmbeddedRenderEngine.shared else { throw RenderEngineError.other("The develop engine is not available.") }
        try await engine.writeCameraColourDng(of: raw, to: target)
    }

    /// Denoising is most of the work; finishing takes a second or two.
    static let denoiseShare = 0.95
    /// The finishing script's exit status for a photo it cannot finish (size or CFA layout differs).
    static let unsupportedStatus: Int32 = 3

    private let launcher: any SuperDenoiseLauncher
    private let venv: URL
    private let script: URL?
    private let python: @Sendable () -> URL?
    private let discard: @Sendable (URL) throws -> Void
    private let colour: ColourWriter
    /// Where a failure's full stderr goes (the panel shows only SuperDenoiseFailureWords).
    let log: URL

    /// One denoise (or the setup, with no photo), under way or waiting its turn. `waiting` are the callers it answers.
    private struct Job {
        let id = UUID()
        let photo: URL?
        let work: @Sendable (@escaping Progress) async throws -> URL
        let listeners = ProgressListeners()
        var waiting: [UUID: CheckedContinuation<URL, Error>] = [:]
        var task: Task<Void, Never>?
        /// Cancelled and tidying up: nobody new joins it.
        var stopping = false

        static func key(_ photo: URL?) -> String? { photo?.standardizedFileURL.path }
    }
    /// In the order asked; the first is the one under way.
    private var jobs: [Job] = []

    init(launcher: any SuperDenoiseLauncher = SuperDenoiseProcessLauncher(),
         configFolder: URL = EmbeddedRenderEngine.configFolder,
         script: URL? = SuperDenoisePaths.bundledScript,
         python: @escaping @Sendable () -> URL? = { SuperDenoiseSetup.findPython(path: ProcessInfo.processInfo.environment["PATH"]) },
         discard: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
         colour: @escaping ColourWriter = SuperDenoiseRunner.engineColour,
         log: URL? = nil) {
        self.launcher = launcher
        self.venv = SuperDenoisePaths.venv(in: configFolder)
        self.script = script
        self.python = python
        self.discard = discard
        self.colour = colour
        self.log = log ?? SuperDenoisePaths.rawForgeFolder(in: configFolder).appending(path: SuperDenoiseFailureWords.logName)
    }

    var isSetUp: Bool { SuperDenoiseSetup.isSetUp(venv: venv) }

    /// Makes the venv and installs the pinned RawForge, then checks the version installed.
    func setUp(progress: @escaping Progress = { _ in }) async throws {
        _ = try await queued(nil, progress: progress) { [launcher, venv, python] progress in
            guard let python = python() else { throw SuperDenoiseError.pythonMissing }
            try FileManager.default.createDirectory(at: venv.deletingLastPathComponent(), withIntermediateDirectories: true)
            var shown = 0.0
            for step in SuperDenoiseSetup.Step.allCases {
                progress(SuperDenoiseProgress(phase: .settingUp, fraction: shown))
                let exit = try await launcher.run(SuperDenoiseSetup.command(step, python: python, venv: venv)) { _ in }
                guard exit.status == 0 else {
                    throw SuperDenoiseError.failed(step: "setting up (\(step.rawValue))", status: exit.status, detail: exit.standardErrorTail)
                }
                if step == .checkVersion {
                    let found = SuperDenoiseSetup.version(fromPipShow: exit.standardOutput)
                    guard found == SuperDenoiseSetup.rawForgeVersion else { throw SuperDenoiseError.wrongVersion(found) }
                }
                shown += 1 / Double(SuperDenoiseSetup.Step.allCases.count)
            }
            progress(SuperDenoiseProgress(phase: .settingUp, fraction: 1))
            return venv
        }
    }

    /// Denoises `raw` once and returns `<name>.superdenoise.dng`; an existing one newer than the RAW is returned as it
    /// is. `size` is the visible sensor area, for a determinate bar; without it the bar is indeterminate.
    @discardableResult
    func run(raw: URL, quality: SuperDenoiseQuality = .light, size: (width: Int, height: Int)? = nil,
             progress: @escaping Progress = { _ in }) async throws -> URL {
        let derived = SuperDenoisePaths.derived(for: raw)
        if Self.isFresh(derived, for: raw) { return derived }
        guard let script, FileManager.default.fileExists(atPath: script.path) else { throw SuperDenoiseError.scriptMissing }
        guard isSetUp else {
            throw python() == nil ? SuperDenoiseError.pythonMissing : SuperDenoiseError.notSetUp
        }
        return try await denoiseOnce(raw: raw, script: script, quality: quality, size: size, progress: progress)
    }

    private func denoiseOnce(raw: URL, script: URL, quality: SuperDenoiseQuality, size: (width: Int, height: Int)?,
                             progress: @escaping Progress) async throws -> URL {
        let derived = SuperDenoisePaths.derived(for: raw)
        return try await queued(raw, progress: progress) { [launcher, venv, discard, colour] progress in
            // Made while this waited its turn.
            if Self.isFresh(derived, for: raw) { return derived }
            let id = UUID()
            let denoised = SuperDenoisePaths.temporary(for: raw, stage: "denoised", id: id)
            let reference = SuperDenoisePaths.temporary(for: raw, stage: "colour", id: id)
            let finished = SuperDenoisePaths.temporary(for: raw, stage: "finished", id: id)
            defer {
                for leftover in [denoised, reference, finished] where FileManager.default.fileExists(atPath: leftover.path) {
                    try? discard(leftover)
                }
            }
            var sensor = SuperDenoiseSensor.bayer
            if SuperDenoiseSensor.needsProbe(raw) {
                progress(SuperDenoiseProgress(phase: .denoising, fraction: nil))
                let probe = try await launcher.run(.probe(venv: venv, script: script, raw: raw)) { _ in }
                try Task.checkCancellation()
                if probe.status == Self.unsupportedStatus { throw SuperDenoiseError.unsupportedPhoto(probe.standardErrorTail) }
                guard probe.status == 0, let found = SuperDenoiseSensor(probeOutput: probe.standardOutput) else {
                    throw SuperDenoiseError.failed(step: "reading the photo", status: probe.status,
                                                   detail: probe.standardErrorTail.isEmpty ? probe.standardOutput : probe.standardErrorTail)
                }
                sensor = found
            }
            let expected = size.flatMap { SuperDenoiseTiles.expectedCount(width: $0.width, height: $0.height, sensor: sensor) }
            progress(SuperDenoiseProgress(phase: .denoising, fraction: expected == nil ? nil : 0))
            let heard = StderrTail()
            let command = SuperDenoiseCommand.denoise(venv: venv, raw: raw, output: denoised, quality: quality, sensor: sensor)
            let denoise = try await launcher.run(command) { piece in
                let count = SuperDenoiseTiles.lastCount(in: heard.append(piece))
                let fraction = SuperDenoiseTiles.fraction(count: count, expected: expected).map { $0 * Self.denoiseShare }
                progress(SuperDenoiseProgress(phase: .denoising, fraction: fraction))
            }
            try Task.checkCancellation()
            guard denoise.status == 0, FileManager.default.fileExists(atPath: denoised.path) else {
                throw SuperDenoiseError.failed(step: "denoising", status: denoise.status, detail: denoise.standardErrorTail)
            }
            progress(SuperDenoiseProgress(phase: .finishing, fraction: Self.denoiseShare))
            do {
                try await colour(raw, reference)
            } catch let error as CancellationError {
                throw error
            } catch {
                throw SuperDenoiseError.failed(step: "reading the photo's colour", status: 1, detail: String(describing: error))
            }
            try Task.checkCancellation()
            let finish = try await launcher.run(.finish(venv: venv, script: script, raw: raw, denoised: denoised, output: finished,
                                                        colour: reference)) { _ in }
            try Task.checkCancellation()
            if finish.status == Self.unsupportedStatus { throw SuperDenoiseError.unsupportedPhoto(finish.standardErrorTail) }
            guard finish.status == 0, FileManager.default.fileExists(atPath: finished.path) else {
                throw SuperDenoiseError.failed(step: "finishing", status: finish.status, detail: finish.standardErrorTail)
            }
            // A stale result is replaced in one step; a fresh one never reaches here.
            if FileManager.default.fileExists(atPath: derived.path) {
                _ = try FileManager.default.replaceItemAt(derived, withItemAt: finished)
            } else {
                try FileManager.default.moveItem(at: finished, to: derived)
            }
            progress(SuperDenoiseProgress(phase: .finishing, fraction: 1))
            return derived
        }
    }

    /// Stops the running job for everyone waiting on it; its partial files go to the Trash and its callers get
    /// CancellationError. The row and the exports cancel their own task instead, which leaves the others' jobs alone.
    func cancel() {
        guard let running = jobs.first?.task else { return }
        jobs[0].stopping = true
        running.cancel()
    }

    /// Newer than the RAW and finished with the RAW's colour (`SuperDenoisePaths.finishMark`).
    static func isFresh(_ derived: URL, for raw: URL) -> Bool {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        guard let made = try? derived.resourceValues(forKeys: keys).contentModificationDate,
              let shot = try? raw.resourceValues(forKeys: keys).contentModificationDate else { return false }
        return made >= shot && finishMark(of: derived) == SuperDenoisePaths.finishMark
    }

    /// The TIFF ImageDescription, read from the file's header only.
    static func finishMark(of file: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] else { return nil }
        return tiff[kCGImagePropertyTIFFImageDescription] as? String
    }

    /// Runs `work` when its turn comes, or joins the job already asked for on the same photo, and answers with its result.
    /// Cancelling the caller's task takes only that caller away.
    private func queued(_ photo: URL?, progress: @escaping Progress,
                        _ work: @escaping @Sendable (@escaping Progress) async throws -> URL) async throws -> URL {
        let caller = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                if Task.isCancelled { return continuation.resume(throwing: CancellationError()) }
                let at: Int
                if let same = jobs.firstIndex(where: { Job.key($0.photo) == Job.key(photo) && !$0.stopping }) {
                    at = same
                } else {
                    jobs.append(Job(photo: photo, work: work))
                    at = jobs.count - 1
                }
                jobs[at].waiting[caller] = continuation
                jobs[at].listeners.add(caller, progress)
                startNext()
            }
        } onCancel: {
            Task { await self.leave(caller) }
        }
    }

    private func startNext() {
        guard let next = jobs.first, next.task == nil else { return }
        let (id, work, listeners) = (next.id, next.work, next.listeners)
        jobs[0].task = Task {
            let result: Result<URL, Error>
            do { result = .success(try await work { listeners.tell($0) }) } catch { result = .failure(error) }
            self.ended(id, result)
        }
    }

    /// A failure's full stderr goes to the log, once, before anyone hears of it.
    private func ended(_ id: UUID, _ result: Result<URL, Error>) {
        guard let at = jobs.firstIndex(where: { $0.id == id }) else { return }
        let job = jobs.remove(at: at)
        if case let .failure(error) = result, let known = error as? SuperDenoiseError,
           let lines = SuperDenoiseFailureWords.entry(known, photo: job.photo) {
            RecordMigration.append(lines, to: log)
        }
        for continuation in job.waiting.values { continuation.resume(with: result) }
        startNext()
    }

    /// The last caller to leave a running job stops it, and hears back once its partial files are in the Trash.
    private func leave(_ caller: UUID) {
        guard let at = jobs.firstIndex(where: { $0.waiting[caller] != nil }) else { return }
        if jobs[at].waiting.count == 1, let task = jobs[at].task {
            jobs[at].stopping = true
            task.cancel()
            return
        }
        jobs[at].listeners.remove(caller)
        let continuation = jobs[at].waiting.removeValue(forKey: caller)
        if jobs[at].waiting.isEmpty { jobs.remove(at: at) }
        continuation?.resume(throwing: CancellationError())
    }
}

/// Everyone following one job's progress; one who joins late hears the latest at once.
private final class ProgressListeners: @unchecked Sendable {
    private let lock = NSLock()
    private var following: [UUID: SuperDenoiseRunner.Progress] = [:]
    private var latest: SuperDenoiseProgress?

    func add(_ caller: UUID, _ progress: @escaping SuperDenoiseRunner.Progress) {
        let known = lock.withLock { () -> SuperDenoiseProgress? in
            following[caller] = progress
            return latest
        }
        if let known { progress(known) }
    }

    func remove(_ caller: UUID) { lock.withLock { following[caller] = nil } }

    func tell(_ progress: SuperDenoiseProgress) {
        let all = lock.withLock { () -> [SuperDenoiseRunner.Progress] in
            latest = progress
            return Array(following.values)
        }
        for hear in all { hear(progress) }
    }
}

/// The tail of a child's stderr so far, shared with its reading callback (which runs off the actor).
private final class StderrTail: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""

    /// Adds a piece and returns what is kept (the last 4 KB is plenty for tqdm's last line).
    func append(_ piece: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        text += piece
        if text.count > 4096 { text = String(text.suffix(4096)) }
        return text
    }
}

/// The real launcher: Foundation.Process, stderr read as it arrives, terminated when the task is cancelled.
struct SuperDenoiseProcessLauncher: SuperDenoiseLauncher {
    func run(_ command: SuperDenoiseCommand, standardError: @escaping @Sendable (String) -> Void) async throws -> SuperDenoiseExit {
        let process = Process()
        process.executableURL = command.executable
        process.arguments = command.arguments
        process.environment = SuperDenoiseCommand.environment(from: LightCraft.childEnvironment())
        process.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let tail = StderrTail()
        err.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            let piece = String(decoding: data, as: UTF8.self)
            _ = tail.append(piece)
            standardError(piece)
        }
        let collected = OutputCollector(out.fileHandleForReading)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<SuperDenoiseExit, Error>) in
                process.terminationHandler = { finished in
                    err.fileHandleForReading.readabilityHandler = nil
                    let rest = err.fileHandleForReading.readDataToEndOfFile()
                    if !rest.isEmpty { _ = tail.append(String(decoding: rest, as: UTF8.self)) }
                    if finished.terminationReason == .uncaughtSignal, finished.terminationStatus == SIGTERM {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    continuation.resume(returning: SuperDenoiseExit(status: finished.terminationStatus, standardOutput: collected.text(),
                                                                    standardErrorTail: tail.append("").trimmingCharacters(in: .whitespacesAndNewlines)))
                }
                do { try process.run() } catch {
                    err.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}

/// Reads a child's stdout on a background queue, so a full pipe never stalls it.
private final class OutputCollector: @unchecked Sendable {
    private let done = DispatchSemaphore(value: 0)
    private var data = Data()

    init(_ handle: FileHandle) {
        DispatchQueue.global(qos: .utility).async {
            self.data = handle.readDataToEndOfFile()
            self.done.signal()
        }
    }

    func text() -> String {
        done.wait()
        return String(decoding: data, as: UTF8.self)
    }
}
