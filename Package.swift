// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Pocketfin",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        // xtool bundles this library product into the iOS app.
        .library(name: "Pocketfin", targets: ["Pocketfin"]),
        // The platform-neutral server (also built on Linux by Dev/ for testing).
        .library(name: "PocketfinCore", targets: ["PocketfinCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swhitty/FlyingFox.git", from: "0.27.1"),
    ],
    targets: [
        .target(
            name: "PocketfinCore",
            dependencies: [.product(name: "FlyingFox", package: "FlyingFox")]
        ),
        .target(
            name: "Pocketfin",
            dependencies: ["PocketfinCore"]
        ),
    ],
    swiftLanguageModes: [.v5]
)
