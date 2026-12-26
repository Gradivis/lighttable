//
//  TrailVideo.swift
//  LightTable
//
//  LL-f: Trail, one MP4 of a light trail building up over the checked
//  frames in capture-time order. Each frame is developed in the app at video size (3840 px on the long edge) with one
//  look for all (a stack's edits when a stack is among them, else the first frame's), then folded into a running
//  picture: `acc = max(acc * fade, frame)` per channel (fade 1: the full build-up; below 1 older light dims), one video
//  frame per photo at the chosen frame rate. Accelerate for the maximum, AVFoundation for the H.264 file: no new
//  dependencies. Written beside the first frame as `<first-stem>-Trail.mp4` (`-Trail-2.mp4` and on), never over a file.
//

import Accelerate
import AVFoundation
import CoreGraphics
import Foundation
import Observation

enum TrailWords {
    static let menuItem = "Make Trail Video…"
    static let title = "Trail Video"
    static let fade = "Fade"
    static let fadeHelp = "1 keeps every frame's light (the full build-up); lower lets older light dim with each frame."
    static let fps = "Frames per second"
    static let make = "Make Video"
    static let needsTwo = "Check two or more originals to make a trail video."
    static func progress(_ done: Int, _ total: Int) -> String { "Frame \(done) of \(total)" }
}

struct TrailOptions: Equatable, Sendable {
    var fps = 12
    /// 0 to 1; 1: nothing dims.
    var fade = 1.0
    var longEdge = 3840
}

enum TrailVideo {
    enum Problem: Error, Equatable, Sendable {
        case cancelled
        case failed(String)

        var words: String {
            switch self {
            case .cancelled: "The video was cancelled."
            case let .failed(text): text
            }
        }
    }

    /// Develops one frame at video size with the look; tests put their own pictures.
    typealias Developer = @Sendable (_ frame: URL, _ look: String?, _ longEdge: Int) async throws -> CGImage
    /// The look every frame is developed with: the settings document of a photo (nil: each frame's own edits).
    typealias LookReader = @Sendable (_ photo: URL) async throws -> String?

    static let engineDeveloper: Developer = { frame, look, edge in
        guard let engine = EmbeddedRenderEngine.shared else { throw Problem.failed("The develop engine is not available.") }
        return try await engine.picture(of: frame, document: look, longEdge: edge)
    }

    static let engineLook: LookReader = { photo in
        guard let engine = EmbeddedRenderEngine.shared else { throw Problem.failed("The develop engine is not available.") }
        return try await engine.settings(of: photo, overrides: [:])
    }

    /// The frames in capture-time order (the camera's own clock, sub-seconds included), by name where it says nothing;
    /// a stack among them gives the look and is not a frame.
    static func frames(_ files: [URL], captured: (URL) -> String? = { CaptureFacts.read($0).captured }) -> (frames: [URL], look: URL?) {
        let look = files.first(where: StackRecord.isStack)
        let keyed = files.filter { $0 != look }.map { (url: $0, when: captured($0) ?? "") }
        let sorted = keyed.sorted { a, b in
            if a.when != b.when { return a.when < b.when }
            return a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
        }.map(\.url)
        return (sorted, look ?? sorted.first)
    }

    static func target(for first: URL) -> URL {
        first.deletingLastPathComponent().appending(path: first.deletingPathExtension().lastPathComponent + "-Trail.mp4")
    }

    /// Folds `frame` into `acc`: `acc = max(acc * fade, frame)`, both the same length of display-encoded samples (0 to 255).
    static func fold(_ acc: inout [Float], _ frame: [Float], fade: Float) {
        precondition(acc.count == frame.count)
        if fade < 1 { acc = vDSP.multiply(fade, acc) }
        acc = vDSP.maximum(acc, frame)
    }

    /// Makes the video; returns the file written. `progress(done, total)` after each frame; false cancels (nothing is
    /// left behind then).
    static func make(_ files: [URL], options: TrailOptions, develop: Developer = engineDeveloper, look readLook: LookReader = engineLook,
                     captured: @escaping (URL) -> String? = { CaptureFacts.read($0).captured },
                     progress: @escaping (Int, Int) -> Bool = { _, _ in true }) async -> Result<URL, Problem> {
        let (frames, lookPhoto) = Self.frames(files, captured: captured)
        guard frames.count >= 2, let first = frames.first else { return .failure(.failed(TrailWords.needsTwo)) }
        var look: String?
        if let lookPhoto {
            do { look = try await readLook(lookPhoto) } catch { return .failure(.failed("The look could not be read: \(error.localizedDescription)")) }
        }
        let target = target(for: first)
        let temp = target.deletingLastPathComponent().appending(path: ".\(target.deletingPathExtension().lastPathComponent).lt-trail-\(UUID().uuidString).mp4")
        var writer: Writer?
        defer { if FileManager.default.fileExists(atPath: temp.path) { try? FileManager.default.removeItem(at: temp) } }
        var acc: [Float] = []
        for (index, frame) in frames.enumerated() {
            let picture: CGImage
            do { picture = try await develop(frame, look, options.longEdge) } catch {
                writer?.abandon()
                return .failure(.failed("\(frame.lastPathComponent) could not be developed: \(error.localizedDescription)"))
            }
            do {
                if writer == nil { writer = try Writer(url: temp, width: picture.width, height: picture.height, fps: options.fps) }
                guard let writer else { break }
                let samples = writer.samples(of: picture)
                if acc.isEmpty { acc = samples } else { fold(&acc, samples, fade: Float(min(max(options.fade, 0), 1))) }
                try await writer.append(acc, frame: index)
            } catch {
                writer?.abandon()
                return .failure(.failed("The video could not be written: \(error.localizedDescription)"))
            }
            if !progress(index + 1, frames.count) {
                writer?.abandon()
                return .failure(.cancelled)
            }
        }
        guard let writer else { return .failure(.failed("No frame was made.")) }
        do { try await writer.finish(frames: frames.count) } catch { return .failure(.failed("The video could not be finished: \(error.localizedDescription)")) }
        switch ExportWriteGuard.publish(temp, as: target) {
        case let .success(url): return .success(url)
        case let .failure(refusal): return .failure(.failed(refusal.message))
        }
    }

