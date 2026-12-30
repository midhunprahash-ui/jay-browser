// swift-tools-version:6.0
import PackageDescription

let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "Jay",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "JayCore", swiftSettings: v5, linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "Jay", dependencies: ["JayCore"], swiftSettings: v5),
        .executableTarget(name: "jay-bench", dependencies: ["JayCore"], swiftSettings: v5),
        .testTarget(name: "JayCoreTests", dependencies: ["JayCore"], swiftSettings: v5),
    ]
)
