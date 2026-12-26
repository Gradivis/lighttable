// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LightTableEngineKit",
    platforms: [.iOS(.v17)],
    products: [.library(name: "LightTableEngineKit", targets: ["LightTableEngineKit"])],
    targets: [
        .binaryTarget(
            name: "LightTableEngine",
            path: "../../../lighttable-engine-target/LightTableEngine.xcframework"
        ),
        .target(name: "LightTableEngineKit", dependencies: ["LightTableEngine"]),
        .testTarget(
            name: "LightTableEngineKitTests",
            dependencies: ["LightTableEngineKit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
