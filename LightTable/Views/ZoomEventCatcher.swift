//
//  ZoomEventCatcher.swift
//  LightTable
//
//  Zoom slice: the two bits of AppKit the originals loupe's zoom needs and SwiftUI does not give:
//  two-finger scroll over the picture (with where the pointer was), and where the pointer is (for the super loupe). Both
//  are invisible and never take a click: `hitTest` is nil, so taps and drags reach the picture as before.
//

import AppKit
import SwiftUI

/// What one scroll event over the picture says, with the pointer's place from the top left of the catching view.
struct ZoomScroll {
    var location: CGPoint
    var dx: CGFloat
    var dy: CGFloat
    var option: Bool
}

/// Two-finger or wheel scroll over this view; `handle` answers true when it used the event (it is then not passed on).
struct ScrollCatcher: NSViewRepresentable {
    var handle: (ZoomScroll) -> Bool

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.handle = handle
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) { view.handle = handle }

    final class CatcherView: NSView {
        var handle: ((ZoomScroll) -> Bool)?
        private var monitor: Any?

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, event.window === self.window, let handle = self.handle else { return event }
                let place = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(place) else { return event }
                // A wheel's notches are whole lines; a trackpad's deltas are already in points.
                let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 8
                let scroll = ZoomScroll(location: place, dx: event.scrollingDeltaX * scale, dy: event.scrollingDeltaY * scale,
                                        option: event.modifierFlags.contains(.option))
                return handle(scroll) ? nil : event
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

/// Where the pointer is over this view, from its top left; nil once it leaves.
struct PointerTracker: NSViewRepresentable {
    var moved: (CGPoint?) -> Void

    func makeNSView(context: Context) -> TrackerView {
        let view = TrackerView()
        view.moved = moved
        return view
    }

    func updateNSView(_ view: TrackerView, context: Context) { view.moved = moved }

    final class TrackerView: NSView {
        var moved: ((CGPoint?) -> Void)?

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            for area in trackingAreas { removeTrackingArea(area) }
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }

        override func mouseMoved(with event: NSEvent) { moved?(convert(event.locationInWindow, from: nil)) }
        override func mouseEntered(with event: NSEvent) { moved?(convert(event.locationInWindow, from: nil)) }
        override func mouseExited(with event: NSEvent) { moved?(nil) }
    }
}
