// swift-tools-version: 6.0
import PackageDescription

/// Where the XCFramework comes from. `nil` is the one that
/// scripts/wrappers/swift_ios/build.sh makes in this checkout. A release sets
/// the URL of the zipped XCFramework and the output of
/// `swift package compute-checksum` for that zip.
let release: (url: String, checksum: String)? = nil

let engine: Target =
    if let release {
        .binaryTarget(name: "CComb", url: release.url, checksum: release.checksum)
    } else {
        .binaryTarget(name: "CComb", path: "../../dist/wrappers/swift_ios/Comb.xcframework")
    }

let package = Package(
    name: "Comb",
    // The oldest systems the library is built for, which Zig decides.
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "Comb", targets: ["Comb"])
    ],
    targets: [
        engine,
        .target(name: "Comb", dependencies: ["CComb"]),
        .testTarget(
            name: "CombTests",
            dependencies: ["Comb"],
            resources: [.process("cases")]
        ),
    ]
)
