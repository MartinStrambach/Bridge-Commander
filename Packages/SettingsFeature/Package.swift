// swift-tools-version: 6.2
import PackageDescription

// The Settings screen: its reducer, view and backup. Only the app target uses it; features read
// the settings through the Settings package's `@Shared` keys and value types (see README.md).
let package = Package(
	name: "SettingsFeature",
	platforms: [.macOS(.v26)],
	products: [
		.library(name: "SettingsFeature", targets: ["SettingsFeature"]),
	],
	dependencies: [
		.package(url: "https://github.com/pointfreeco/swift-composable-architecture.git", from: "1.26.1", traits: ["ComposableArchitecture2Deprecations", "ComposableArchitecture2DeprecationOverloads"]),
		.package(url: "https://github.com/pointfreeco/swift-dependencies", from: "1.15.0"),
		.package(url: "https://github.com/pointfreeco/swift-sharing", from: "2.9.1"),
		.package(path: "../Settings"),
		.package(path: "../GitHosting"),
		.package(path: "../ToolsIntegration"),
		.package(path: "../AppUI"),
		.package(path: "../ActivityLog"),
	],
	targets: [
		.target(
			name: "SettingsFeature",
			dependencies: [
				.product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
				.product(name: "Dependencies", package: "swift-dependencies"),
				.product(name: "DependenciesMacros", package: "swift-dependencies"),
				.product(name: "Sharing", package: "swift-sharing"),
				.product(name: "Settings", package: "Settings"),
				.product(name: "GitHosting", package: "GitHosting"),
				.product(name: "ToolsIntegration", package: "ToolsIntegration"),
				.product(name: "AppUI", package: "AppUI"),
				.product(name: "ActivityLog", package: "ActivityLog"),
			]
		),
		.testTarget(
			name: "SettingsFeatureTests",
			dependencies: [
				"SettingsFeature",
				.product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
				.product(name: "Settings", package: "Settings"),
				.product(name: "GitHosting", package: "GitHosting"),
				.product(name: "ToolsIntegration", package: "ToolsIntegration"),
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
