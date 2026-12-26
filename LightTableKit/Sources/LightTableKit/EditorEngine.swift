//
//  EditorEngine.swift
//  LightTableKit
//
//  S3b-1: what the grid, click to zoom and the editor ask of an engine beyond the
//  RenderEngine contract, so CLIRenderEngine and EmbeddedRenderEngine can stand in the same places. Kit seam S5: the
//  protocol lives in the kit; the CLI engine and the Mac's EngineChoice stay in the app.
//

import CoreGraphics
import Foundation

/// Which queue a render waits in: the editor's own pictures go ahead of the grid's.
public enum RenderPriority: Sendable { case background, editor }

public protocol EditorEngine: RenderEngine {
    /// Which engine this is, so a screen can tell whether the one it holds is still the one chosen.
    nonisolated var key: String { get }
    /// S3b-2: honours `.draft` and `RenderRequest.region`, so the loupe asks for rougher pictures while a control moves
    /// and for only the window on screen when zoomed. The CLI does neither: the loupe keeps its old asks for it.
    nonisolated var draftsAndRegions: Bool { get }
    func setEdits(_ arguments: [String], of photo: PhotoID) async throws
    func closePhoto(_ photo: PhotoID) async
    func render(_ request: RenderRequest, priority: RenderPriority) async throws -> RenderedImage
    func develop(_ original: URL, to target: URL, maxPixelSize: Int) async throws
    func fullSize(_ original: URL) async throws -> CGImage
    func fullSize(of photo: PhotoID) async throws -> CGImage
    /// Neural slice 3c: the same picture with the crop off when `cropTool` (flips kept), as the heal tool paints on it.
    func fullSize(of photo: PhotoID, cropTool: Bool) async throws -> CGImage
}

public extension EditorEngine {
    /// The CLI takes no crop flag (its renders ignore `applyCrop` too), so its picture is the one it always gives.
    func fullSize(of photo: PhotoID, cropTool: Bool) async throws -> CGImage {
        try await fullSize(of: photo)
    }
}
