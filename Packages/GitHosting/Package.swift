// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "GitHosting",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "GitHosting", targets: ["GitHosting"]),
    ],
    dependencies: [
        .package(url: "https://github.com/pointfreeco/swift-dependencies", from: "1.15.0"),
        .package(url: "https://github.com/pointfreeco/swift-sharing", from: "2.9.1"),
        .package(path: "../GitCore"),
        .package(path: "../ActivityLog"),
        .package(path: "../KeychainStorage"),
    ],
    targets: [
        .target(
            name: "GitHosting",
            dependencies: [
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "DependenciesMacros", package: "swift-dependencies"),
                .product(name: "Sharing", package: "swift-sharing"),
                .product(name: "GitCore", package: "GitCore"),
                .product(name: "ActivityLog", package: "ActivityLog"),
                .product(name: "KeychainStorage", package: "KeychainStorage"),
            ]
        ),
        .testTarget(
            name: "GitHostingTests",
            dependencies: [
                "GitHosting",
                .product(name: "GitCore", package: "GitCore"),
            ]
        ),
    ]
)

for target in package.targets {
    target.swiftSettings = (target.swiftSettings ?? []) + [
        .treatAllWarnings(as: .error),
        .enableUpcomingFeature("MemberImportVisibility"),
    ]
}
