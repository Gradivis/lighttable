//
//  RenderEngine.swift
//  LightTableKit
//
//  S0b: what LightTable asks of a develop engine, nothing more. Provisional: it follows the
//  embedding brief (sections 2.1, 2.4 and 4: one owner, JSON
//  settings, RGBA8 previews with a request id) and gains methods only when a slice needs them. Export is not here:
//  S2 puts a FinalExporter beside it.
//

import Foundation

/// The engine's own id for an opened photo. Opaque to LightTable.
public struct PhotoID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let raw: String
    public init(_ raw: String) { self.raw = raw }
    public var description: String { raw }
}

/// Which engine and which rendering process produced a picture: both go into preview keys and finals.json rows.
public struct EngineInfo: Equatable, Sendable, Codable {
    public var version: String
    public var process: Int
    public init(version: String, process: Int) {
        self.version = version
        self.process = process
    }
}

public struct RenderFlags: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    /// Cheaper and rougher, for while a slider is being dragged.
    public static let draft = RenderFlags(rawValue: 1 << 0)
    /// Apply the crop and straighten (off for the crop tool itself).
    public static let applyCrop = RenderFlags(rawValue: 1 << 1)
}

public struct RenderRequest: Equatable, Sendable {
    public var photo: PhotoID
    /// The box the picture must fit in, in pixels; the engine keeps the aspect ratio.
    public var width: Int
    public var height: Int
    public var flags: RenderFlags
    /// Chosen by the caller so a late result can be told from the one wanted (the engine has no cancellation).
    public var requestID: UInt64
    /// S3b-2: only this window (in pixels) of the frame drawn at `width x height`, for a view zoomed past fit. An engine
    /// that can't render a window alone gives the whole frame at that size: the picture's size tells which.
    public var region: PixelRect?

    public init(photo: PhotoID, width: Int, height: Int, flags: RenderFlags = [.applyCrop], requestID: UInt64, region: PixelRect? = nil) {
        self.photo = photo
        self.width = width
        self.height = height
        self.flags = flags
        self.requestID = requestID
        self.region = region
    }
}

public struct PixelRect: Equatable, Hashable, Sendable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int
    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// 8-bit RGBA, display-encoded sRGB, rows of `stride` bytes.
public struct RenderedImage: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var stride: Int
    public var rgba: Data
    public var requestID: UInt64

    public init(width: Int, height: Int, stride: Int, rgba: Data, requestID: UInt64) {
        self.width = width
        self.height = height
        self.stride = stride
        self.rgba = rgba
        self.requestID = requestID
    }
}

public enum RenderEngineError: Error, Equatable, Sendable {
    /// The original is not reachable (RAW Workbench missing, volume gone): the editor refuses, never guesses.
    case originalUnreachable(String)
    case unknownPhoto(PhotoID)
    /// `lc:settings` text that is not JSON.
    case badSettings(String)
    case cancelled
    case other(String)
}

/// One owner, one serial queue: implementations are actors (or hide one). Every call may suspend.
public protocol RenderEngine: Sendable {
    var info: EngineInfo { get }

    /// Opens the original, applying its sidecar's `lc:settings` (else mapped `crs:`), so an edited photo reopens with its edits.
    func open(_ original: URL) async throws -> PhotoID

    /// The photo's develop settings as `lc:settings` JSON.
    func settings(of photo: PhotoID) async throws -> String

    /// Replaces the photo's develop settings. Never writes a sidecar: that is SidecarWriter's job alone.
    func setSettings(_ json: String, of photo: PhotoID) async throws

    func render(_ request: RenderRequest) async throws -> RenderedImage
}
