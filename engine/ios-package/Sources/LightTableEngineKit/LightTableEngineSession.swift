import Foundation
import LightTableEngine

public struct EngineImage {
    public let width: Int
    public let height: Int
    public let stride: Int
    public let gpuFallback: Bool
    /// RGBA8 sRGB display-encoded, `stride * height` bytes.
    public let pixels: Data
}

public enum EngineError: Error, Equatable {
    case sessionCreationFailed
    case commandFailed(String)
    case renderFailed(String)
}

/// Thin wrapper over the C ABI in lighttable_engine.h. Not thread-safe beyond what the engine guarantees.
public final class LightTableEngineSession {
    private let session: OpaquePointer

    /// `configJSON`: {"memoryBudgetMb": 1024, "configDir": "/abs/folder", "lensDatabase": true}
    public init(configJSON: String) throws {
        guard let s = lt_session_new(configJSON) else { throw EngineError.sessionCreationFailed }
        session = s
    }

    deinit { lt_session_free(session) }

    public static func warmUpGPU() { lt_gpu_warm_up() }

    /// Runs a command and returns the raw reply JSON ({"ok":true,...}); throws when the reply says ok:false.
    public func execute(_ command: String, json params: String = "{}") throws -> String {
        guard let raw = lt_execute(session, command, params) else {
            throw EngineError.commandFailed("no reply")
        }
        defer { lt_string_free(raw) }
        let reply = String(cString: raw)
        guard reply.contains("\"ok\":true") else { throw EngineError.commandFailed(reply) }
        return reply
    }

    public func render(photoID: UInt64, maxWidth: UInt32 = 0, maxHeight: UInt32 = 0, draft: Bool = false,
                       noCrop: Bool = false, requestID: UInt64 = 0) throws -> EngineImage {
        let flags: UInt32 = (draft ? 1 : 0) | (noCrop ? 2 : 0)
        return try copy(lt_render(session, photoID, maxWidth, maxHeight, flags, requestID))
    }

    public func renderRegion(photoID: UInt64, fullWidth: UInt32, fullHeight: UInt32, x: UInt32, y: UInt32,
                             width: UInt32, height: UInt32, draft: Bool = false, noCrop: Bool = false,
                             requestID: UInt64 = 0) throws -> EngineImage {
        let flags: UInt32 = (draft ? 1 : 0) | (noCrop ? 2 : 0)
        return try copy(lt_render_region(session, photoID, fullWidth, fullHeight, x, y, width,
                                         height, flags, requestID))
    }

    private func copy(_ image: UnsafeMutablePointer<LtImage>?) throws -> EngineImage {
        guard let image else { throw EngineError.renderFailed("no image") }
        defer { lt_image_free(image) }
        if let error = image.pointee.error { throw EngineError.renderFailed(String(cString: error)) }
        guard let pixels = image.pointee.pixels else { throw EngineError.renderFailed("no pixels") }
        return EngineImage(width: Int(image.pointee.width), height: Int(image.pointee.height),
                           stride: Int(image.pointee.stride), gpuFallback: image.pointee.gpu_fallback,
                           pixels: Data(bytes: pixels, count: image.pointee.pixels_len))
    }
}
