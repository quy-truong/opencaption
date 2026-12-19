// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpenCaption",
    platforms: [.macOS("26.0")],
    targets: [.executableTarget(name: "OpenCaption", path: "macos")],
    swiftLanguageModes: [.v5]
)
