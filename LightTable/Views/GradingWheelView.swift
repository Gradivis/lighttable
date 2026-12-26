//
//  GradingWheelView.swift
//  LightTable
//
//  One Colour Grading wheel: a round hue ring fading to grey at the centre (distance = saturation), a ring puck, and a
//  thin luminance arc with a ring thumb on its right. The caller feeds the same set, end-drag and reset closures the
//  sliders get; one drag on the wheel sets hue and saturation together.
//

import SwiftUI

struct GradingWheelView: View {
    let title: String
    let hue: Double
    let sat: Double
    let lum: Double
    let edited: Bool
    let setHueSat: (Double, Double, Bool) -> Void
    let setLum: (Double, Bool) -> Void
    let endDrag: () -> Void
    let reset: () -> Void

    /// PERF-C: SwiftUI never calls `onEnded` for a drag it cancels, so a cancelled drag ends here, as the sliders' do.
    @GestureState private var pressing = false
    private let radius: CGFloat = 49
    private var side: CGFloat { radius * 2 }
    private var arcRadius: CGFloat { radius + 9 }
    private var centre: CGPoint { CGPoint(x: radius, y: radius) }

    var body: some View {
        VStack(spacing: 4) {
            ZStack(alignment: .topLeading) {
                wheel
                arc
            }
            .frame(width: side + 14, height: side, alignment: .topLeading)
            .frame(maxWidth: .infinity)
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.white.opacity(edited ? 0.8 : 0.5))
        }
        .onChange(of: pressing) { _, down in if !down { endDrag() } }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): hue \(Int(hue)), saturation \(Int(sat)), luminance \(Int(lum))")
    }

    private var wheel: some View {
        ZStack {
            Circle().fill(AngularGradient(colors: stride(from: 0.0, through: 1.0, by: 1.0 / 12).map {
                Color(hue: $0, saturation: 0.75, brightness: 0.8)
            }, center: .center))
            Circle().fill(RadialGradient(colors: [Theme.wheel, Theme.wheel.opacity(0)], center: .center,
                                         startRadius: 0, endRadius: radius))
            Circle().strokeBorder(Theme.panelRule(), lineWidth: 0.5)
            puck
        }
        .frame(width: side, height: side)
        .contentShape(Circle())
        .onTapGesture(count: 2) { reset() }
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .updating($pressing) { _, down, _ in down = true }
            .onChanged { drag in
                let result = GradingWheel.hueSat(dx: Double(drag.location.x - radius), dy: Double(drag.location.y - radius),
                                                 radius: Double(radius), currentHue: hue)
                setHueSat(result.hue, result.sat, true)
            }
            .onEnded { _ in endDrag() })
    }

    private var puck: some View {
        let offset = GradingWheel.point(hue: hue, sat: sat, radius: Double(radius))
        return Circle()
            .strokeBorder(Color.white, lineWidth: 1.5)
            .background(Circle().fill(Color.black.opacity(0.25)))
            .frame(width: 11, height: 11)
            .offset(x: offset.x, y: offset.y)
            .allowsHitTesting(false)
    }

    private var arc: some View {
        let half = GradingWheel.arcSpanDegrees / 2
        let arcPath = Path { path in
            path.addArc(center: centre, radius: arcRadius, startAngle: .degrees(-half), endAngle: .degrees(half), clockwise: false)
        }
        let thumbAngle = GradingWheel.arcAngle(forLum: lum) * .pi / 180
        let thumb = CGPoint(x: centre.x + arcRadius * CGFloat(cos(thumbAngle)), y: centre.y + arcRadius * CGFloat(sin(thumbAngle)))
        return ZStack(alignment: .topLeading) {
            arcPath.stroke(Theme.panelRule(0.35), style: StrokeStyle(lineWidth: 1, lineCap: .round))
            Circle()
                .strokeBorder(Color.white, lineWidth: 1.5)
                .background(Circle().fill(Color.black.opacity(0.25)))
                .frame(width: 9, height: 9)
                .position(thumb)
        }
        .frame(width: side + 14, height: side, alignment: .topLeading)
        .contentShape(arcPath.strokedPath(StrokeStyle(lineWidth: 16)))
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .updating($pressing) { _, down, _ in down = true }
            .onChanged { drag in
                let degrees = atan2(Double(drag.location.y - centre.y), Double(drag.location.x - centre.x)) * 180 / .pi
                setLum(GradingWheel.lum(forArcAngle: degrees), true)
            }
            .onEnded { _ in endDrag() })
        .onTapGesture(count: 2) { setLum(0, false) }
    }
}
