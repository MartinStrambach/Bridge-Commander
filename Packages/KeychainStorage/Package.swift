// swift-tools-version: 6.2
import PackageDescription

let package = Package(
	name: "KeychainStorage",
	platforms: [.macOS(.v26)],
	products: [
		.library(name: "KeychainStorage", targets: ["KeychainStorage"]),
	],
	dependencies: [
		.package(url: "https://github.com/pointfreeco/swift-dependencies", from: "1.15.0"),
		.package(url: "https://github.com/pointfreeco/swift-sharing", from: "2.9.1"),
		.package(path: "../ActivityLog"),
	],
	targets: [
		.target(
			name: "KeychainStorage",
			dependencies: [
				.product(name: "Dependencies", package: "swift-dependencies"),
				.product(name: "Sharing", package: "swift-sharing"),
				.product(name: "ActivityLog", package: "ActivityLog"),
			]
		),
		.testTarget(
			name: "KeychainStorageTests",
			dependencies: [
				"KeychainStorage",
				.product(name: "Dependencies", package: "swift-dependencies"),
				.product(name: "Sharing", package: "swift-sharing"),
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
