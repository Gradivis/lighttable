//
//  Scrollers.swift
//  LightTable
//
//  Slim, quiet scrollers in the app's neutral greys. SwiftUI's ScrollView, Form and List are NSScrollViews underneath;
//  `.slimScrollers()` finds them in the window and gives each a SlimScroller. The scroller style itself is left to
//  AppKit, so it still follows System Settings › Appearance › Show scroll bars: overlay scrollers fade in while
//  scrolling and out after, and "Always" keeps a full-width, clickable track. Only the drawing changes; hit testing,
//  trackpad scrolling, the hover-to-widen of overlay scrollers and accessibility are AppKit's own.
//

import AppKit
import SwiftUI

final class SlimScroller: NSScroller {
    /// Overlay scrollers may be custom-drawn only by classes that say so, or AppKit falls back to legacy ones.
    override class var isCompatibleWithOverlayScrollers: Bool { self == SlimScroller.self }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
        // Overlay: no track at all. Always-shown: a faint track with a hairline, so it reads as part of the page.
        guard scrollerStyle == .legacy else { return }
        Self.colour(light: 0, dark: 1, alpha: 0.035, in: effectiveAppearance).setFill()
        slotRect.fill()
        Self.colour(light: 0, dark: 1, alpha: 0.07, in: effectiveAppearance).setFill()
        let vertical = bounds.height >= bounds.width
        (vertical ? NSRect(x: slotRect.minX, y: slotRect.minY, width: 1, height: slotRect.height)
                  : NSRect(x: slotRect.minX, y: slotRect.minY, width: slotRect.width, height: 1)).fill()
    }

    override func drawKnob() {
        let knob = rect(for: .knob)
        guard knob.width > 0, knob.height > 0 else { return }
        let vertical = bounds.height >= bounds.width
        // Thinner than AppKit's own; overlay scrollers grow wider under the pointer, and the knob grows with them.
        let thickness = min(vertical ? knob.width : knob.height, controlSize == .small || scrollerStyle == .overlay ? 7 : 8)
        let inset: CGFloat = scrollerStyle == .overlay ? 2 : 3
        var shape = vertical
            ? NSRect(x: knob.midX - thickness / 2, y: knob.minY + inset, width: thickness, height: knob.height - inset * 2)
            : NSRect(x: knob.minX + inset, y: knob.midY - thickness / 2, width: knob.width - inset * 2, height: thickness)
        if scrollerStyle == .overlay {
            shape = vertical ? shape.offsetBy(dx: 1, dy: 0) : shape.offsetBy(dx: 0, dy: 1)
        }
        Self.colour(light: 0, dark: 1, alpha: 0.30, in: effectiveAppearance).setFill()
        NSBezierPath(roundedRect: shape, xRadius: thickness / 2, yRadius: thickness / 2).fill()
    }

    private static func colour(light: CGFloat, dark: CGFloat, alpha: CGFloat, in appearance: NSAppearance) -> NSColor {
        NSColor(white: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light, alpha: alpha)
    }

    /// Swaps in slim scrollers on every scroll view under `root`. A scroll view already done is skipped.
    static func apply(under root: NSView) {
        if let scrollView = root as? NSScrollView { apply(to: scrollView) }
        for child in root.subviews { apply(under: child) }
    }

    static func apply(to scrollView: NSScrollView) {
        if scrollView.hasVerticalScroller, !(scrollView.verticalScroller is SlimScroller) {
            scrollView.verticalScroller = SlimScroller()
        }
        if scrollView.hasHorizontalScroller, !(scrollView.horizontalScroller is SlimScroller) {
            scrollView.horizontalScroller = SlimScroller()
        }
    }
}

/// Finds the scroll views in this view's window and gives them slim scrollers, now and whenever `token` changes
/// (a new screen or tab brings new scroll views), and again when the system's scroll bar setting changes.
private struct SlimScrollerHook: NSViewRepresentable {
    let token: AnyHashable

    final class HookView: NSView {
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            schedule()
            if observer == nil {
                observer = NotificationCenter.default.addObserver(forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                                                                  object: nil, queue: .main) { [weak self] _ in self?.schedule() }
            }
        }

        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

        /// SwiftUI makes its scroll views a moment after this view appears, so look twice.
        func schedule() {
            for delay in [0.0, 0.3] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let root = self?.window?.contentView else { return }
                    SlimScroller.apply(under: root)
                }
            }
        }
    }

    func makeNSView(context: Context) -> HookView { HookView() }
    func updateNSView(_ view: HookView, context: Context) { view.schedule() }
}

extension View {
    /// Slim scrollers for every scroll view in this view's window. `token` is anything that changes when new scroll
    /// views may have appeared.
    func slimScrollers(_ token: some Hashable = 0) -> some View {
        background(SlimScrollerHook(token: AnyHashable(token)).frame(width: 0, height: 0).allowsHitTesting(false))
    }
}
