// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "JackdawKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "JackdawKit", targets: ["JackdawKit"]),
        // No C2PA: small enough for the lock-screen capture extension.
        .library(name: "JackdawCore", targets: ["JackdawCore"])
    ],
    dependencies: [
        // Content Authenticity Initiative bindings to c2pa-rs. Pinned exactly: a
        // provenance tool should not pick up signing changes without review.
        .package(url: "https://github.com/contentauth/c2pa-swift.git", exact: "0.1.0"),
        // Tests only: certificates with chosen fields, to forge a signer. Already resolved
        // through c2pa-swift; pinned to that version.
        .package(url: "https://github.com/apple/swift-certificates.git", exact: "1.21.2")
    ],
    targets: [
        .target(name: "JackdawCore"),
        .target(
            name: "JackdawKit",
            dependencies: ["JackdawCore", .product(name: "C2PA", package: "c2pa-swift")]
        ),
        .testTarget(
            name: "JackdawKitTests",
            dependencies: ["JackdawKit", "JackdawCore", .product(name: "X509", package: "swift-certificates")]
        )
    ]
)
