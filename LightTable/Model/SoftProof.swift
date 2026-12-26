//
//  SoftProof.swift
//  LightTable
//
//  SP1: soft proofing in the loupe. View state only: the switch and its settings never reach the
//  edit, picks.json or the undo stack; the picture on screen is converted after the engine has rendered it. The
//  conversion is ColorSync's, through a 33³ table built once per setting (SoftProofTransform), because the LightCraft
//  engine's own proof is not reachable through LightTable's engine boundary and has no black point compensation.
//  SP3's Export for Print converts through the same profile, intent and black point compensation (`SoftProofSettings`).
//

import AppKit
import ColorSync
import Foundation
import Observation
import simd

/// PERF-A: what the loupe's proof tasks are keyed by. With Soft Proof off nothing is proofed, so the picture (which
/// changes with every hover preview and render) must not restart the task: only an active proof depends on it.
enum SoftProofAsk {
    static func source(proofing: Bool, of image: NSImage?) -> ObjectIdentifier? {
        proofing ? image.map(ObjectIdentifier.init) : nil
    }
}

/// The rendering intent of the conversion to the printer.
enum ProofIntent: String, CaseIterable, Codable, Sendable {
    case perceptual, relative
}

/// What the picture is proofed against and how. Kept in preferences.json's `ui` map as `softProof` (JSON text).
struct SoftProofSettings: Equatable, Hashable, Sendable, Codable {
    /// The one printer profile macOS ships (the only one of the printer class in /System/Library/ColorSync/Profiles).
    static let genericProfile = URL(fileURLWithPath: "/System/Library/ColorSync/Profiles/Generic CMYK Profile.icc")

    /// A printer or paper profile chosen by hand; nil is `genericProfile`.
    var profilePath: String?
    var intent: ProofIntent = .perceptual
    /// Maps the photo's black to the paper's darkest black (relative colorimetric only; perceptual already does).
    var blackPointCompensation = true
    /// Shows the ink's black as the print has it, instead of stretching it to the screen's black.
    var simulatePaperInk = false
    /// Paints what the printer cannot hold in `SoftProofTransform.warningColour`.
    var gamutWarning = false

    init() {}

    var profile: URL { profilePath.map { URL(fileURLWithPath: $0) } ?? Self.genericProfile }
    var usesBlackPointCompensation: Bool { blackPointCompensation && intent == .relative }

    private enum CodingKeys: String, CodingKey { case profilePath, intent, blackPointCompensation, simulatePaperInk, gamutWarning }

    /// Each field on its own: one of another shape (or an intent a newer LightTable knows) reads as its default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        profilePath = (try? c.decodeIfPresent(String.self, forKey: .profilePath)).flatMap { $0 }.flatMap { $0.isEmpty ? nil : $0 }
        intent = (try? c.decodeIfPresent(ProofIntent.self, forKey: .intent)).flatMap { $0 } ?? .perceptual
        blackPointCompensation = (try? c.decodeIfPresent(Bool.self, forKey: .blackPointCompensation)).flatMap { $0 } ?? true
        simulatePaperInk = (try? c.decodeIfPresent(Bool.self, forKey: .simulatePaperInk)).flatMap { $0 } ?? false
        gamutWarning = (try? c.decodeIfPresent(Bool.self, forKey: .gamutWarning)).flatMap { $0 } ?? false
    }

    var text: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// Nil when the text is not a JSON object.
    init?(text: String) {
        guard let decoded = try? JSONDecoder().decode(SoftProofSettings.self, from: Data(text.utf8)) else { return nil }
        self = decoded
    }
}

struct SoftProofError: Error, Equatable {
    var message: String
}

/// The proof of one profile and setting: for each colour of a 33³ grid over sRGB, the colour the print shows (sRGB) and
/// how far the printer moves it (ΔE76 of its relative colorimetric round trip). Building one takes a few milliseconds.
struct SoftProofTransform: Sendable {
    static let grid = 33
    /// ΔE76 above which a colour counts as outside the printer's gamut. In-gamut colours of the generic profile come back
    /// within about 1.5; its saturated sRGB primaries move by 30 and more.
    static let gamutTolerance: Float = 4
    /// Lightroom's destination gamut warning: red.
    static let warningColour: SIMD3<Float> = [1, 0, 0]

    let settings: SoftProofSettings
    /// The profile's own description ("Generic CMYK Profile").
    let profileName: String
    /// grid³ entries of r, g, b (sRGB-encoded, 0...1) and ΔE, at index ((r * grid) + g) * grid + b.
    let table: [Float]

