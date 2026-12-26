// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "Core",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "Core", targets: ["Core"])],
    targets: [
        .target(name: "Core", swiftSettings: [.unsafeFlags(["-O"])]),
        .testTarget(name: "CoreTests", dependencies: ["Core"], exclude: ["chiangmai-old-city.json"]),
    ],
    swiftLanguageModes: [.v5]
)
