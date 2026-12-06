// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "MoriartyKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "MoriartyKit", targets: ["MoriartyKit"])
    ],
    dependencies: [
        // Content Authenticity Initiative bindings to c2pa-rs. Pinned exactly: a
        // provenance tool should not pick up signing changes without review.
        .package(url: "https://github.com/contentauth/c2pa-swift.git", exact: "0.1.0")
    ],
    targets: [
        .target(
            name: "MoriartyKit",
            dependencies: [.product(name: "C2PA", package: "c2pa-swift")]
        ),
        .testTarget(
            name: "MoriartyKitTests",
            dependencies: ["MoriartyKit"]
        )
    ]
)
