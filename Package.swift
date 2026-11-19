// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacDisplay",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ClarityAutomationProtocol", path: "Sources/MacDisplay/Features/Automation/Protocol",
                swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "clarity-cli", dependencies: ["ClarityAutomationProtocol"], path: "Sources/ClarityCLI",
                          swiftSettings: [.swiftLanguageMode(.v5)]),
        // Declarations for private Apple APIs (CGVirtualDisplay, IOAVService, CoreDisplay, ...).
        .target(name: "CPrivate", path: "Sources/CPrivate"),
        .executableTarget(
            name: "MacDisplay",
            dependencies: ["CPrivate", "ClarityAutomationProtocol"],
            path: "Sources/MacDisplay",
            exclude: ["Features/Automation/Protocol"],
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
