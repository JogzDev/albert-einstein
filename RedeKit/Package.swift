// swift-tools-version: 6.2
import PackageDescription

// Pure logic (no UIKit/SwiftUI/PhotoKit) so it can be tested on the Mac with `swift test`.
let package = Package(
    name: "RedeKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [.library(name: "RedeKit", targets: ["RedeKit"])],
    targets: [
        .target(name: "RedeKit"),
        .testTarget(name: "RedeKitTests", dependencies: ["RedeKit"]),
    ]
)
