// swift-tools-version: 6.0
// Runs the Pocketfin server on Linux/macOS against a folder, for testing the API without an iPhone.
import PackageDescription

let package = Package(
    name: "pocketfin-dev",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "..")],
    targets: [
        .executableTarget(
            name: "pocketfin-dev",
            dependencies: [.product(name: "PocketfinCore", package: "pocketfin")]
        ),
    ],
    swiftLanguageModes: [.v5]
)
