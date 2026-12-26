import Foundation

/// How long the pointer rests before a native tooltip (`.help`) shows. AppKit reads `NSInitialToolTipDelay`
/// (milliseconds) before the first tooltip; registering it is in memory only and never touches the preferences file.
enum TooltipDelay {
    static let milliseconds = 400
    static let key = "NSInitialToolTipDelay"
    static var defaults: [String: Any] { [key: milliseconds] }

    static func register(in store: UserDefaults = .standard) {
        store.register(defaults: defaults)
    }
}
