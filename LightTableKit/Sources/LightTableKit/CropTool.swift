//
//  CropTool.swift
//  LightTableKit
//
//  Crop slice (a) step 2b: the testable part of the crop tool in the originals loupe (docs/CROP-PLAN.md, "Rendering with
//  crop off"). With the tool open the picture is the whole oriented photo, unturned (the engine's crop off; flips kept), so
//  the crop rectangle is drawn as the quad `EditGeometry.oriented(fromStraightened:)` of its corners, and a pointer goes
//  back through `straightened(fromOriented:)` and is normalised to the straightened frame before it is sent.
//

import CoreGraphics
import Foundation
import Observation

/// Where the crop rectangle, its handles and the thirds are on screen, and what a pointer position means for the crop.
public struct CropFrame: Equatable {
    /// The `crop.drag` handle names, corners then edges.
    public static let handleNames = ["topLeft", "top", "topRight", "right", "bottomRight", "bottom", "bottomLeft", "left"]
    public static let move = "move"
    /// Reset also clears the flips (EditSession.resetCrop), so a flipped photo still has something to reset.
    public static let resetAlsoClearsFlips = true

    /// The photo's framing as the document holds it (the picture's size as its oriented size).
    private let real: EditGeometry
    /// How the crop-off picture is drawn: the whole frame, no turn, the document's flips.
    private let display: EditGeometry
    /// Where the picture is drawn, in the overlay's space.
    public let image: CGRect

    /// nil when the document is not a settings object or the picture has no size.
    public init?(document: String, picture: CGSize, in image: CGRect) {
        guard picture.width > 0, picture.height > 0, image.width > 0, image.height > 0,
              var real = EditGeometry(settings: document, source: picture) else { return nil }
        real.orientation = .normal
        self.real = real
        display = EditGeometry(source: picture, flipH: real.flipH, flipV: real.flipV)
        self.image = image
    }

    /// The crop rectangle, `[x0, y0, x1, y1]`, normalised to the straightened frame (a drag's `start`).
    public var rect: [Double] { [real.crop.minX, real.crop.minY, real.crop.maxX, real.crop.maxY] }

    public var angle: Double { real.angle }

    /// The oriented photo's size in the picture's own units (its aspect is what a pointer line's angle needs).
    public var orientedSize: CGSize { real.oriented }

    /// SM1: the crop's size in output pixels, for a photo whose oriented long edge is `longEdge` pixels (the picture is
    /// the whole oriented photo, so only its shape is used): the rectangle's share of the oriented frame each way.
    public func outputPixels(longEdge: CGFloat) -> (width: Int, height: Int)? {
        let (w, h) = (real.oriented.width, real.oriented.height)
        guard longEdge > 0, w > 0, h > 0 else { return nil }
        let scale = longEdge / max(w, h)
        return (Int((real.crop.width * w * scale).rounded()), Int((real.crop.height * h * scale).rounded()))
    }

    /// "4120 × 2747".
    public static func pixelsText(_ size: (width: Int, height: Int)) -> String { "\(size.width) × \(size.height)" }

    /// A point of the straightened frame (0...1 each way) on screen.
    public func screen(fromStraightened point: CGPoint) -> CGPoint {
        let oriented = real.oriented(fromStraightened: CGPoint(x: point.x * real.oriented.width, y: point.y * real.oriented.height))
        let out = display.output(fromStraightened: oriented, size: image.size)
        return CGPoint(x: image.minX + out.x, y: image.minY + out.y)
    }

    /// A screen position as a point of the straightened frame, normalised: what `crop.drag` takes as `from` and `to`.
    public func straightened(fromScreen point: CGPoint) -> CGPoint {
        let oriented = display.straightened(fromOutput: CGPoint(x: point.x - image.minX, y: point.y - image.minY), size: image.size)
        let turned = real.straightened(fromOriented: oriented)
        return CGPoint(x: real.oriented.width == 0 ? 0 : turned.x / real.oriented.width,
                       y: real.oriented.height == 0 ? 0 : turned.y / real.oriented.height)
    }

    /// The crop's corners on screen, clockwise from the top left.
    public var quad: [CGPoint] {
        let r = real.crop
        return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
            .map(screen(fromStraightened:))
    }

