//
//  LowLightStack.swift
//  LightTable
//
//  LL-a and LL-b: a Lighten (or Average, LL-g) stack of two or more
//  originals from a tripod, as an editable 16-bit linear DNG beside the first source, `<first-stem>-Lighten.dng`
//  (`-Lighten-2.dng` and on: never replaced). The sources are only read. The engine wrapper does the work (`lt_stack`,
//  engine/src/stack.rs): a running maximum, one accumulator and one frame in memory; no alignment, so frames of another
//  size, camera or orientation are refused in one sentence.
//

import Foundation
import LightTableEngine

enum StackMode: String, CaseIterable, Sendable {
    case lighten, average

    /// The file name's word and the menu's.
    var word: String { self == .lighten ? "Lighten" : "Average" }
}

enum StackWords {
    static func menuItem(_ mode: StackMode) -> String { "Stack (\(mode.word))" }
    static func title(_ mode: StackMode) -> String { "\(mode.word) Stack" }
    static let needsTwo = "Check two or more originals to stack them."
    /// LL-e: stacks have no colour filter pattern, so Neural Denoise (RawForge) can't run on them.
    static let classicOnly = "A stack takes Classic Denoise only: Neural Denoise needs a RAW's sensor pattern."
    static func progress(_ done: Int, _ total: Int) -> String { "Read \(done) of \(total) photos" }
}

enum LowLightStack {
    struct Made: Equatable, Sendable {
        var file: URL
        var width: Int
        var height: Int
        var frames: Int
        var milliseconds: Int
    }

    enum Problem: Error, Equatable, Sendable {
        case cancelled
        /// One plain sentence for the person (frames that differ, too few photos).
        case refused(String)
        case failed(String)

        var words: String {
            switch self {
            case .cancelled: "The stack was cancelled."
            case let .refused(text), let .failed(text): text
            }
        }
    }

    /// The name asked for: `<first-stem>-<Mode>.dng` beside the first source (the engine numbers it if it is taken).
    static func target(for sources: [URL], mode: StackMode) -> URL? {
        guard let first = sources.first else { return nil }
        let stem = first.deletingPathExtension().lastPathComponent
        return first.deletingLastPathComponent().appending(path: "\(stem)-\(mode.word).dng")
    }

    /// The sources in the order the stack takes them: by file name, so "the first" is the one a person sees first.
    static func ordered(_ sources: [URL]) -> [URL] {
        sources.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// Runs the stack on the calling thread (it blocks: call it off the main actor). `colourFrom` is the engine's DNG of
    /// the first source (`lt.cameraColourDng`), whose colour every frame takes; nil uses each file's own colour tags.
    /// `progress(done, total)` after each frame; false cancels.
    static func run(_ sources: [URL], mode: StackMode, colourFrom: URL? = nil,
                    progress: @escaping (Int, Int) -> Bool = { _, _ in true }) -> Result<Made, Problem> {
        let ordered = ordered(sources)
        guard ordered.count >= 2, let target = target(for: ordered, mode: mode) else { return .failure(.refused(StackWords.needsTwo)) }
        var params: [String: Any] = ["sources": ordered.map(\.path), "mode": mode.rawValue, "target": target.path]
        if let colourFrom { params["colourFrom"] = colourFrom.path }
        guard let data = try? JSONSerialization.data(withJSONObject: params), let text = String(data: data, encoding: .utf8)
        else { return .failure(.failed("The stack could not be set up.")) }
        let box = ProgressBox(progress)
        let context = Unmanaged.passUnretained(box).toOpaque()
        let raw: UnsafeMutablePointer<CChar>? = withExtendedLifetime(box) {
            lt_stack(text, { context, done, total in
                guard let context else { return true }
                return Unmanaged<ProgressBox>.fromOpaque(context).takeUnretainedValue().call(Int(done), Int(total))
            }, context)
        }
        guard let raw else { return .failure(.failed("The engine gave no answer.")) }
        defer { lt_string_free(raw) }
        return answer(String(cString: raw))
    }

    /// The engine's `{ok, result}` or `{ok: false, kind, error}`.
    static func answer(_ json: String) -> Result<Made, Problem> {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] else {
            return .failure(.failed("The engine's answer could not be read."))
        }
        guard object["ok"] as? Bool == true else {
            let error = object["error"] as? String ?? "The stack failed."
            switch object["kind"] as? String {
            case "cancelled": return .failure(.cancelled)
            case "refused": return .failure(.refused(error))
            default: return .failure(.failed(error))
            }
        }
        guard let result = object["result"] as? [String: Any], let path = result["path"] as? String else {
            return .failure(.failed("The engine's answer named no file."))
        }
        return .success(Made(file: URL(fileURLWithPath: path), width: result["width"] as? Int ?? 0,
                             height: result["height"] as? Int ?? 0, frames: result["frames"] as? Int ?? 0,
                             milliseconds: result["ms"] as? Int ?? 0))
    }

