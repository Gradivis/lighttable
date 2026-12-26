//
//  SuperDenoiseSettings.swift
//  LightTable
//
//  Slice RF2, Super Denoise in the Detail panel: the pure parts. The photo's own setting (`lt:superDenoise` in its
//  sidecar), the per-pixel mix of the plain picture and the Super Denoise one, and the row's job state. The picture of
//  the derived DNG is made with the same edits and mixed in display space as A * (1 - t) + B * t, t = Amount / 100.
//

import Foundation
import LightTableKit

// SuperDenoiseSettings itself lives in LightTableKit since HIST2 (it is part of EditState).

/// The per-pixel mix of two RGBA8 pictures of the same size, in plain Swift.
enum PixelBlend {
    /// A * (1 - t) + B * t on every channel, alpha too (premultiplied stays premultiplied). t at or below 0 is A, at or
    /// above 1 is B; pictures that differ in size or layout give A. The result keeps A's request id.
    static func lerp(a: RenderedImage, b: RenderedImage, t: Double) -> RenderedImage {
        guard t > 0, a.width == b.width, a.height == b.height, a.stride == b.stride,
              a.rgba.count >= a.stride * a.height, b.rgba.count >= a.stride * a.height else { return a }
        guard t < 1 else {
            var out = b
            out.requestID = a.requestID
            return out
        }
        let weight = Int((t * 256).rounded())
        let rowBytes = a.width * 4
        var mixed = a.rgba
        mixed.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
            b.rgba.withUnsafeBytes { (other: UnsafeRawBufferPointer) in
                let o = out.bindMemory(to: UInt8.self)
                let q = other.bindMemory(to: UInt8.self)
                for row in 0..<a.height {
                    let start = row * a.stride
                    for index in start..<(start + rowBytes) {
                        let from = Int(o[index])
                        o[index] = UInt8(truncatingIfNeeded: from + (((Int(q[index]) - from) * weight + 128) >> 8))
                    }
                }
            }
        }
        return RenderedImage(width: a.width, height: a.height, stride: a.stride, rgba: mixed, requestID: a.requestID)
    }

    /// The arguments for the derived file's picture: the same edits on the same settings document, named explicitly (the
    /// derived DNG has no sidecar of its own). Any document already named is replaced; nil leaves the arguments as they are.
    static func arguments(_ arguments: [String], document: String?) -> [String] {
        guard let document else { return arguments }
        var rest = arguments
        if let index = rest.firstIndex(of: EditSession.documentFlag) {
            rest.removeSubrange(index..<min(index + 2, rest.endIndex))
        }
        return [EditSession.documentFlag, document] + rest
    }
}

/// The Super Denoise row's job for the photo on screen. The view only draws it.
enum SuperDenoiseRowState: Equatable, Sendable {
    case idle
    /// Asked for, and the one-time setup must come first.
    case needsSetup
    case settingUp(Double?)
    /// Denoising, then finishing; nil is an indeterminate bar.
    case denoising(Double?)
    /// The derived file is there and fresh: the picture mixes it in.
    case ready
    case failed(String)

    static let setupText = "Setting up Neural Denoise (one time)"

    var isRunning: Bool {
        switch self {
        case .needsSetup, .settingUp, .denoising: return true
        case .idle, .ready, .failed: return false
        }
    }

    /// The bar's value, nil for an indeterminate one (only while running).
    var fraction: Double? {
        switch self {
        case let .settingUp(fraction), let .denoising(fraction): return fraction
        case .needsSetup, .idle, .ready, .failed: return nil
        }
    }

    /// The words beside the bar, or the failure; nil when there is nothing to say.
    var text: String? {
        switch self {
        case .needsSetup, .settingUp: return Self.setupText
        case .denoising: return DenoiseWords.generating
        case let .failed(message): return message
        case .idle, .ready: return nil
        }
    }

    mutating func start(isSetUp: Bool) { self = isSetUp ? .denoising(nil) : .needsSetup }

    mutating func heard(_ progress: SuperDenoiseProgress) {
        guard isRunning else { return }
        switch progress.phase {
        case .settingUp: self = .settingUp(progress.fraction)
        case .denoising, .finishing: self = .denoising(progress.fraction)
        }
    }

    mutating func finished() { self = .ready }

    /// A cancel is back to idle; anything else is said plainly.
    mutating func failed(_ error: Error) {
        if error is CancellationError { self = .idle; return }
        self = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
    }

    mutating func reset() { self = .idle }
}
