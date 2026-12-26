# Old-OS audit (macOS 26 target bump)

Scope: LightTable, LightTableKit, LightTableTests, scripts, project.yml, Package.swift. Searched for availability checks, deprecated or superseded APIs, old SwiftUI patterns, workarounds and old-OS comments. Size: S small, M medium, L large.

## Done in the bump (no behaviour change)

- `project.yml`: deployment target macOS 15.0 to 26.0 (the xcodeproj follows from xcodegen).
- `LightTableKit/Package.swift`: `.macOS(.v15)` to `.macOS("26.0")` (the string form: `.v26` needs swift-tools-version 6.2, the manifest is 6.0). The `.iOS(.v17)` line is untouched.
- `LightTable/Views/Theme.swift` (`WindowDrag`): dropped `#available(macOS 15, *)`; the harness condition stays.

No other `#available`, `@available`, `#unavailable` or `os(macOS)` exists in the app, Kit, tests or scripts. The engine build scripts set no deployment target.

## Already modern (nothing to do)

No `ObservableObject`, `@Published`, `@StateObject`, `@ObservedObject`, `@EnvironmentObject`, `NavigationView`, `.foregroundColor`, `.cornerRadius`, `PreviewProvider`, `import Combine`, `kUTType` or `NSVisualEffectView`. Every `.onChange` uses the current zero or two-parameter form. Every `.animation` has a `value:`. The two "macOS 14" comments (Dataless.swift, ClientStore.swift, AlphaFiftyFourTests.swift) state a fact about iCloud, not a workaround, and the code behind them is still needed.

## Candidates (not done)

| File | What | Modern replacement | Size |
|---|---|---|---|
| LightTable/App/LightTableApp.swift:176 | `NSApp.activate(ignoringOtherApps: true)` is deprecated since macOS 14 | `NSApp.activate()`. Not a pure equivalent (cooperative activation can refuse when another app is frontmost), so left alone | S |
| LightTable/Views/Theme.swift:415 `WindowChrome` | NSViewRepresentable that sets `fullSizeContentView`, transparent title bar, hidden title, no toolbar, and watches full-screen notifications | Scene `.windowStyle(.hiddenTitleBar)` / `.toolbar(removing:)` / `.containerBackground(for: .window)`, and `@Environment(\.isFullScreen)`-style tracking if available; the navigation check guards the result | M |
| LightTable/Views/ContentView.swift:186 `BackKeyMonitor` | Local NSEvent monitor for Delete because most screens have no focus | `.onKeyPress(.delete)` on a focusable container; the rule table (`BackKeyRule`) would need to move | M |
| LightTable/Views/ZoomEventCatcher.swift (`ScrollCatcher`, `PointerTracker`) | NSView catchers for scroll, magnify and pointer | `onScrollWheel`-style APIs do not exist; `MagnifyGesture` and `onContinuousHover` cover magnify and pointer only. Partial replacement | M |
| LightTable/Views/Scrollers.swift `SlimScrollerHook` | NSScrollView poke to slim the scroller | `.scrollIndicators` covers visibility only, not width; keep unless a native width control appears | M |
| LightTable/Views/TagField.swift `TokenInput` | NSTokenField wrapper | SwiftUI has no token field; keep | L (no change) |
| LightTable/Views/Theme.swift:428, Scrollers.swift:89, ControlSliderRow.swift:65 | `DispatchQueue.main.async` / `asyncAfter` inside views | `Task { @MainActor in }` / `Task.sleep`; only worth it where timing is not load-bearing | S each |
| LightTable/Model/Dataless.swift:57,105; AppSettings.swift:416; Library.swift:336,338; ControlServer.swift:103,143; EmbeddedRenderEngine.swift:47 | DispatchQueue for timers, a sync hop to main, a serial engine queue, a socket source | Mostly justified (blocking C calls, sockets, a serial engine). The two `main.sync` hops in Library.swift could become `@MainActor` isolated calls; the timers could be `Task.sleep` | M |
| 55 call sites | `String(format:)` | `.formatted(...)` / `FormatStyle`; cosmetic, risk of subtly different rounding, so only with tests | M |
| LightTable/Views/PersonaPicker.swift:137, PhotoshootView.swift:1372 | `.regularMaterial` backgrounds on small pills | Fine as is; Liquid Glass `glassEffect` is a candidate only if the user extends glass beyond the loupe | S |
| 29 sites | `.buttonStyle(.plain)` | Fine; custom styles in Theme.swift own the look | none |
| project.yml | `SWIFT_VERSION: "5.0"` and Kit `swiftLanguageModes: [.v5]` | Swift 6 language mode (strict concurrency); a large pass, not an OS item | L |

Top three by value: `WindowChrome` (a hand-rolled window hack with a native home), `BackKeyMonitor`, and the Swift 6 mode move.
