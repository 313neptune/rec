// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DrumRhingCore",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "DrumRhingCore", targets: ["DrumRhingCore"]),
    ],
    targets: [
        .target(name: "DrumRhingCore"),
        .testTarget(name: "DrumRhingCoreTests", dependencies: ["DrumRhingCore"], exclude: ["Fixtures"]),
    ]
)
