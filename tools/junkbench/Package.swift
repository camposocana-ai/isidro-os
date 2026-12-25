// swift-tools-version:5.9
import PackageDescription
let package = Package(name: "junkbench", platforms: [.macOS(.v14)],
    targets: [.executableTarget(name: "junkbench", path: "Sources/JB")])
