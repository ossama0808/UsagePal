// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "UsagePal",
    platforms: [.macOS(.v15)],
    dependencies: [.package(url: "https://github.com/sparkle-project/Sparkle", from: "2.11.1")],
    targets: [
        .target(name: "UsagePalCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "UsagePal", dependencies: ["UsagePalCore", .product(name: "Sparkle", package: "Sparkle")],
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        .testTarget(name: "UsagePalCoreTests", dependencies: ["UsagePalCore"]),
    ],
    swiftLanguageModes: [.v5]
)
