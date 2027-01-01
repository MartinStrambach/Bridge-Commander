// swift-tools-version: 6.2
import PackageDescription

let package = Package(
	name: "ActionButtons",
	platforms: [.macOS(.v26)],
	products: [
		.library(name: "ActionButtons", targets: ["ActionButtons"]),
	],
	dependencies: [
		.package(path: "../ClaudeCode"),
		.package(url: "https://github.com/pointfreeco/swift-composable-architecture.git", from: "1.27.1", traits: ["ComposableArchitecture2Deprecations", "ComposableArchitecture2DeprecationOverloads"]),
		.package(path: "../AppUI"),
		.package(path: "../AppSettings"),
		.package(path: "../ToolsIntegration"),
	],
	targets: [
		.target(
			name: "ActionButtons",
			dependencies: [
				.product(name: "ClaudeCode", package: "ClaudeCode"),
				.product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
				.product(name: "AppUI", package: "AppUI"),
				.product(name: "AppSettings", package: "AppSettings"),
				.product(name: "ToolsIntegration", package: "ToolsIntegration"),
			]
		),
		.testTarget(
			name: "ActionButtonsTests",
			dependencies: [
				"ActionButtons",
				.product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
				.product(name: "AppUI", package: "AppUI"),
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
