// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Wiremark",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Wiremark", targets: ["Wiremark"])],
    targets: [
        .target(name: "NetworkCounters"),
        .systemLibrary(name: "CSQLite"),
        .executableTarget(name: "Wiremark", dependencies: ["NetworkCounters", "CSQLite"]),
        .testTarget(name: "WiremarkTests", dependencies: ["Wiremark"])
    ]
)