    /// The eight handles on screen: corners and edge midpoints of the crop rectangle.
    public var handles: [(name: String, at: CGPoint)] {
        let r = real.crop
        let (xs, ys) = ([r.minX, r.midX, r.maxX], [r.minY, r.midY, r.maxY])
        let grid: [(String, Int, Int)] = [("topLeft", 0, 0), ("top", 1, 0), ("topRight", 2, 0), ("right", 2, 1),
                                          ("bottomRight", 2, 2), ("bottom", 1, 2), ("bottomLeft", 0, 2), ("left", 0, 1)]
        return grid.map { ($0.0, screen(fromStraightened: CGPoint(x: xs[$0.1], y: ys[$0.2]))) }
    }

    /// The rule-of-thirds lines inside the frame, as segments on screen.
    public var thirds: [(CGPoint, CGPoint)] {
        let q = quad
        func lerp(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t) }
        return [1.0 / 3, 2.0 / 3].flatMap { t in
            [(lerp(q[0], q[1], t), lerp(q[3], q[2], t)), (lerp(q[0], q[3], t), lerp(q[1], q[2], t))]
        }
    }

    /// What a mouse-down at `point` takes hold of: the nearest handle within `radius`, else the inside ("move"), else nothing.
    /// The radius never grows past a quarter of the frame's smaller side, so a small crop can still be moved.
    public func hit(at point: CGPoint, radius: CGFloat) -> String? {
        let q = quad
        let bounds = (xs: q.map(\.x), ys: q.map(\.y))
        let smaller = min((bounds.xs.max() ?? 0) - (bounds.xs.min() ?? 0), (bounds.ys.max() ?? 0) - (bounds.ys.min() ?? 0))
        let reach = min(radius, smaller / 4)
        let nearest = handles.map { ($0.name, hypot($0.at.x - point.x, $0.at.y - point.y)) }.filter { $0.1 <= reach }.min { $0.1 < $1.1 }
        if let nearest { return nearest.0 }
        return Self.inside(point, of: q) ? Self.move : nil
    }

    /// A convex quad: the point is on the same side of every edge.
    public static func inside(_ point: CGPoint, of quad: [CGPoint]) -> Bool {
        guard quad.count >= 3 else { return false }
        var signs = Set<Bool>()
        for i in quad.indices {
            let (a, b) = (quad[i], quad[(i + 1) % quad.count])
            let cross = (b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x)
            if cross != 0 { signs.insert(cross > 0) }
        }
        return signs.count <= 1
    }

    /// The whole frame, no straightening and (when Reset clears them) no flips: nothing for Reset to do.
    public static func isUncropped(_ document: String?) -> Bool {
        guard let document, let geometry = EditGeometry(settings: document, source: CGSize(width: 1, height: 1)) else { return true }
        let flipped = CropFrame.resetAlsoClearsFlips && (geometry.flipH || geometry.flipV)
        return geometry.angle == 0 && geometry.crop == CGRect(x: 0, y: 0, width: 1, height: 1) && !flipped
    }

    /// The `[x0, y0, x1, y1]` of a document's crop rectangle without a picture to draw it on (the drag's `start`).
    public static func rect(of document: String?) -> [Double] {
        guard let document, let geometry = EditGeometry(settings: document, source: CGSize(width: 1, height: 1)) else { return [0, 0, 1, 1] }
        let r = geometry.crop
        return [r.minX, r.minY, r.maxX, r.maxY]
    }
}

/// What the crop tool shows for this photo: its tools, or why not.
public enum CropToolState: Equatable {
    /// The refusal is still being read (off the main actor): no handles, nothing is sent.
    case checking
    /// The crop commands are refused for this photo: the words say why.
    case refused(String)
    /// The engine holds no document here (the CLI path): no crop commands exist.
    case unavailable
    case ready

    @MainActor
    public static func of(_ session: any EditSessioning) -> CropToolState {
        guard session.cropRefusalKnown else { return .checking }
        if let reason = session.cropRefusal { return .refused(reason) }
        return session.document == nil ? .unavailable : .ready
    }

