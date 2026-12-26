//
//  BasicTrackSlider.swift
//  LightTable
//
//  The Basic panel's Lightroom-style slider: a tick scale above a slim track, a faint centre mark at
//  the neutral position, and a teardrop thumb. Grey by default; the Temp, Tint and spectrum tracks are the only colour,
//  because there the colour says what the slider does. Same contract as the native slider it replaces: one undo step per
//  drag (`endDrag`), the control's own scale (so Temp stays logarithmic), and VoiceOver can adjust it.
//

import LightTableKit
import SwiftUI

/// The separator between Basic's groups and halves: one line, `ChromeStyle.dividerWidth` thick (TITLE1).
struct FaintRule: View {
    var body: some View {
        Rectangle().fill(Theme.panelDivider).frame(height: ChromeStyle.dividerWidth)
    }
}

private struct TrackBar: View {
    let kind: BasicSliderStyle.Track

    var body: some View {
        if kind == .blurToSharp {
            blurToSharpLines
        } else {
            Capsule().fill(LinearGradient(colors: colours, startPoint: .leading, endPoint: .trailing)).frame(height: BasicSliderStyle.trackHeight)
                .overlay(Capsule().strokeBorder(Theme.panelRule(0.12), lineWidth: 0.5))
        }
    }

    private var blurToSharpLines: some View {
        let count = BasicSliderStyle.sharpnessLineCount
        return HStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { index in
                let line = BasicSliderStyle.sharpnessLine(at: Double(index) / Double(count - 1))
                Rectangle().fill(Color.white.opacity(line.opacity)).frame(width: 1, height: 7).blur(radius: line.blur)
                if index < count - 1 { Spacer(minLength: 0) }
            }
        }
        .frame(height: 7)
    }

    private var colours: [Color] {
        switch kind {
        case .neutral, .blurToSharp: [Theme.panelRule(0.10), Theme.panelRule(0.10)]
        case .temperature: [Color(red: 0.30, green: 0.42, blue: 0.85), Color(red: 0.85, green: 0.78, blue: 0.30)]
        case .tint: [Color(red: 0.30, green: 0.72, blue: 0.38), Color(red: 0.80, green: 0.30, blue: 0.72)]
        case .greyToColour: [Color(white: 0.5), Color(hue: 0.58, saturation: 0.9, brightness: 0.85)]
        case .hue(let colour): hueColours(around: colour)
        case .saturation(let colour): [Color(white: 0.5), muted(hue: hueFraction(colour) ?? 0.58, saturation: 0.65, brightness: 0.8)]
        case .luminance(let colour): luminanceColours(colour)
        case .aberrationRed: [muted(hue: 0, saturation: 0.55, brightness: 0.8), muted(hue: 0.5, saturation: 0.55, brightness: 0.8)]
        case .aberrationBlue: [muted(hue: 0.62, saturation: 0.55, brightness: 0.8), muted(hue: 0.14, saturation: 0.55, brightness: 0.8)]
        case .defringePurple: [Color(white: 0.5), muted(hue: 0.78, saturation: 0.55, brightness: 0.8)]
        case .defringeGreen: [Color(white: 0.5), muted(hue: 0.33, saturation: 0.55, brightness: 0.75)]
        }
    }

    private func muted(hue: Double, saturation: Double, brightness: Double) -> Color {
        Color(hue: hue, saturation: saturation, brightness: brightness)
    }

    private func hueFraction(_ colour: String) -> Double? {
        BasicSliderStyle.hueDegrees(colour: colour).map { $0 / 360 }
    }

    /// The full rainbow for grading; for a mixer colour, the hues a little either side of it.
    private func hueColours(around colour: String) -> [Color] {
        guard let centre = hueFraction(colour) else {
            return stride(from: 0.0, through: 1.0, by: 1.0 / 6).map { muted(hue: $0, saturation: 0.6, brightness: 0.8) }
        }
        return [-0.08, -0.04, 0, 0.04, 0.08].map { muted(hue: (centre + $0 + 1).truncatingRemainder(dividingBy: 1), saturation: 0.6, brightness: 0.8) }
    }

    private func luminanceColours(_ colour: String) -> [Color] {
        guard let hue = hueFraction(colour) else { return [Color(white: 0.12), Color(white: 0.85)] }
        return [muted(hue: hue, saturation: 0.6, brightness: 0.25), muted(hue: hue, saturation: 0.35, brightness: 0.9)]
    }
}

private struct TickScale: View {
    let inset: CGFloat

    var body: some View {
        GeometryReader { proxy in
            ForEach(Array(BasicSliderStyle.tickFractions.enumerated()), id: \.offset) { _, fraction in
                Rectangle().fill(Theme.panelRule(0.22)).frame(width: 0.5, height: 3)
                    .position(x: inset + fraction * (proxy.size.width - 2 * inset), y: 1.5)
            }
        }
        .frame(height: 3)
    }
}

