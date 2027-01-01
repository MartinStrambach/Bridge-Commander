// swift-tools-version: 6.2
import PackageDescription

let package = Package(
	name: "PullRequestMenu",
	platforms: [.macOS(.v26)],
	products: [
		.library(name: "PullRequestMenu", targets: ["PullRequestMenu"]),
	],
	dependencies: [
		.package(url: "https://github.com/pointfreeco/swift-composable-architecture.git", from: "1.27.1", traits: ["ComposableArchitecture2Deprecations", "ComposableArchitecture2DeprecationOverloads"]),
		.package(path: "../AppUI"),
		.package(path: "../ClaudeCode"),
		.package(path: "../GitHosting"),
		.package(path: "../AppSettings"),
	],
	targets: [
		.target(
			name: "PullRequestMenu",
			dependencies: [
				.product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
				.product(name: "AppUI", package: "AppUI"),
				.product(name: "ClaudeCode", package: "ClaudeCode"),
				.product(name: "GitHosting", package: "GitHosting"),
				.product(name: "AppSettings", package: "AppSettings"),
			]
		),
		.testTarget(
			name: "PullRequestMenuTests",
			dependencies: [
				"PullRequestMenu",
				.product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
				.product(name: "GitHosting", package: "GitHosting"),
				.product(name: "AppSettings", package: "AppSettings"),
				.product(name: "AppUI", package: "AppUI"),
				.product(name: "ClaudeCode", package: "ClaudeCode"),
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
