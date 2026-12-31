// swift-tools-version: 6.2
import PackageDescription

let package = Package(
	name: "CloneRepositoryFeature",
	platforms: [.macOS(.v26)],
	products: [
		.library(name: "CloneRepositoryFeature", targets: ["CloneRepositoryFeature"]),
	],
	dependencies: [
		.package(url: "https://github.com/pointfreeco/swift-composable-architecture.git", from: "1.27.1", traits: ["ComposableArchitecture2Deprecations", "ComposableArchitecture2DeprecationOverloads"]),
		.package(path: "../AppUI"),
		.package(path: "../GitCore"),
		.package(path: "../Settings"),
	],
	targets: [
		.target(
			name: "CloneRepositoryFeature",
			dependencies: [
				.product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
				.product(name: "AppUI", package: "AppUI"),
				.product(name: "GitCore", package: "GitCore"),
				.product(name: "Settings", package: "Settings"),
			]
		),
		.testTarget(
			name: "CloneRepositoryFeatureTests",
			dependencies: [
				"CloneRepositoryFeature",
				.product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
				.product(name: "GitCore", package: "GitCore"),
				.product(name: "Settings", package: "Settings"),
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
