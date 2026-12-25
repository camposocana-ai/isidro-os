// swift-tools-version:5.9
import PackageDescription
let package = Package(name: "troopbench", platforms: [.macOS(.v14)],
    targets: [.executableTarget(name: "troopbench", path: "Sources/TB")])
