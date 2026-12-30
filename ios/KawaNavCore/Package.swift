// swift-tools-version:5.9
import PackageDescription

// The part of KawaNav for iOS that needs no Apple framework but Foundation: the dash protocol, the
// frame decoders, the rules about what goes on the dash, and the offline maps with their router. It
// builds and tests on macOS and Linux (`swift test`), like the JVM tests of the Android app.
var targets: [Target] = []
var needs: [Target.Dependency] = []
#if os(Linux)
// Foundation unpacks deflate only on Apple's systems
targets.append(.systemLibrary(name: "CZlib"))
needs.append("CZlib")
#endif

let package = Package(
    name: "KawaNavCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "KawaNavCore", targets: ["KawaNavCore"]),
    ],
    targets: targets + [
        .target(name: "KawaNavCore", dependencies: needs),
        // turns an OpenStreetMap extract into the files of an offline map, as the app does: for the screenshots
        .executableTarget(name: "kawamap", dependencies: ["KawaNavCore"]),
        .testTarget(name: "KawaNavCoreTests", dependencies: ["KawaNavCore"]),
    ]
)
