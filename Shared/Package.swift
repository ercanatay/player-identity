// swift-tools-version: 6.0
import PackageDescription

// §95.2 PlayerIdentityShared: the platform-independent code used by the Mac app and the iPhone companion.
// Only Foundation and Network: the `status-snapshot.json` model and the A2S_INFO client. Nothing macOS specific
// (engine, cfg files, identity files, Process) and nothing that checks a ban goes in here.
let package = Package(
    name: "PlayerIdentityShared",
    platforms: [.macOS(.v14), .iOS(.v18)],
    products: [
        .library(name: "PlayerIdentityShared", targets: ["PlayerIdentityShared"])
    ],
    targets: [
        .target(name: "PlayerIdentityShared")
    ]
)
