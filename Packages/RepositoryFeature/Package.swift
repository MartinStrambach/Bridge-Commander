// swift-tools-version: 6.2
import PackageDescription

let package = Package(
	name: "RepositoryFeature",
	platforms: [.macOS(.v26)],
	products: [
		.library(name: "RepositoryFeature", targets: ["RepositoryFeature"]),
	],
	dependencies: [
		.package(url: "https://github.com/pointfreeco/swift-composable-architecture.git", from: "1.27.1", traits: ["ComposableArchitecture2Deprecations", "ComposableArchitecture2DeprecationOverloads"]),
		.package(path: "../GitCore"),
		.package(path: "../GitGraphFeature"),
		.package(path: "../AppUI"),
		.package(path: "../ClaudeCode"),
		.package(path: "../CloneRepositoryFeature"),
		.package(path: "../CreateWorktreeFeature"),
		.package(path: "../Settings"),
		.package(path: "../ToolsIntegration"),
		.package(path: "../GitHosting"),
		.package(path: "../TerminalFeature"),
		.package(path: "../GitActionsMenu"),
		.package(path: "../PullRequestMenu"),
		.package(path: "../ActionButtons"),
		.package(path: "../StagingFeature"),
		.package(path: "../YouTrackMenu"),
		.package(path: "../WorktreeRemovalFeature"),
		.package(url: "https://github.com/MartinStrambach/Homer-console-mac-app", from: "0.7.1"),
		.package(path: "../SimulatorFeature"),
	],
	targets: [
		.target(
			name: "RepositoryFeature",
			dependencies: [
				.product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
				.product(name: "GitCore", package: "GitCore"),
				.product(name: "GitGraphFeature", package: "GitGraphFeature"),
				.product(name: "AppUI", package: "AppUI"),
				.product(name: "ClaudeCode", package: "ClaudeCode"),
				.product(name: "CloneRepositoryFeature", package: "CloneRepositoryFeature"),
				.product(name: "CreateWorktreeFeature", package: "CreateWorktreeFeature"),
				.product(name: "Settings", package: "Settings"),
				.product(name: "ToolsIntegration", package: "ToolsIntegration"),
				.product(name: "GitHosting", package: "GitHosting"),
				.product(name: "TerminalFeature", package: "TerminalFeature"),
				.product(name: "GitActionsMenu", package: "GitActionsMenu"),
				.product(name: "PullRequestMenu", package: "PullRequestMenu"),
				.product(name: "ActionButtons", package: "ActionButtons"),
				.product(name: "StagingFeature", package: "StagingFeature"),
				.product(name: "YouTrackMenu", package: "YouTrackMenu"),
				.product(name: "WorktreeRemovalFeature", package: "WorktreeRemovalFeature"),
				.product(name: "HomerFeature", package: "Homer-console-mac-app"),
				.product(name: "SimulatorFeature", package: "SimulatorFeature"),
			]
		),
		.testTarget(
			name: "RepositoryFeatureTests",
			dependencies: [
				"RepositoryFeature",
				.product(name: "ActionButtons", package: "ActionButtons"),
				.product(name: "ClaudeCode", package: "ClaudeCode"),
				.product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
				.product(name: "GitCore", package: "GitCore"),
				.product(name: "GitGraphFeature", package: "GitGraphFeature"),
				.product(name: "GitActionsMenu", package: "GitActionsMenu"),
				.product(name: "PullRequestMenu", package: "PullRequestMenu"),
				.product(name: "Settings", package: "Settings"),
				.product(name: "ToolsIntegration", package: "ToolsIntegration"),
				.product(name: "CloneRepositoryFeature", package: "CloneRepositoryFeature"),
				.product(name: "CreateWorktreeFeature", package: "CreateWorktreeFeature"),
				.product(name: "YouTrackMenu", package: "YouTrackMenu"),
				.product(name: "WorktreeRemovalFeature", package: "WorktreeRemovalFeature"),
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
