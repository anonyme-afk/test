// swift-tools-version:5.9
import PackageDescription

var packageDependencies: [Package.Dependency] = [
    .package(url: "https://github.com/apple/swift-nio-ssh.git", .upToNextMinor(from: "0.12.0")),
    .package(url: "https://github.com/apple/swift-nio.git", from: "2.81.0"),
    // Ed25519 and ECDSA key material for SSH public-key authentication.
    // Already in the graph through swift-nio-ssh; declaring it directly is
    // what lets TermuxCore import it.
    .package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0"),
]
var coreDependencies: [Target.Dependency] = [
    .product(name: "NIOSSH", package: "swift-nio-ssh"),
    .product(name: "NIOCore", package: "swift-nio"),
    .product(name: "NIOPosix", package: "swift-nio"),
    .product(name: "Crypto", package: "swift-crypto"),
]

#if !os(Windows)
packageDependencies += [
    .package(url: "https://github.com/swiftwasm/WasmKit.git", .upToNextMinor(from: "0.2.0")),
    // WasmKit 0.2.x uses the C `stat` type name, which conflicts with the
    // `Stat` API added by swift-system 1.7. Keep this range until WasmKit
    // ships a release containing its upstream fix.
    .package(url: "https://github.com/apple/swift-system.git", "1.5.0" ..< "1.7.0"),
    // WasmKit's CLI dependency remains on this compatible release; 1.8.x
    // uses symlinked plugin sources which cannot be checked out on Windows.
    .package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.5.1"),
]
coreDependencies += [
    .product(name: "WasmKit", package: "WasmKit"),
    .product(name: "WasmKitWASI", package: "WasmKit"),
    .product(name: "SystemPackage", package: "swift-system"),
]
#endif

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
    dependencies: packageDependencies,
    targets: [
        .target(
            name: "TermuxCore",
            dependencies: coreDependencies,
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
