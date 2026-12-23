// swift-tools-version:5.9
import PackageDescription

var targets: [Target] = [
    .target(name: "TarteeshCore"),
    .executableTarget(name: "tarteesh-cli", dependencies: ["TarteeshCore"], path: "Sources/TarteeshCLI"),
    .testTarget(name: "TarteeshCoreTests", dependencies: ["TarteeshCore"]),
]
#if os(macOS)
targets.append(.executableTarget(name: "Tarteesh", dependencies: ["TarteeshCore"]))
#endif

let package = Package(name: "Tarteesh", platforms: [.macOS(.v14)], targets: targets)
