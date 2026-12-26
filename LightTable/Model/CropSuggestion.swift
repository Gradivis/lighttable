//
//  CropSuggestion.swift
//  LightTable
//
//  V6 (slice 11): the crop tool's two suggestions, a crop round the subject and a Level from the
//  horizon, turned from the upright photo Vision read into the frame the crop commands use (the document's rotate and
//  straighten). Rule A: shown with a tick and a cross, never applied by themselves; a tick is one `crop.set` or one
//  straighten, so one undo step. The same file is in LightTable Mobile; keep the two alike.
//

import CoreGraphics
import Foundation
import LightTableKit
import PhotoSense

enum CropSuggestion {
    /// CROP-HINTS-OFF: Settings › Editor Features › Crop, off until turned on. Off, no photo is read for them.
    static let preferencesKey = "cropSuggestions"

    /// `reading` (what reads a photo for suggestions, or what it read) while the switch is on, else nil: nothing is read or drawn.
    static func offered<Reading>(_ reading: Reading?, on: Bool = UISettings.shared.cropSuggestions) -> Reading? { on ? reading : nil }

    /// What Vision found on the upright photo: the subject (top-left, 0...1) and the straighten that levels the horizon.
    struct Hints: Equatable, Sendable {
        var subject: CGRect?
        var level: Double?
        /// The upright photo's size (only its shape counts).
        var size: CGSize
    }

    /// Reads the upright thumbnail; `record` (a stored analysis) saves the subject read when it has one.
    static func hints(_ file: URL, record: VisionRecord? = nil) async -> Hints? {
        guard let image = PhotoLook.image(file) else { return nil }
        var subject = record.flatMap(Framing.subject(of:))
        if subject == nil, let attention = try? await VisionRequests.saliency(image).attention {
            subject = Framing.subject(of: VisionRecord(attention: attention))
        }
        let horizon = try? await VisionRequests.horizon(image)
        return Hints(subject: subject, level: Framing.level(horizon ?? nil), size: CGSize(width: image.width, height: image.height))
    }

    /// The suggested crop, `[x0, y0, x1, y1]` normalised to the straightened frame (as `crop.set` takes it), in the aspect
    /// lock's shape when there is one; nil when there is none or the crop already is it.
    static func crop(_ hints: Hints, document: String?) -> [Double]? {
        guard let subject = hints.subject, let document, let geometry = EditGeometry(settings: document, source: hints.size) else { return nil }
        let size = hints.size
        let corners = [CGPoint(x: subject.minX, y: subject.minY), CGPoint(x: subject.maxX, y: subject.minY),
                       CGPoint(x: subject.maxX, y: subject.maxY), CGPoint(x: subject.minX, y: subject.maxY)]
            .map { geometry.straightened(fromOriented: geometry.oriented(fromSource: CGPoint(x: $0.x * size.width, y: $0.y * size.height))) }
        let frame = geometry.oriented
        guard frame.width > 0, frame.height > 0, let x0 = corners.map(\.x).min(), let x1 = corners.map(\.x).max(),
              let y0 = corners.map(\.y).min(), let y1 = corners.map(\.y).max() else { return nil }
        let inFrame = CGRect(x: x0 / frame.width, y: y0 / frame.height, width: (x1 - x0) / frame.width, height: (y1 - y0) / frame.height)
        let shape = CropFrame.shapeLock(of: document).map { Double($0.w) / Double($0.h) }
        guard let rect = Framing.crop(around: inFrame, in: frame, shape: shape) else { return nil }
        let now = geometry.crop
        let same = abs(rect.minX - now.minX) < 0.005 && abs(rect.minY - now.minY) < 0.005 && abs(rect.maxX - now.maxX) < 0.005 && abs(rect.maxY - now.maxY) < 0.005
        return same ? nil : [rect.minX, rect.minY, rect.maxX, rect.maxY]
    }

    /// The straighten angle (degrees, clockwise positive) that levels the horizon in the document's rotate; nil when
    /// there is none or the angle already is it. A quarter turn keeps the tilt, a flip turns it the other way.
    static func level(_ hints: Hints, document: String?) -> Double? {
        guard let upright = hints.level, let document, let geometry = EditGeometry(settings: document, source: hints.size) else { return nil }
        let centre = CGPoint(x: hints.size.width / 2, y: hints.size.height / 2)
        let radians = upright * .pi / 180
        // The horizon on the upright photo (y down): the line this straighten makes level.
        let along = CGPoint(x: centre.x + cos(radians) * 100, y: centre.y - sin(radians) * 100)
        let (a, b) = (geometry.oriented(fromSource: centre), geometry.oriented(fromSource: along))
        var tilt = (atan2(b.y - a.y, b.x - a.x) * 180 / .pi).truncatingRemainder(dividingBy: 90)
        if tilt > 45 { tilt -= 90 } else if tilt < -45 { tilt += 90 }
        let angle = (-tilt * 100).rounded() / 100
        return abs(angle - geometry.angle) < 0.05 ? nil : angle
    }

    static func cropParams(_ rect: [Double]) -> String {
        #"{"rect":[\#(rect.map { String($0) }.joined(separator: ","))]}"#
    }
}
