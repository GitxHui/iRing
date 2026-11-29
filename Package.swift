// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "iRing",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "iRing", targets: ["iRing"]),
        .library(name: "iRingCore", targets: ["iRingCore"])
    ],
    dependencies: [
        .package(path: "Packages/Vortex")
    ],
    targets: [
        .target(
            name: "iRingCore",
            path: "Sources/iRing",
            exclude: ["App", "UI"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "iRing",
            dependencies: [
                "iRingCore",
                .product(name: "Vortex", package: "Vortex")
            ],
            path: "Sources/iRing",
            exclude: ["Models", "Core"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "iRingSelfTest",
            dependencies: ["iRingCore"],
            path: "Tests/iRingSelfTest",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
