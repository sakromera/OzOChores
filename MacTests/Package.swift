// swift-tools-version: 5.9
// Runs the unit tests directly on the Mac, without an iPhone simulator: scripts/test-fast.sh
import PackageDescription

let package = Package(
    name: "OzOChoresMacTests",
    platforms: [.iOS(.v17), .macCatalyst(.v17)],
    targets: [
        .target(
            name: "OzOChores",
            path: ".",
            exclude: ["AppTests", "App/Info.plist", "App/OzOChores.entitlements", "App/Assets.xcassets", "App/PrivacyInfo.xcprivacy"],
            sources: ["App", "MacStandIns.swift"]
        ),
        .testTarget(name: "OzOChoresTests", dependencies: ["OzOChores"], path: "AppTests")
    ]
)
