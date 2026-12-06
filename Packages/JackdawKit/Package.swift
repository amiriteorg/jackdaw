// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "JackdawKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "JackdawKit", targets: ["JackdawKit"])
    ],
    dependencies: [
        // Content Authenticity Initiative bindings to c2pa-rs. Pinned exactly: a
        // provenance tool should not pick up signing changes without review.
        .package(url: "https://github.com/contentauth/c2pa-swift.git", exact: "0.1.0")
    ],
    targets: [
        .target(
            name: "JackdawKit",
            dependencies: [.product(name: "C2PA", package: "c2pa-swift")]
        ),
        .testTarget(
            name: "JackdawKitTests",
            dependencies: ["JackdawKit"]
        )
    ]
)
