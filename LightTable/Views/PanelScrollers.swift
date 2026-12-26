import AppKit
import SwiftUI

/// SCROLL1: the loupe's side panels share one scroller look, dimmer than AppKit's so it stops drawing
/// the eye, still drawn and grabbable in both styles (overlay and always shown) and both appearances. Put on the content
/// of a ScrollView: it finds the NSScrollView behind it and swaps in `DimScroller` once.
extension View {
    func panelScrollers() -> some View {
        background(ScrollerDimmer().frame(width: 0, height: 0).accessibilityHidden(true))
    }
}

/// AppKit's own scroller, its knob and slot drawn at `ChromeStyle.scrollerOpacity`; size, hit area and fading unchanged.
final class DimScroller: NSScroller {
    override func drawKnob() { dimmed { super.drawKnob() } }
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) { dimmed { super.drawKnobSlot(in: slotRect, highlight: flag) } }

    private func dimmed(_ draw: () -> Void) {
        guard let context = NSGraphicsContext.current?.cgContext else { return draw() }
        context.saveGState()
        context.setAlpha(ChromeStyle.scrollerOpacity)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        draw()
        context.endTransparencyLayer()
        context.restoreGState()
    }
}

private struct ScrollerDimmer: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // The scroll view is set up by the time the probe has a window; once more on the next turn in case it isn't.
            dim()
            DispatchQueue.main.async { [weak self] in self?.dim() }
        }

        private func dim() {
            guard let scrollView = enclosingScrollView, !(scrollView.verticalScroller is DimScroller) else { return }
            let scroller = DimScroller()
            scroller.scrollerStyle = scrollView.scrollerStyle
            scrollView.verticalScroller = scroller
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ nsView: Probe, context: Context) {}
}