    init(settings: SoftProofSettings) throws {
        self.settings = settings
        let printer = try Self.printerProfile(settings.profile)
        let channels = try Self.channels(of: printer)
        profileName = (ColorSyncProfileCopyDescriptionString(printer)?.takeRetainedValue() as String?) ?? settings.profile.lastPathComponent
        let srgb = try Self.named(kColorSyncSRGBProfile)
        let xyz = try Self.named(kColorSyncGenericXYZProfile)
        let relative = Self.constant(kColorSyncRenderingIntentRelative)
        let intent = settings.intent == .relative ? relative : Self.constant(kColorSyncRenderingIntentPerceptual)

        let n = Self.grid
        var grid = [Float]()
        grid.reserveCapacity(n * n * n * 3)
        for r in 0..<n { for g in 0..<n { for b in 0..<n { grid += [r, g, b].map { Float($0) / Float(n - 1) } } } }

        let toXYZ = try Self.transform(from: srgb, to: xyz, intent: relative)
        let original = try Self.convert(toXYZ, grid, from: 3, to: 3)
        let white = SIMD3(try Self.convert(toXYZ, [1, 1, 1], from: 3, to: 3))
        let deviceOfBlack = try Self.convert(try Self.transform(from: srgb, to: printer, intent: relative), [0, 0, 0], from: 3, to: channels)
        let printerToXYZ = try Self.transform(from: printer, to: xyz, intent: relative)
        let inkBlack = SIMD3(try Self.convert(printerToXYZ, deviceOfBlack, from: channels, to: 3))

        // Black point compensation as Adobe's: XYZ scaled so the photo's black lands on the ink's black. ColorSync's own
        // (kColorSyncBlackPointCompensation) turns the generic profile's white blue.
        let sent = settings.usesBlackPointCompensation
            ? Self.map(original) { inkBlack + $0 * (white - inkBlack) / white } : original
        let device = try Self.convert(try Self.transform(from: xyz, to: printer, intent: intent), sent, from: 3, to: channels)
        var printed = try Self.convert(printerToXYZ, device, from: channels, to: 3)
        if !settings.simulatePaperInk {
            printed = Self.map(printed) { simd_max(($0 - inkBlack) * white / (white - inkBlack), .zero) }
        }
        let shown = try Self.convert(try Self.transform(from: xyz, to: srgb, intent: relative), printed, from: 3, to: 3)

        let colorimetric = settings.intent == .relative
            ? device : try Self.convert(try Self.transform(from: xyz, to: printer, intent: relative), sent, from: 3, to: channels)
        let roundTrip = try Self.convert(printerToXYZ, colorimetric, from: channels, to: 3)

        var table = [Float](repeating: 0, count: n * n * n * 4)
        for i in 0..<(n * n * n) {
            for k in 0..<3 { table[i * 4 + k] = min(max(shown[i * 3 + k], 0), 1) }
            let a = Self.lab(SIMD3(sent[i * 3], sent[i * 3 + 1], sent[i * 3 + 2]), white: white)
            let b = Self.lab(SIMD3(roundTrip[i * 3], roundTrip[i * 3 + 1], roundTrip[i * 3 + 2]), white: white)
            table[i * 4 + 3] = simd_length(a - b)
        }
        self.table = table
    }

    /// The proofed colour of an sRGB-encoded colour (0...1), and whether the printer can hold it (trilinear).
    func proof(_ rgb: SIMD3<Float>) -> (rgb: SIMD3<Float>, inGamut: Bool) {
        let n = Self.grid
        let f = simd_clamp(rgb, .zero, SIMD3(repeating: 1)) * Float(n - 1)
        let i0 = SIMD3<Int>(min(Int(f.x), n - 2), min(Int(f.y), n - 2), min(Int(f.z), n - 2))
        let t = f - SIMD3<Float>(Float(i0.x), Float(i0.y), Float(i0.z))
        var acc = SIMD4<Float>.zero
        for corner in 0..<8 {
            let bit = SIMD3<Int>(corner >> 2 & 1, corner >> 1 & 1, corner & 1)
            let w = (bit.x == 1 ? t.x : 1 - t.x) * (bit.y == 1 ? t.y : 1 - t.y) * (bit.z == 1 ? t.z : 1 - t.z)
            let index = (((i0.x + bit.x) * n + i0.y + bit.y) * n + i0.z + bit.z) * 4
            acc += w * SIMD4(table[index], table[index + 1], table[index + 2], table[index + 3])
        }
        return (SIMD3(acc.x, acc.y, acc.z), acc.w <= Self.gamutTolerance)
    }