    /// One H.264 MP4 of BGRA frames at an even size.
    final class Writer {
        let width: Int
        let height: Int
        private let fps: Int
        private let writer: AVAssetWriter
        private let input: AVAssetWriterInput
        private let adaptor: AVAssetWriterInputPixelBufferAdaptor
        private let context: CGContext

        /// `reel` (REEL-1): the file says its colour is Rec. 709, and the pool's buffers can be drawn into by the GPU.
        /// A trail is written as it always was.
        init(url: URL, width w: Int, height h: Int, fps: Int, reel: Bool = false) throws {
            width = max(2, w - w % 2)
            height = max(2, h - h % 2)
            self.fps = max(1, fps)
            writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
            var settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height]
            var attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height]
            if reel {
                settings[AVVideoColorPropertiesKey] = [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                                       AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                                       AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
                attributes[kCVPixelBufferIOSurfacePropertiesKey as String] = [String: Any]()
                attributes[kCVPixelBufferMetalCompatibilityKey as String] = true
            }
            input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            input.expectsMediaDataInRealTime = false
            adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attributes)
            guard writer.canAdd(input) else { throw Problem.failed("The video writer refused the frame size.") }
            writer.add(input)
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { throw Problem.failed("The frame buffer could not be made.") }
            self.context = context
            guard writer.startWriting() else { throw writer.error ?? Problem.failed("The video could not be started.") }
            writer.startSession(atSourceTime: .zero)
        }

        /// The picture drawn at the video's size, as BGRA samples 0 to 255.
        func samples(of picture: CGImage) -> [Float] {
            context.interpolationQuality = .high
            context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
            let count = width * height * 4
            let bytes = UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self), count: count)
            return vDSP.integerToFloatingPoint(bytes, floatingPointType: Float.self)
        }

        /// An empty frame of the video's size.
        func buffer() throws -> CVPixelBuffer {
            guard let pool = adaptor.pixelBufferPool else { throw writer.error ?? Problem.failed("The video writer has no buffers.") }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
            guard let buffer = made else { throw Problem.failed("A video frame could not be made.") }
            return buffer
        }

        func append(_ samples: [Float], frame: Int) async throws {
            let buffer = try buffer()
            CVPixelBufferLockBaseAddress(buffer, [])
            let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
            let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
            for y in 0..<height {
                let row = Array(samples[(y * width * 4)..<((y + 1) * width * 4)])
                var out = UnsafeMutableBufferPointer(start: base + y * rowBytes, count: width * 4)
                vDSP.convertElements(of: row, to: &out, rounding: .towardNearestInteger)
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            try await append(buffer, frame: frame)
        }

        func append(_ buffer: CVPixelBuffer, frame: Int) async throws {
            while !input.isReadyForMoreMediaData {
                if writer.status == .failed { throw writer.error ?? Problem.failed("A video frame could not be written.") }
                try await Task.sleep(for: .milliseconds(5))
            }
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps))) else {
                throw writer.error ?? Problem.failed("A video frame could not be written.")
            }
        }

        /// `frames` long, so the last (fullest) frame is shown for its whole frame time, not cut to nothing.
        func finish(frames: Int) async throws {
            input.markAsFinished()
            writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames), timescale: CMTimeScale(fps)))
            await writer.finishWriting()
            if writer.status != .completed { throw writer.error ?? Problem.failed("The video could not be finished.") }
        }

        func abandon() {
            if writer.status == .writing { writer.cancelWriting() }
        }
    }
}

/// LL-f: one trail video at a time, for its sheet (TrailSheet): progress, Cancel between frames, then the file or why not.
@MainActor
@Observable
final class TrailRun {
    static let shared = TrailRun()

    struct State: Equatable {
        var total: Int
        var done = 0
        var finished = false
        var made: URL?
        var problem: String?
    }

    /// The files waiting for the options sheet; nil when none is asked.
    var asking: [URL]?
    var options = TrailOptions()
    private(set) var state: State?
    @ObservationIgnored private var cancel = IngestCancel()

    var isRunning: Bool { state.map { !$0.finished } ?? false }
    func stop() { cancel.cancel() }
    func dismiss() { if !isRunning { state = nil } }

    @discardableResult
    func start(_ files: [URL], develop: @escaping TrailVideo.Developer = TrailVideo.engineDeveloper,
               look: @escaping TrailVideo.LookReader = TrailVideo.engineLook) async -> URL? {
        guard !isRunning else { return nil }
        cancel = IngestCancel()
        let cancel = self.cancel
        state = State(total: files.count)
        asking = nil
        let options = self.options
        let result = await TrailVideo.make(files, options: options, develop: develop, look: look) { [weak self] done, total in
            Task { @MainActor in self?.state?.done = done; self?.state?.total = total }
            return !cancel.isCancelled
        }
        switch result {
        case let .success(url):
            state?.made = url
            state?.finished = true
            return url
        case let .failure(problem):
            state?.problem = problem.words
            state?.finished = true
            return nil
        }
    }
}