    private final class ProgressBox {
        let call: (Int, Int) -> Bool
        init(_ call: @escaping (Int, Int) -> Bool) { self.call = call }
    }
}

/// LL-c: `<stack-stem>.stack.json` beside a stack: `{"version": 1, "mode": "lighten", "sources": [names beside it, or
/// paths relative to its folder], "frames": 3, "made": ISO 8601}`. A companion of the stack's DNG (moved to the Trash
/// with it, Companions), never a photo of its own.
enum StackRecord {
    static let suffix = ".stack.json"
    static let version = 1

    static func url(for stack: URL) -> URL {
        stack.deletingLastPathComponent().appending(path: stack.deletingPathExtension().lastPathComponent + suffix)
    }

    static func isRecord(_ url: URL) -> Bool { url.lastPathComponent.lowercased().hasSuffix(suffix) }

    /// LL-e: a stack's DNG (its record is beside it), which Neural Denoise can't run on.
    static func isStack(_ file: URL) -> Bool {
        file.pathExtension.lowercased() == "dng" && FileManager.default.fileExists(atPath: url(for: file).path)
    }

    /// The record's name for the stack called `stack` (a file name) when `names` (a folder listing) has it.
    static func names(of stack: String, in names: [String]) -> [String] {
        let wanted = (url(for: URL(fileURLWithPath: "/" + stack)).lastPathComponent).lowercased()
        return names.filter { $0.lowercased() == wanted }
    }

    static func write(for stack: URL, sources: [URL], mode: StackMode, made: Date) throws {
        let folder = stack.deletingLastPathComponent().standardizedFileURL.path
        let relative = sources.map { source -> String in
            let path = source.standardizedFileURL.path
            return path.hasPrefix(folder + "/") ? String(path.dropFirst(folder.count + 1)) : path
        }
        let stamp = ISO8601DateFormatter().string(from: made)
        try JSONFile.write(url(for: stack), version: version) { old in
            var out = old
            out["version"] = version
            out["mode"] = mode.rawValue
            out["sources"] = relative
            out["frames"] = sources.count
            out["made"] = stamp
            return out
        }
    }

    /// The stack's DNG as a normal original in originals.json (its SHA-256, size, date and the first source's capture
    /// facts, which the DNG carries), so Back Up copies and verifies it like any other. `key` is its path in the working
    /// copy. `source` says where it came from.
    static func indexEntry(for stack: URL, key: String, now: Date) throws -> OriginalEntry {
        let values = try stack.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let facts = CaptureFacts.read(stack)
        return OriginalEntry(path: key, size: Int64(values.fileSize ?? 0), modified: values.contentModificationDate ?? now,
                             captured: facts.captured, bodySerial: facts.bodySerial, imageUniqueID: facts.imageUniqueID,
                             fileNumber: CaptureFacts.fileNumber(stack.lastPathComponent), shutterCount: facts.shutterCount,
                             sha256: try Ingest.hash(stack), ingested: now, source: "LightTable stack")
    }
}

/// LL-b: one stack at a time, for the progress sheet (StackSheet): the engine's colour DNG of the first source, the
/// stack off the main thread with Cancel between frames, then its record (LL-c) and its originals.json row.
@MainActor
@Observable
final class StackRun {
    static let shared = StackRun()

