// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "UsagePal",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "UsagePalCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "UsagePal", dependencies: ["UsagePalCore"]),
        .testTarget(name: "UsagePalCoreTests", dependencies: ["UsagePalCore"]),
    ],
    swiftLanguageModes: [.v5]
)
