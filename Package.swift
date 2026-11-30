// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "QingMail",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "QingMail", targets: ["QingMail"])
    ],
    targets: [
        .executableTarget(
            name: "QingMail",
            path: "Sources/QingMail",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "QingMailTests",
            dependencies: ["QingMail"],
            path: "Tests/QingMailTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
