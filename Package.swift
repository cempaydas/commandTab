// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "CommandTab",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "CommandTab",
            path: "Sources/CommandTab",
            swiftSettings: [.unsafeFlags(["-Osize"])]
        )
    ]
)
