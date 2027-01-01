// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AppUI",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "AppUI", targets: ["AppUI"]),
    ],
    targets: [
        // Depends on the system frameworks only. It owns its own diff display models, which the
        // DiffModelMapping package converts GitCore's into, and its views take values and closures
        // rather than stores.
        .target(
            name: "AppUI",
            resources: [.process("Resources")]
        ),
        .testTarget(name: "AppUITests", dependencies: ["AppUI"]),
    ]
)

for target in package.targets {
    target.swiftSettings = (target.swiftSettings ?? []) + [
        .treatAllWarnings(as: .error),
        .enableUpcomingFeature("MemberImportVisibility"),
    ]
}
