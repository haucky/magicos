// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "magicos",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "MagicCore", targets: ["MagicCore"]),
        .executable(name: "magicos", targets: ["magicos-cli"]),
        .executable(name: "MagicApp", targets: ["MagicApp"]),
    ],
    dependencies: [
        // 1.15.0: newest version without #Preview macros, which need full Xcode to compile.
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", exact: "1.15.0"),
    ],
    targets: [
        .target(name: "MagicCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "magicos-cli", dependencies: ["MagicCore"]),
        .executableTarget(name: "MagicApp", dependencies: ["MagicCore", "KeyboardShortcuts"]),
        // Plain executable instead of XCTest: works with Command Line Tools only (no Xcode needed).
        .executableTarget(name: "magicos-tests", dependencies: ["MagicCore"]),
    ]
)
