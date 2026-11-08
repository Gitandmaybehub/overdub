// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Overdub",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(name: "Overdub", path: "Sources/Overdub")
    ]
)
