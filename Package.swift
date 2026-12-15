// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MouseBridge",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "MouseBridge", targets: ["MouseBridge"])
    ],
    targets: [
        .executableTarget(
            name: "MouseBridge",
            path: "Sources/MouseBridge",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("Network")
            ]
        )
    ]
)
