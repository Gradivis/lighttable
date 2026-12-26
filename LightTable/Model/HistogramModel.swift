//
//  HistogramModel.swift
//  LightTable
//
//  HIST1: the Histogram panel's logic. The counts are of the picture the loupe shows at fit (the one it publishes for the
//  Navigator, edits included, Soft Proof too when it is on), sampled into 8-bit sRGB off the main thread. The engine's
//  own per-render histogram is not used:, Histogram. Plain logic, tested without a
//  window (HistogramModelTests); the view is HistogramPanel.swift.
//

import CoreGraphics
import Foundation
import LightTableKit
import Observation

struct Histogram: Equatable, Sendable {
    enum Channel: CaseIterable { case luma, red, green, blue }

    static let bins = 256

    var red = [UInt32](repeating: 0, count: bins)
    var green = [UInt32](repeating: 0, count: bins)
    var blue = [UInt32](repeating: 0, count: bins)
    var luma = [UInt32](repeating: 0, count: bins)

    /// Counts of 8-bit RGBA pixels, alpha ignored. Luma is Rec. 709 on the encoded values, as the screen shows them.
    init(rgba: UnsafeRawBufferPointer, width: Int, height: Int, stride: Int) {
        for y in 0..<height {
            let row = y * stride
            for x in 0..<width {
                let at = row + x * 4
                let r = Int(rgba[at]), g = Int(rgba[at + 1]), b = Int(rgba[at + 2])
                red[r] += 1
                green[g] += 1
                blue[b] += 1
                luma[(54 * r + 183 * g + 19 * b + 128) >> 8] += 1
            }
        }
    }

    /// The picture sampled at no more than `maxSide` pixels on its long edge, drawn into sRGB. Nearest pixel, never
    /// averaged, so a clipped highlight stays clipped.
    static func sampled(_ image: CGImage, maxSide: Int = 512) -> Histogram? {
        SRGBSample.read(image, maxSide: maxSide) { Histogram(rgba: $0, width: $1, height: $2, stride: $3) }
    }

    func counts(_ channel: Channel) -> [UInt32] {
        switch channel {
        case .luma: luma
        case .red: red
        case .green: green
        case .blue: blue
        }
    }

    /// One scale for all four channels, so they compare: the tallest bin of any, the two end bins left out (as in
    /// Lightroom), so a clipped sky or a black border does not flatten the rest. Only when nothing else is counted do the
    /// ends set it.
    var peak: UInt32 {
        let inner = Channel.allCases.map { counts($0).dropFirst().dropLast().max() ?? 0 }.max() ?? 0
        return inner > 0 ? inner : Channel.allCases.map { counts($0).max() ?? 0 }.max() ?? 0
    }

    /// Each bin of `channel` from 0 to 1 on that scale; an end bin taller than it is held to 1.
    func heights(_ channel: Channel) -> [Double] {
        let top = peak
        guard top > 0 else { return [Double](repeating: 0, count: Self.bins) }
        return counts(channel).map { min(1, Double($0) / Double(top)) }
    }
}

/// The picture drawn into 8-bit sRGB RGBA at no more than `maxSide` pixels on its long edge, handed to `body` as
/// (bytes, width, height, stride). Nearest pixel, never averaged, so a clipped highlight stays clipped. Shared by the
/// Histogram and the Vectorscope (VEC1).
enum SRGBSample {
    static func read<T>(_ image: CGImage, maxSide: Int = 512, _ body: (UnsafeRawBufferPointer, Int, Int, Int) -> T) -> T? {
        let scale = min(1, Double(maxSide) / Double(max(image.width, image.height, 1)))
        let width = max(1, Int((Double(image.width) * scale).rounded())), height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        else { return nil }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return nil }
        return body(UnsafeRawBufferPointer(start: data, count: context.bytesPerRow * height), width, height, context.bytesPerRow)
    }
}

typealias HistogramModel = PictureCounter<Histogram>

extension PictureCounter where Value == Histogram {
    convenience init() { self.init { Histogram.sampled($0) } }
    var histogram: Histogram? { value }
}

/// A panel's live count of the picture on screen (the Histogram's, the Vectorscope's). A picture that comes while another
/// is being counted waits, and a newer one replaces it (latest wins), so a slider drag never queues work; counting runs at
/// utility priority off the main thread and never holds up the render or the screen.
@MainActor @Observable
final class PictureCounter<Value: Sendable> {
    private(set) var value: Value?

    @ObservationIgnored private let count: @Sendable (CGImage) async -> Value?
    @ObservationIgnored private var waiting: CGImage?
    @ObservationIgnored private var counting = false
    @ObservationIgnored private var blank = false
    @ObservationIgnored private var settledWaiters: [CheckedContinuation<Void, Never>] = []

