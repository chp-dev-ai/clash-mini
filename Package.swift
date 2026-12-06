// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ClashMin",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", exact: "6.2.2")
    ],
    targets: [
        .executableTarget(name: "ClashMin", dependencies: [.product(name: "Yams", package: "Yams")]),
        .testTarget(name: "ClashMinTests", dependencies: ["ClashMin"])
    ]
)
