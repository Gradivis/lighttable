//
//  FakeEngine.swift
//  LightTableKit
//
//  S0b: a RenderEngine for tests and for UI work before the real engine is embedded. Deterministic: the same original
//  path, settings and size always give the same pixels, and different settings give different pixels, so a test can
//  tell "the edit reached the render". Never reads a file: the original only has to be a URL.
//

import Foundation

public actor FakeEngine: RenderEngine {
    public nonisolated let info: EngineInfo

    public enum Call: Equatable, Sendable {
        case open(String)
        case settings(PhotoID)
        case setSettings(PhotoID, String)
        case render(RenderRequest)
    }

    /// Everything asked of the engine, in order.
    public private(set) var calls: [Call] = []

    /// The fake source's shape: renders fit this aspect ratio into the requested box.
    public var sourceWidth: Int
    public var sourceHeight: Int

    /// Paths `open` treats as unreachable (a missing RAW Workbench).
    public var unreachable: Set<String> = []

    private var originals: [PhotoID: URL] = [:]
    private var edits: [PhotoID: String] = [:]
    private var nextPhoto = 1
    private var failure: RenderEngineError?

    public static let defaultSettings = #"{"version":1,"process":8}"#

    public init(info: EngineInfo = EngineInfo(version: "fake-1", process: 8), sourceWidth: Int = 6000, sourceHeight: Int = 4000) {
        self.info = info
        self.sourceWidth = sourceWidth
        self.sourceHeight = sourceHeight
    }

    // MARK: Test controls

    public func setUnreachable(_ paths: Set<String>) { unreachable = paths }

    /// The next call (whatever it is) throws `error`, once.
    public func failNext(with error: RenderEngineError) { failure = error }

    private func record(_ call: Call) throws {
        calls.append(call)
        if let failure {
            self.failure = nil
            throw failure
        }
    }

    // MARK: RenderEngine

    public func open(_ original: URL) async throws -> PhotoID {
        try record(.open(original.path))
        guard !unreachable.contains(original.path) else { throw RenderEngineError.originalUnreachable(original.path) }
        let id = PhotoID("fake-\(nextPhoto)")
        nextPhoto += 1
        originals[id] = original
        edits[id] = Self.defaultSettings
        return id
    }

    public func settings(of photo: PhotoID) async throws -> String {
        try record(.settings(photo))
        guard let json = edits[photo] else { throw RenderEngineError.unknownPhoto(photo) }
        return json
    }

    public func setSettings(_ json: String, of photo: PhotoID) async throws {
        try record(.setSettings(photo, json))
        guard edits[photo] != nil else { throw RenderEngineError.unknownPhoto(photo) }
        guard let data = json.data(using: .utf8), (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else {
            throw RenderEngineError.badSettings(json)
        }
        edits[photo] = json
    }

    public func render(_ request: RenderRequest) async throws -> RenderedImage {
        try record(.render(request))
        guard let original = originals[request.photo], let settings = edits[request.photo] else { throw RenderEngineError.unknownPhoto(request.photo) }
        let (width, height) = Self.fit(source: (sourceWidth, sourceHeight), into: (request.width, request.height))
        var seed = Fnv.hash(original.path)
        seed = Fnv.hash(settings, seed: seed)
        // A draft is a different picture, as it is in the real engine.
        if request.flags.contains(.draft) { seed = Fnv.hash("draft", seed: seed) }
        var bytes = [UInt8](repeating: 255, count: width * 4 * height)
        for y in 0..<height {
            for x in 0..<width {
                let at = (y * width + x) * 4
                bytes[at] = UInt8(truncatingIfNeeded: (Int(seed & 0xFF) + x * 255 / max(width - 1, 1)) & 0xFF)
                bytes[at + 1] = UInt8(truncatingIfNeeded: (Int((seed >> 8) & 0xFF) + y * 255 / max(height - 1, 1)) & 0xFF)
                bytes[at + 2] = UInt8(truncatingIfNeeded: Int((seed >> 16) & 0xFF))
            }
        }
        return RenderedImage(width: width, height: height, stride: width * 4, rgba: Data(bytes), requestID: request.requestID)
    }

    /// The largest size with the source's aspect ratio inside the box, at least 1 by 1.
    static func fit(source: (Int, Int), into box: (Int, Int)) -> (Int, Int) {
        guard source.0 > 0, source.1 > 0, box.0 > 0, box.1 > 0 else { return (1, 1) }
        let scale = min(Double(box.0) / Double(source.0), Double(box.1) / Double(source.1))
        return (max(Int((Double(source.0) * scale).rounded()), 1), max(Int((Double(source.1) * scale).rounded()), 1))
    }
}

/// FNV-1a, 64 bit: stable across runs and machines, unlike `Hasher`.
enum Fnv {
    static func hash(_ text: String, seed: UInt64 = 0xcbf29ce484222325) -> UInt64 {
        var h = seed
        for byte in text.utf8 {
            h ^= UInt64(byte)
            h = h &* 0x100000001b3
        }
        return h
    }
}