    init(count: @escaping @Sendable (CGImage) async -> Value?) {
        self.count = count
    }

    /// The picture on screen now; nil when there is none (another photo is loading), which clears the panel.
    func show(_ image: CGImage?) {
        blank = image == nil
        waiting = image
        if blank { value = nil }
        guard image != nil, !counting else { return }
        counting = true
        Task { await drain() }
    }

    private func drain() async {
        while let image = waiting {
            waiting = nil
            let count = self.count
            let made = await Task.detached(priority: .utility) { await count(image) }.value
            if !blank { value = made }
        }
        counting = false
        let waiters = settledWaiters
        settledWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    /// Returns once nothing is waiting or being counted (tests).
    func settled() async {
        guard counting else { return }
        await withCheckedContinuation { settledWaiters.append($0) }
    }
}

/// FB2-HIST: the five zones across the histogram, as in Lightroom, darkest on the left. Each is one of Basic's tone sliders,
/// moved by dragging across the histogram while the photo is open for editing.
enum HistogramZone: CaseIterable, Equatable {
    case blacks, shadows, exposure, highlights, whites

    var controlID: String {
        switch self {
        case .blacks: "light.blacks"
        case .shadows: "light.shadows"
        case .exposure: "light.exposure"
        case .highlights: "light.highlights"
        case .whites: "light.whites"
        }
    }

    /// Where each zone starts and ends, as fractions of the histogram's width.
    var span: ClosedRange<Double> {
        switch self {
        case .blacks: 0...0.12
        case .shadows: 0.12...0.35
        case .exposure: 0.35...0.65
        case .highlights: 0.65...0.88
        case .whites: 0.88...1
        }
    }

    /// The zone under a point `fraction` of the way across (held to the histogram); a shared edge belongs to the right.
    static func at(_ fraction: Double) -> HistogramZone {
        let held = min(max(fraction, 0), 1)
        return allCases.first { held < $0.span.upperBound } ?? .whites
    }

    /// The value a drag of `translation` points across a histogram `width` wide makes from `start`: the whole width takes
    /// a control from its centre to one end, held to its range and decimals.
    static func dragged(_ control: Control, from start: Double, translation: Double, width: Double) -> Double {
        guard width > 0 else { return control.clamped(start) }
        return control.clamped(start + translation / width * (control.max - control.min) / 2)
    }
}

/// FB2-HIST: one drag across a histogram zone, through the same edit session calls as that zone's slider: every move is
/// part of one gesture (one undo step, the drafting renders), and the end saves and shows a hidden section as the
/// slider's end does.
@MainActor
struct HistogramZoneDrag {
    let zone: HistogramZone
    let control: Control
    /// The control's value when the drag began; every move is measured from it.
    let start: Double

    /// Nil where the photo's control list has no such control.
    init?(_ zone: HistogramZone, session: EditSession) {
        guard let control = session.catalogue[zone.controlID] else { return nil }
        self.zone = zone
        self.control = control
        start = session.edits.value(control)
    }

    func move(_ translation: Double, width: Double, session: EditSession) {
        let value = HistogramZone.dragged(control, from: start, translation: translation, width: width)
        session.edit(gesture: control.id) { $0.set(control, to: value) }
    }

    func end(session: EditSession) {
        session.endGesture()
        session.controlMovedInSection(control.id)
    }

    /// Double-click: the zone's control back to its default, one undo step, as the slider's double-click.
    static func reset(_ zone: HistogramZone, session: EditSession) {
        guard let control = session.catalogue[zone.controlID] else { return }
        session.endGesture()
        session.edit { $0.resetToDefault(control) }
    }

    /// What the histogram shows over a zone: the slider's own label and value, as its row shows them.
    static func label(_ zone: HistogramZone, session: EditSession) -> String? {
        let edits = session.edits
        return session.catalogue[zone.controlID].map { "\($0.label) \($0.text(edits.value($0)))" }
    }
}

// PLACEHOLDER WORDING: The user to change.
enum HistogramWords {
    static let empty = "No picture yet"
    static let help = "Histogram of the photo as the loupe shows it: red, green, blue and brightness"
    static let editHelp = "Drag across the histogram to change Blacks, Shadows, Exposure, Highlights or Whites; double-click to reset one"
    static let open = "Open the histogram"
    static let close = "Close the histogram"
    static let openHelp = "Open the histogram: the photo's tones as you edit"

    static var all: [String] { [empty, help, editHelp, open, close, openHelp] }
}