struct BasicTrackSlider: View {
    let control: Control
    let value: Double
    let changed: Bool
    let set: (Double, _ dragging: Bool) -> Void
    let endDrag: () -> Void
    /// SL1: told once when a drag starts (a tool that opens an adjustment then).
    var began: () -> Void = {}
    /// HEAL-SIZE: a tool's own slider picks its scale (a develop control's comes from its id).
    var toolScale: SliderScale?

    @State private var drag = SliderDrag()
    @GestureState private var pressing = false
    @Environment(\.isEnabled) private var isEnabled
    private let inset = BasicSliderStyle.thumbInset
    private var upper: Double { max(control.max, control.min + control.step) }
    private var scale: SliderScale { toolScale ?? SliderScale.scale(forControl: control.id) }
    private var bipolar: Bool {
        BasicSliderStyle.isBipolar(control.id, min: control.min, max: control.max, defaultValue: control.defaultValue)
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                TrackBar(kind: BasicSliderStyle.track(forControl: control.id)).padding(.horizontal, inset)
                if bipolar { centreMark(width: proxy.size.width) }
                thumb.position(x: x(of: position(drag.shown ?? value), width: proxy.size.width), y: proxy.size.height / 2)
            }
            .contentShape(Rectangle())
            .gesture(dragGesture(width: proxy.size.width))
        }
        .frame(height: BasicSliderStyle.sliderHeight)
        // A drag SwiftUI cancels never calls onEnded, which left the gesture open and `interacting` on (PERF-C).
        .onChange(of: pressing) { _, down in if !down { finish() } }
        .background(alignment: .top) { TickScale(inset: inset) }
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(control.label)
        .accessibilityValue(control.text(value))
        .accessibilityAdjustableAction(adjust)
    }

    private var thumb: some View {
        Image(systemName: BasicSliderStyle.thumbSymbol)
            .font(.system(size: BasicSliderStyle.thumbSize))
            .foregroundStyle(Color.white.opacity(changed ? BasicSliderStyle.thumbChangedOpacity : BasicSliderStyle.thumbOpacity))
            .glitchHighlight(drag.active, cornerRadius: BasicSliderStyle.thumbCorner)
            .shadow(color: .black.opacity(0.35), radius: 1, y: 0.5)
    }

    private func centreMark(width: CGFloat) -> some View {
        Rectangle().fill(Theme.panelRule(0.28)).frame(width: 1, height: 7)
            .position(x: x(of: position(control.defaultValue), width: width), y: BasicSliderStyle.sliderHeight / 2)
    }

    private func position(_ raw: Double) -> Double {
        min(max(scale.position(of: raw, min: control.min, max: upper), 0), 1)
    }

    private func x(of position: Double, width: CGFloat) -> CGFloat { inset + position * (width - 2 * inset) }

    /// BATCH3B: no minimum distance, so a single click on the track sets the value there and a
    /// drag carries on from it. A double-click sets then resets (the row's reset tap runs alongside).
    private func dragGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($pressing) { _, down, _ in down = true }
            .onChanged { gesture in
                if !drag.active { began() }
                let new = scale.value(atX: gesture.location.x, width: width, inset: inset, min: control.min, max: upper, step: control.step)
                switch drag.move(to: new, at: ProcessInfo.processInfo.systemUptime) {
                case .commit(let value): set(value, true)
                case .flushAfter(let delay):
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                        if let value = drag.flush(at: ProcessInfo.processInfo.systemUptime) { set(value, true) }
                    }
                case .wait: break
                }
            }
            .onEnded { _ in finish() }
    }

    private func finish() {
        guard let ending = drag.end() else { return }
        if let last = ending.last { set(last, true) }
        endDrag()
    }

    private func adjust(_ direction: AccessibilityAdjustmentDirection) {
        if scale == .logarithmic, control.step == 0 {
            let along = position(value) + (direction == .increment ? 0.01 : -0.01)
            set(scale.value(at: along, min: control.min, max: upper), true)
            endDrag()
            return
        }
        let step = control.step > 0 ? control.step : (upper - control.min) / 100
        switch direction {
        case .increment: set(min(value + step, upper), true)
        case .decrement: set(max(value - step, control.min), true)
        @unknown default: return
        }
        endDrag()
    }
}

extension BasicTrackSlider {
    /// SL1: the same slider for a tool's own value that is not a develop control (a brush size, a red-eye amount): a
    /// plain track over `range`, `step` 0 for a continuous one.
    init(label: String, range: ClosedRange<Double>, step: Double = 0, scale: SliderScale = .linear, value: Binding<Double>,
         began: @escaping () -> Void = {}, ended: @escaping () -> Void = {}) {
        let control = Control(id: "tool.\(label)", label: label, section: "tool", min: range.lowerBound, max: range.upperBound,
                              defaultValue: range.lowerBound, step: step, decimals: 0, track: "")
        self.init(control: control, value: value.wrappedValue, changed: false,
                  set: { new, _ in value.wrappedValue = step > 0 ? (new / step).rounded() * step : new },
                  endDrag: ended, began: began, toolScale: scale)
    }
}