    /// Writes the engine's DNG of a RAW, with the colour the engine opens it with, to a new file (`lt.cameraColourDng`).
    typealias ColourWriter = @Sendable (_ raw: URL, _ target: URL) async throws -> Void
    typealias Stacker = @Sendable (_ sources: [URL], _ mode: StackMode, _ colour: URL?,
                                   _ progress: @escaping (Int, Int) -> Bool) -> Result<LowLightStack.Made, LowLightStack.Problem>

    /// Where the stack goes in originals.json: the photoshoot's folder, its id and its working copy (Originals root).
    struct Index: Sendable {
        var shootFolder: URL
        var photoshoot: String
        var workingCopy: URL
    }

    struct State: Equatable {
        var mode: StackMode
        var total: Int
        var done = 0
        var finished = false
        var made: URL?
        var problem: String?
        /// Something after the DNG was written that did not work (the record, originals.json); the stack is kept.
        var note: String?
    }

    private(set) var state: State?
    @ObservationIgnored private var cancel = IngestCancel()

    var isRunning: Bool { state.map { !$0.finished } ?? false }

    func stop() { cancel.cancel() }
    func dismiss() { if !isRunning { state = nil } }

    static let engineColour: ColourWriter = SuperDenoiseRunner.engineColour
    static let engineStack: Stacker = { LowLightStack.run($0, mode: $1, colourFrom: $2, progress: $3) }

    /// Stacks `sources` (two or more originals); returns the stack's file, or nil (the state says why).
    @discardableResult
    func start(_ sources: [URL], mode: StackMode, index: Index?, colour: ColourWriter = engineColour,
               stacker: @escaping Stacker = engineStack, now: @escaping @Sendable () -> Date = { .now }) async -> URL? {
        guard !isRunning else { return nil }
        let ordered = LowLightStack.ordered(sources)
        cancel = IngestCancel()
        state = State(mode: mode, total: ordered.count)
        guard ordered.count >= 2, let first = ordered.first else { return finish(problem: StackWords.needsTwo) }
        let work = FileManager.default.temporaryDirectory.appending(path: "stack-colour-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        let colourDNG = work.appending(path: "colour.dng")
        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            try await colour(first, colourDNG)
        } catch {
            return finish(problem: "The first photo's colour could not be read: \(error.localizedDescription)")
        }
        let cancel = self.cancel
        let result = await Task.detached(priority: .userInitiated) { [weak self] in
            stacker(ordered, mode, colourDNG) { done, _ in
                Task { @MainActor in self?.state?.done = done }
                return !cancel.isCancelled
            }
        }.value
        switch result {
        case let .failure(problem):
            return finish(problem: problem.words)
        case let .success(made):
            state?.done = ordered.count
            var notes: [String] = []
            do { try StackRecord.write(for: made.file, sources: ordered, mode: mode, made: now()) } catch {
                notes.append("Its record (\(StackRecord.url(for: made.file).lastPathComponent)) could not be written: \(error.localizedDescription)")
            }
            if let index, let key = Self.key(of: made.file, in: index.workingCopy) {
                do {
                    let entry = try await Task.detached { try StackRecord.indexEntry(for: made.file, key: key, now: now()) }.value
                    try OriginalsIndex.add([entry], in: index.shootFolder, photoshoot: index.photoshoot)
                } catch {
                    notes.append("It is not in originals.json yet, so Back Up won't copy it: \(error.localizedDescription)")
                }
            }
            state?.made = made.file
            state?.note = notes.isEmpty ? nil : notes.joined(separator: " ")
            state?.finished = true
            return made.file
        }
    }

    private func finish(problem: String) -> URL? {
        state?.problem = problem
        state?.finished = true
        return nil
    }

    /// `file`'s path under `root`, as originals.json keys it, or nil when it is not under it.
    nonisolated static func key(of file: URL, in root: URL) -> String? {
        let base = root.standardizedFileURL.path.hasSuffix("/") ? root.standardizedFileURL.path : root.standardizedFileURL.path + "/"
        let path = file.standardizedFileURL.path
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : nil
    }
}
