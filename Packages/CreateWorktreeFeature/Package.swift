// swift-tools-version: 6.2
import PackageDescription

let package = Package(
	name: "CreateWorktreeFeature",
	platforms: [.macOS(.v26)],
	products: [
		.library(name: "CreateWorktreeFeature", targets: ["CreateWorktreeFeature"]),
	],
	dependencies: [
		.package(path: "../ClaudeCode"),
		.package(url: "https://github.com/pointfreeco/swift-composable-architecture.git", from: "1.27.1", traits: ["ComposableArchitecture2Deprecations", "ComposableArchitecture2DeprecationOverloads"]),
		.package(path: "../AppUI"),
		.package(path: "../GitCore"),
		.package(path: "../GitHosting"),
		.package(path: "../AppSettings"),
		.package(path: "../ToolsIntegration"),
	],
	targets: [
		.target(
			name: "CreateWorktreeFeature",
			dependencies: [
				.product(name: "ClaudeCode", package: "ClaudeCode"),
				.product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
				.product(name: "AppUI", package: "AppUI"),
				.product(name: "GitCore", package: "GitCore"),
				.product(name: "GitHosting", package: "GitHosting"),
				.product(name: "AppSettings", package: "AppSettings"),
				.product(name: "ToolsIntegration", package: "ToolsIntegration"),
			]
		),
		.testTarget(
			name: "CreateWorktreeFeatureTests",
			dependencies: [
				"CreateWorktreeFeature",
				.product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
				.product(name: "GitCore", package: "GitCore"),
				.product(name: "GitHosting", package: "GitHosting"),
				.product(name: "AppSettings", package: "AppSettings"),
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
