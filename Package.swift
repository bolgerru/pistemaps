// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "PisteMaps",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        // An xtool project should contain exactly one library product, the main app.
        .library(name: "PisteMaps", targets: ["PisteMaps"]),
    ],
    targets: [
        .target(name: "PisteMaps", resources: [.copy("Resources/resort.json"), .copy("Resources/status.json")]),
    ],
    // shortcut: Swift 5 mode avoids strict-concurrency friction (CoreLocation delegate); move to 6 later.
    swiftLanguageModes: [.v5]
)
