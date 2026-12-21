// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "OmarchySplashKit",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(
            name: "OmarchySplashKit",
            targets: ["OmarchySplashKit"]
        ),
    ],
    targets: [
        .target(
            name: "OmarchySplashKit"
        ),
        .testTarget(
            name: "OmarchySplashKitTests",
            dependencies: ["OmarchySplashKit"]
        ),
    ]
)
