// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AppCore",
    defaultLocalization: "en",
    platforms: [
        .iOS("26.0"),
        .macOS("26.0")
    ],
    products: [
        .library(name: "AppCore", targets: ["AppCore"])
    ],
    dependencies: [
        .package(url: "https://github.com/stasel/WebRTC.git", from: "152.0.0")
    ],
    targets: [
        .target(
            name: "AppCore",
            dependencies: [
                .product(name: "WebRTC", package: "WebRTC", condition: .when(platforms: [.iOS, .macOS]))
            ],
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "AppCoreTests",
            dependencies: ["AppCore"]
        )
    ]
)
