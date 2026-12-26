//
//  TitleBarDoubleClick.swift
//  LightTable
//
//  Combined pass, phase E: the window has no title bar of its own (the top bar is
//  content, alpha 27), so macOS never sees a double-click there. A double-click on the top bar's empty strip does what
//  System Settings › Desktop & Dock says a title bar double-click does: Zoom (the default; never full screen, which
//  stays on the green button), Minimise, or nothing.
//

import AppKit

enum TitleBarDoubleClick: Equatable {
    case zoom, minimize, none

    /// The global preference, `AppleActionOnDoubleClick`: "Minimize", "None" (or "Do Nothing"); anything else,
    /// missing included ("Maximize", "Fill"), zooms.
    static func action(for setting: String?) -> TitleBarDoubleClick {
        switch setting {
        case "Minimize": .minimize
        case "None", "Do Nothing": .none
        default: .zoom
        }
    }

    static var current: TitleBarDoubleClick {
        action(for: UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleActionOnDoubleClick"] as? String)
    }

    /// Zoom is the window's own toggle (a second double-click puts it back); it never enters full screen.
    @MainActor
    func perform(on window: NSWindow?) {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        switch self {
        case .zoom: window.zoom(nil)
        case .minimize: window.miniaturize(nil)
        case .none: break
        }
    }
}
