// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacDisplay",
    platforms: [.macOS(.v14)],
    targets: [
        // Declarations for private Apple APIs (CGVirtualDisplay, IOAVService, CoreDisplay, ...).
        .target(name: "CPrivate", path: "Sources/CPrivate"),
        .executableTarget(
            name: "MacDisplay",
            dependencies: ["CPrivate"],
            path: "Sources/MacDisplay",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("IOKit"),
                .linkedFramework("Metal"),
                .linkedFramework("ServiceManagement"),
                .unsafeFlags(["-F/System/Library/PrivateFrameworks"]),
            ]
        ),
    ]
)
