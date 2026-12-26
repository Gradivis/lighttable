//
//  GoldenHarness.swift
//  LightTableKit
//
//  S0b: compares a rendered picture with a golden one, with a tolerance (a failure means "the look changed", to be
//  reviewed, not necessarily a bug). Goldens are stored in a trivial format (`LTG1 <w> <h>`, newline, RGBA8) so no image
//  library is needed and a diff is a byte comparison. Recording is explicit and never happens by itself.
//

import Foundation

public enum GoldenHarness {
    public struct Tolerance: Equatable, Sendable {
        /// The largest allowed difference in any one channel of any one pixel (0 to 255).
        public var channel: Int
        /// The largest allowed share of pixels that differ by more than `channel` in some channel (0 to 1).
        public var pixels: Double
        public init(channel: Int = 0, pixels: Double = 0) {
            self.channel = channel
            self.pixels = pixels
        }
        public static let exact = Tolerance()
    }

    public enum Outcome: Equatable, Sendable {
        case matches
        /// No golden of that name yet: nothing is written unless recording was asked for.
        case missing
        case sizeDiffers(golden: String, rendered: String)
        case differs(worstChannel: Int, share: Double)
        case unreadableGolden
        case recorded
    }

    public static func fileURL(named name: String, in folder: URL) -> URL { folder.appending(path: name + ".ltg") }

    /// Encodes a picture as a golden file's bytes.
    public static func encode(_ image: RenderedImage) -> Data {
        var out = Data("LTG1 \(image.width) \(image.height)\n".utf8)
        for y in 0..<image.height {
            let start = image.rgba.startIndex + y * image.stride
            out.append(image.rgba[start..<start + image.width * 4])
        }
        return out
    }

    /// The width, height and tightly packed RGBA bytes of a golden file, or nil if it is not one.
    public static func decode(_ data: Data) -> (width: Int, height: Int, rgba: Data)? {
        guard let newline = data.firstIndex(of: 0x0A) else { return nil }
        let header = String(decoding: data[data.startIndex..<newline], as: UTF8.self).split(separator: " ")
        guard header.count == 3, header[0] == "LTG1", let width = Int(header[1]), let height = Int(header[2]), width > 0, height > 0 else { return nil }
        let body = data[data.index(after: newline)...]
        guard body.count == width * height * 4 else { return nil }
        return (width, height, Data(body))
    }

    /// Compares `image` with the golden called `name` in `folder`. With `record`, a missing golden is written (never an
    /// existing one overwritten: delete it by hand to re-record).
    public static func check(_ image: RenderedImage, named name: String, in folder: URL, tolerance: Tolerance = .exact, record: Bool = false) throws -> Outcome {
        let url = fileURL(named: name, in: folder)
        guard let stored = try? Data(contentsOf: url) else {
            guard record else { return .missing }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try encode(image).write(to: url, options: .withoutOverwriting)
            return .recorded
        }
        guard let golden = decode(stored) else { return .unreadableGolden }
        guard golden.width == image.width, golden.height == image.height else {
            return .sizeDiffers(golden: "\(golden.width)x\(golden.height)", rendered: "\(image.width)x\(image.height)")
        }
        var worst = 0
        var over = 0
        for y in 0..<image.height {
            let row = image.rgba.startIndex + y * image.stride
            let goldenRow = golden.rgba.startIndex + y * image.width * 4
            for x in 0..<image.width {
                var pixelWorst = 0
                for c in 0..<4 {
                    let a = Int(image.rgba[row + x * 4 + c]), b = Int(golden.rgba[goldenRow + x * 4 + c])
                    pixelWorst = max(pixelWorst, abs(a - b))
                }
                worst = max(worst, pixelWorst)
                if pixelWorst > tolerance.channel { over += 1 }
            }
        }
        let share = Double(over) / Double(image.width * image.height)
        return share <= tolerance.pixels ? .matches : .differs(worstChannel: worst, share: share)
    }
}
