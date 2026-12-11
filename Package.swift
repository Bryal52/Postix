// swift-tools-version: 6.0
import PackageDescription

// PostixCore: the engine of a Postman-like app, without any UI. No dependencies beyond Apple's frameworks.
// Postix: the app window (SwiftUI). postix-check: self-test (`swift test` needs Xcode) and a small command line runner.
let package = Package(
    name: "Postix",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "PostixCore", targets: ["PostixCore"]),
        .executable(name: "postix-check", targets: ["postix-check"]),
        .executable(name: "Postix", targets: ["Postix"]),
    ],
    targets: [
        .target(name: "PostixCore"),
        .executableTarget(name: "postix-check", dependencies: ["PostixCore"]),
        .executableTarget(name: "Postix", dependencies: ["PostixCore"]),
    ],
    swiftLanguageModes: [.v5]
)
