// swift-tools-version:5.9
import PackageDescription
let package = Package(
    name: "cr-eye",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "cr-eye", path: "Sources/CREye"),
        .executableTarget(name: "ClashHands", path: "Sources/ClashHands"),   // the Mac app (tools/make-app.sh bundles it)
    ]
)
