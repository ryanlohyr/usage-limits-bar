// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "UsageLimitsBar",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "UsageLimitsBar",
            path: "Sources/UsageLimitsBar"
        )
    ]
)
