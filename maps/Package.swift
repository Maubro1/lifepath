// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "maps",
    platforms: [.macOS(.v15)],
    dependencies: [.package(path: "../Core")],
    targets: [.executableTarget(name: "pack", dependencies: ["Core"])]
)
