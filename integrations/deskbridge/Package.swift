// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DeskflowDeskControl",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "deskflow-desk-control", targets: ["DeskflowDeskControl"])
    ],
    dependencies: [
        // Pinned so a Mac whose Swift is 6.0 can still resolve the package.
        // 1.17 and later require a newer tools version.
        .package(url: "https://github.com/apple/swift-certificates.git", exact: "1.16.0")
    ],
    targets: [
        .executableTarget(
            name: "DeskflowDeskControl",
            dependencies: [
                .product(name: "X509", package: "swift-certificates")
            ],
            path: "Sources/Deskbridge",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("Network"),
                .linkedFramework("Security"),
                .linkedFramework("SystemConfiguration")
            ]
        )
    ]
)
