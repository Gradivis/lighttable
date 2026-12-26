// swift-tools-version: 6.0
//
//  LightTableKit: the part of LightTable that must not know about AppKit, SwiftUI or /Volumes, so that the Mac app and
//  LightTable Go can share it. May use Foundation, CoreGraphics, Observation, ImageIO and
//  CryptoKit; never AppKit or UIKit (nor XMLDocument, which iOS lacks). The Mac app links it.
//

import PackageDescription

let package = Package(
    name: "LightTableKit",
    platforms: [.macOS("26.0"), .iOS(.v17)],
    products: [.library(name: "LightTableKit", targets: ["LightTableKit"])],
    targets: [
        .target(name: "LightTableKit", resources: [.copy("CameraProfiles"), .copy("Lensfun")]),
        .testTarget(name: "LightTableKitTests", dependencies: ["LightTableKit"], resources: [.copy("Fixtures")]),
    ],
    // The app builds in Swift 5 mode; the kit matches it until the app moves.
    swiftLanguageModes: [.v5]
)
