// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "BestDisplay",
    platforms: [.macOS("26.0")],
    products: [.executable(name: "BestDisplay", targets: ["BestDisplay"])],
    targets: [
        // Declares the private CGVirtualDisplay classes so Swift can use them.
        .target(name: "CVirtualDisplay", publicHeadersPath: "include"),
        .executableTarget(
            name: "BestDisplay",
            dependencies: ["CVirtualDisplay"],
            linkerSettings: [.linkedFramework("CoreGraphics"), .linkedFramework("AppKit")]
        ),
        .testTarget(name: "BestDisplayTests", dependencies: ["BestDisplay"]),
    ]
)