    public var message: String? {
        switch self {
        case .checking: CropWords.checking
        case let .refused(reason): reason
        case .unavailable: CropWords.unavailable
        case .ready: nil
        }
    }
}

/// The crop tool of one loupe: whether it was asked for, and the drag driver of the session it works on.
@MainActor
@Observable
public final class CropToolModel {
    public private(set) var wanted = false
    /// The straighten line-drag is the pointer's job (instead of moving the frame) while this is on.
    public var levelMode = false
    /// SR1: the straighten ruler is the pointer's job instead: the same line-drag, the angle following the pointer.
    public var rulerMode = false
    @ObservationIgnored public private(set) var driver: CropDragDriver?
    @ObservationIgnored private var driverSession: (any EditSessioning)?
    @ObservationIgnored public private(set) var levelDriver: LevelLineDriver?
    @ObservationIgnored private var levelSession: (any EditSessioning)?
    @ObservationIgnored private let idle: Duration

    /// The key that swaps the shape's width and height (the same as the Swap button); it lives in `LoupeShortcut`.
    public static var swapKey: String { LoupeShortcut.swapCropShape.key }

    /// Swap button and key: one `crop.rotateAspect`, always (the engine refits a free crop to its swapped shape too).
    public static func swapShape(_ session: any EditSessioning) {
        Task { _ = try? await session.rotateShape() }
    }

    public init(idle: Duration = .milliseconds(1500)) { self.idle = idle }

    public var isDragging: Bool { driver?.isDragging == true }

    public func open() { wanted = true }

    /// Why the last rotate or flip did not happen, in a plain sentence; nil after the next one that works or when the tool closes.
    public private(set) var turnMessage: String?

    public func turn(_ turn: CropTurn, on session: any EditSessioning) async {
        do {
            try await session.turn(turn)
            turnMessage = nil
        } catch let refused as CropRefused {
            turnMessage = refused.reason
        } catch {
            turnMessage = CropWords.turnFailed
        }
    }

    /// The tool closes: a drag still going ends where it is (as one step).
    public func close() {
        wanted = false
        turnMessage = nil
        levelMode = false
        rulerMode = false
        driver?.end()
        levelDriver?.cancel()
    }

    /// Enter / Apply: the tool closes and every crop edit made stays (a drag going ends where it is). False when the tool was not open.
    public func apply() -> Bool {
        guard wanted else { return false }
        close()
        return true
    }

    /// The window or the app lost focus: a drag still going ends where it is.
    public func focusLost() {
        driver?.end()
        levelDriver?.cancel()
    }

    /// Esc: a drag going is cancelled; else an open tool closes. False when there was nothing for Esc to do here.
    public func escape() -> Bool {
        if let levelDriver, levelDriver.isDragging {
            levelDriver.cancel()
            return true
        }
        if let driver, driver.isDragging {
            driver.cancel()
            return true
        }
        guard wanted else { return false }
        close()
        return true
    }

    /// The line-drag driver for the session the tool works on (another photo drops the old one's line).
    public func levelDriver(for session: any EditSessioning) -> LevelLineDriver {
        if let levelDriver, levelSession === session { return levelDriver }
        levelDriver?.cancel()
        let made = LevelLineDriver(session: session)
        (levelDriver, levelSession) = (made, session)
        return made
    }

    /// The driver for the session the tool works on; another session (another photo) ends the old one's drag first.
    public func driver(for session: any EditSessioning) -> CropDragDriver {
        if let driver, driverSession === session { return driver }
        driver?.end()
        let made = CropDragDriver(session: session, idle: idle, currentRect: { [weak session] in CropFrame.rect(of: session?.document) })
        (driver, driverSession) = (made, session)
        return made
    }
}

/// The crop tool's own words (PLACEHOLDER until the user supplies them); EditWords shows the same ones on the Mac.
public enum CropWords {
    public static let checking = "Checking this photo's crop…"
    public static let unavailable = "Cropping isn't available for this photo here."
    public static let turnFailed = "That turn or flip didn't work, and the photo is unchanged."
    public static let shapeOriginal = "Original"
    public static let shapeFree = "Free"
    public static let shapeCurrent = "Current"
}
