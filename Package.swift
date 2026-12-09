// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "TermuxCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "TermuxCore", targets: ["TermuxCore"]),
        .executable(name: "termux-shell", targets: ["TermuxShellCLI"]),
    ],
    targets: [
        .target(
            name: "TermuxCore",
            path: "Sources/TermuxCore"
        ),
        .executableTarget(
            name: "TermuxShellCLI",
            dependencies: ["TermuxCore"],
            path: "Sources/TermuxShellCLI"
        ),
        .testTarget(
            name: "TermuxCoreTests",
            dependencies: ["TermuxCore"],
            path: "Tests/TermuxCoreTests"
        ),
    ]
)