    /// The picture as the print would show it, 8-bit sRGB; what the printer cannot hold in the warning colour when the
    /// settings ask for it. Nil only if no bitmap could be made.
    func apply(to image: CGImage) -> CGImage? {
        let (width, height) = (image.width, image.height)
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return nil }
        let rowBytes = context.bytesPerRow
        let warn = settings.gamutWarning
        // Unchecked: each row is written by one iteration only.
        let base = UncheckedPointer(raw: data.assumingMemoryBound(to: UInt8.self))
        DispatchQueue.concurrentPerform(iterations: height) { y in
            let row = base.raw + y * rowBytes
            for x in 0..<width {
                let p = row + x * 4
                let alpha = Float(p[3])
                guard alpha > 0 else { continue }
                let scale = alpha / 255
                let rgb = SIMD3<Float>(Float(p[0]), Float(p[1]), Float(p[2])) / 255 / scale
                let proofed = proof(rgb)
                let out = (warn && !proofed.inGamut ? Self.warningColour : proofed.rgb) * scale * 255
                p[0] = UInt8(min(max(out.x.rounded(), 0), 255))
                p[1] = UInt8(min(max(out.y.rounded(), 0), 255))
                p[2] = UInt8(min(max(out.z.rounded(), 0), 255))
            }
        }
        return context.makeImage()
    }

    // MARK: ColorSync

    private struct UncheckedPointer: @unchecked Sendable { let raw: UnsafeMutablePointer<UInt8> }

    static func constant(_ value: Unmanaged<CFString>?) -> CFString { value!.takeUnretainedValue() }

    static func named(_ name: Unmanaged<CFString>?) throws -> ColorSyncProfile {
        guard let profile = ColorSyncProfileCreateWithName(constant(name))?.takeRetainedValue() else {
            throw SoftProofError(message: SoftProofWords.systemProfileMissing)
        }
        return profile
    }

    static func printerProfile(_ url: URL) throws -> ColorSyncProfile {
        guard let profile = ColorSyncProfileCreateWithURL(url as CFURL, nil)?.takeRetainedValue() else {
            throw SoftProofError(message: SoftProofWords.unreadable(url.lastPathComponent))
        }
        return profile
    }

    /// The device channels of a profile that can stand for a printer: CMYK, RGB, grey, CMY or 2 to 15 colours. Device links,
    /// abstract and named-colour profiles cannot.
    static func channels(of profile: ColorSyncProfile) throws -> Int {
        guard let header = ColorSyncProfileCopyHeader(profile)?.takeRetainedValue() as Data?, header.count >= 20 else {
            throw SoftProofError(message: SoftProofWords.notAPrinterProfile)
        }
        // ColorSync hands the header back with its 32-bit fields in host order ("KYMC" for CMYK on this Mac).
        let signature = { (offset: Int) -> String in
            let word = header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
            return String(decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: word >> $0) }, as: UTF8.self)
        }
        let deviceClass = signature(12)
        let space = signature(16)
        guard !["link", "abst", "nmcl"].contains(deviceClass) else { throw SoftProofError(message: SoftProofWords.notAPrinterProfile) }
        switch space {
        case "CMYK": return 4
        case "RGB ", "CMY ": return 3
        case "GRAY": return 1
        default:
            if space.hasSuffix("CLR"), let count = Int(String(space.prefix(1)), radix: 16), (2...15).contains(count) { return count }
            throw SoftProofError(message: SoftProofWords.notAPrinterProfile)
        }
    }

    static func transform(from source: ColorSyncProfile, to destination: ColorSyncProfile, intent: CFString) throws -> ColorSyncTransform {
        let step = { (profile: ColorSyncProfile, tag: Unmanaged<CFString>?) -> NSDictionary in
            [constant(kColorSyncProfile): profile, constant(kColorSyncRenderingIntent): intent,
             constant(kColorSyncTransformTag): constant(tag), constant(kColorSyncBlackPointCompensation): kCFBooleanFalse!]
        }
        let sequence = [step(source, kColorSyncTransformDeviceToPCS), step(destination, kColorSyncTransformPCSToDevice)] as CFArray
        guard let made = ColorSyncTransformCreate(sequence, nil)?.takeRetainedValue() else {
            throw SoftProofError(message: SoftProofWords.notAPrinterProfile)
        }
        return made
    }

    static func convert(_ transform: ColorSyncTransform, _ values: [Float], from: Int, to: Int) throws -> [Float] {
        let count = values.count / from
        var out = [Float](repeating: 0, count: count * to)
        let layout = ColorSyncDataLayout(kColorSyncAlphaNone.rawValue)
        let done = values.withUnsafeBytes { source in
            out.withUnsafeMutableBytes { destination in
                ColorSyncTransformConvert(transform, count, 1, destination.baseAddress!, kColorSync32BitFloat, layout, count * to * 4,
                                          source.baseAddress!, kColorSync32BitFloat, layout, count * from * 4, nil)
            }
        }
        guard done else { throw SoftProofError(message: SoftProofWords.notAPrinterProfile) }
        return out
    }

    private static func map(_ xyz: [Float], _ change: (SIMD3<Float>) -> SIMD3<Float>) -> [Float] {
        var out = xyz
        for i in stride(from: 0, to: xyz.count, by: 3) {
            let v = change(SIMD3(xyz[i], xyz[i + 1], xyz[i + 2]))
            (out[i], out[i + 1], out[i + 2]) = (v.x, v.y, v.z)
        }
        return out
    }

    /// CIE L*a*b* of an XYZ colour against `white`.
    static func lab(_ xyz: SIMD3<Float>, white: SIMD3<Float>) -> SIMD3<Float> {
        let e: Float = 216.0 / 24389.0
        let f = (xyz / white).map { $0 > e ? cbrt($0) : ($0 * 24389.0 / 27.0 + 16) / 116 }
        return SIMD3(116 * f.y - 16, 500 * (f.x - f.y), 200 * (f.y - f.z))
    }
}

