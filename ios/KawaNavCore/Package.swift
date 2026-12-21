// swift-tools-version:5.9
import PackageDescription

// The part of KawaNav for iOS that needs no Apple framework but Foundation: the dash protocol, the
// frame decoders and the rules about what goes on the dash. It builds and tests on macOS and Linux
// (`swift test`), like the JVM tests of the Android app.
let package = Package(
    name: "KawaNavCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "KawaNavCore", targets: ["KawaNavCore"]),
    ],
    targets: [
        .target(name: "KawaNavCore"),
        .testTarget(name: "KawaNavCoreTests", dependencies: ["KawaNavCore"]),
    ]
)
