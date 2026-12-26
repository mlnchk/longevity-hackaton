// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "render-run",
    platforms: [.macOS(.v15)],
    dependencies: [.package(path: "../../ios/Core")],
    targets: [.executableTarget(name: "render-run", dependencies: [.product(name: "Core", package: "Core")])],
    swiftLanguageModes: [.v5]
)
