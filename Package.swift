// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "LLMStudyCore",
    platforms: [
        .iOS("17.0")
    ],
    products: [
        .library(
            name: "LLMStudyCore",
            targets: ["LLMStudyCore"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.0")
    ],
    targets: [
        .target(
            name: "LLMStudyCore",
            dependencies: [
                .product(name: "ZIPFoundation", package: "ZIPFoundation")
            ],
            path: "Sources/LLMStudyCore"
        )
    ]
)