private extension SIMD3 where Scalar == Float {
    func map(_ change: (Float) -> Float) -> SIMD3<Float> { SIMD3(change(x), change(y), change(z)) }
}

/// SP1: the loupe's soft proof switch and its settings (one for the app, like the side panels' switch). The switch
/// starts off at every launch and goes off when the loupe closes; the settings are kept in preferences.json.
@MainActor
@Observable
final class SoftProofModel {
    static let shared = SoftProofModel(ui: .shared)

    var isOn = false
    var settings: SoftProofSettings {
        didSet {
            guard settings != oldValue else { return }
            ui.softProof = settings
            rebuild()
        }
    }

    /// The proof for `settings`, nil while it cannot be made (`problem` says why).
    private(set) var transform: SoftProofTransform?
    private(set) var problem: String?

    @ObservationIgnored private let ui: UISettings

    init(ui: UISettings) {
        self.ui = ui
        settings = ui.softProof
        rebuild()
    }

    func toggle() { isOn.toggle() }

    /// Back to the generic printer profile.
    func useGenericProfile() { settings.profilePath = nil }

    func useProfile(at url: URL) { settings.profilePath = url.path }

    private func rebuild() {
        do {
            transform = try SoftProofTransform(settings: settings)
            problem = nil
        } catch {
            transform = nil
            problem = (error as? SoftProofError)?.message ?? SoftProofWords.notAPrinterProfile
        }
    }

    /// The proof of `image` as an NSImage of the same size, off the main thread; nil if it could not be made.
    nonisolated static func proofed(_ image: NSImage, with transform: SoftProofTransform) async -> NSImage? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let size = image.size
        return await Task.detached(priority: .userInitiated) {
            transform.apply(to: cg).map { NSImage(cgImage: $0, size: size) }
        }.value
    }
}

// PLACEHOLDER WORDING: The user to change.
enum SoftProofWords {
    static let title = "Soft Proof"
    static let menuItem = "Soft Proof"
    static let railName = "Soft Proof"
    static let railOnHelp = "Soft Proof is on: the photo shows as the print would. Click to turn it off (⌘Y)."
    static let railOffHelp = "Show the photo as the print would, through a printer profile (⌘Y). Nothing in the edit changes."
    static let notice = "SOFT PROOF"
    static let viewOnly = "View only: nothing in the edit changes."
    static let genericProfile = "Generic printer (macOS)"
    static let chooseProfile = "Choose a Profile File…"
    static let profileHelp = "The printer or paper profile to proof against. Without one from your lab, the generic printer profile macOS ships stands in."
    static let perceptual = "Perceptual"
    static let relative = "Relative Colorimetric"
    static let intentHelp = "Perceptual squeezes every colour in, keeping how they relate; Relative Colorimetric keeps the colours the printer can hold and clips the rest."
    static let blackPoint = "Black Point Compensation"
    static let blackPointHelp = "Maps the photo's black to the paper's darkest black, so shadow detail is kept. Relative Colorimetric only: Perceptual already does this."
    static let paperInk = "Simulate Paper & Ink"
    static let paperInkHelp = "Shows the ink's black as the print has it, greyer than the screen's black. The paper is shown white, never its own colour."
    static let gamutWarning = "Gamut Warning"
    static let gamutWarningHelp = "Paints in red what the printer cannot hold."
    static let turnOff = "Turn off Soft Proof"
    static let options = "Options"
    static let systemProfileMissing = "A colour profile macOS should have is missing."
    static let notAPrinterProfile = "That file is not a printer or paper profile that can be proofed against."
    static func unreadable(_ name: String) -> String { "“\(name)” could not be read as a colour profile." }
    static func intentName(_ intent: ProofIntent) -> String { intent == .perceptual ? perceptual : relative }
}
