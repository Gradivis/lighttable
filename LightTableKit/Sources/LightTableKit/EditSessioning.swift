//
//  EditSessioning.swift
//  LightTableKit
//
//  Kit seam S1: what the crop tool (CropDragDriver, CropShape, CropTool) and the editor's render queue ask of an edit
//  session, so they live in the kit and the Mac's EditSession (and later the phone's) stands behind them unchanged.
//

import Foundation

/// One drag of a tool made of many `perform(_:params:in:)` calls: one undo step, or none when cancelled.
public struct CommandGesture: Equatable, Sendable {
    public let id: Int
    public init(id: Int) { self.id = id }
}

/// The refusal of a crop command.
public struct CropRefused: Error, Equatable {
    public var reason: String
    public init(reason: String) { self.reason = reason }
}

/// A quarter turn or a flip of the photo, as one undo step. The engine's own library commands: a turn also turns the
/// crop frame (its rectangle, masks and the aspect lock's width and height), a flip is left to the picture, after the crop.
public enum CropTurn: String, CaseIterable, Sendable {
    case left = "photo.rotateLeft"
    case right = "photo.rotateRight"
    case flipHorizontal = "photo.flipHorizontal"
    case flipVertical = "photo.flipVertical"
}

@MainActor
public protocol EditSessioning: AnyObject {
    /// The engine's settings document, nil on an engine that holds none (the CLI path).
    var document: String? { get }
    /// Why crop commands are refused for this photo, once `cropRefusalKnown`.
    var cropRefusal: String? { get }
    var cropRefusalKnown: Bool { get }
    /// The edits as `--set` arguments, for a picture.
    var renderArguments: [String] { get }
    /// A control is moving: a picture may be a draft.
    var interacting: Bool { get }

    /// One engine command, as one undo step (or as part of `gesture`). False when nothing changed; throws CropRefused.
    @discardableResult
    func perform(_ command: String, params: String, in gesture: CommandGesture?) async throws -> Bool
    func beginCommandGesture() -> CommandGesture
    func endCommandGesture(_ gesture: CommandGesture)
    @discardableResult
    func cancelCommandGesture(_ gesture: CommandGesture) -> Bool
}

public extension EditSessioning {
    @discardableResult
    func perform(_ command: String, params: String = "{}") async throws -> Bool {
        try await perform(command, params: params, in: nil)
    }
}
