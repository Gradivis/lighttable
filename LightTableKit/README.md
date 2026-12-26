# LightTableKit

The Swift package shared by the LightTable Mac app and LightTable Mobile. It holds everything that must work on both, so it uses only Foundation, CoreGraphics, ImageIO, CryptoKit and Observation, and never AppKit, UIKit or SwiftUI.

What is in it:

- the edit state and control catalogue, presets (`.lcpreset`) and the profile choice;
- the XMP sidecar reader and `SidecarWriter`, the only code that writes sidecars;
- the edit history file format;
- crop, heal-spot and focus-point models;
- the bundled camera profiles (`Sources/LightTableKit/CameraProfiles`);
- the `RenderEngine` contract, a fake engine and a golden-image harness for tests.

```bash
swift test --package-path LightTableKit
```

Platforms: macOS 26 and iOS 17 or later.
