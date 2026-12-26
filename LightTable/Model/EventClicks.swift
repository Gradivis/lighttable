//
//  EventClicks.swift
//  LightTable
//
//  Combined pass, phase F: a grid tile is a Button, so its click count is read from
//  the current event. A Button's action can also run at the end of a pinch over a tile (a Magnify event), and
//  NSEvent.clickCount raises ("Invalid message sent to event") for anything but a mouse event: that crashed LightTable
//  on a 700-file photoshoot on 2026-11-24. Only a mouse event's click count is read; any other event counts as one click.
//

import AppKit

enum EventClicks {
    static let mouseTypes: Set<NSEvent.EventType> = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp]

    /// Review fix: trackpad gestures and scrolls, which can end over a tile and fire its Button. A tile's action does
    /// nothing for one (no tick, no highlight moved). A keyboard press or an accessibility action (often no event) is
    /// not one of these, so those still work.
    static let gestureTypes: Set<NSEvent.EventType> = [.magnify, .rotate, .swipe, .smartMagnify, .gesture, .beginGesture, .endGesture,
                                                        .pressure, .scrollWheel, .directTouch]

    static func isGesture(_ event: NSEvent?) -> Bool { event.map { gestureTypes.contains($0.type) } ?? false }

    static func count(_ event: NSEvent?) -> Int {
        guard let event, mouseTypes.contains(event.type) else { return 1 }
        return event.clickCount
    }
}
