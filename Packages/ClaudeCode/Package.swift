// swift-tools-version: 6.2
import PackageDescription

let package = Package(
	name: "ClaudeCode",
	platforms: [.macOS(.v26)],
	products: [
		.library(name: "ClaudeCode", targets: ["ClaudeCode"]),
	],
	dependencies: [],
	targets: [
		.target(
			name: "ClaudeCode",
			dependencies: []
		),
		.testTarget(
			name: "ClaudeCodeTests",
			dependencies: ["ClaudeCode"]
		),
	]
)

for target in package.targets {
    target.swiftSettings = (target.swiftSettings ?? []) + [
        .treatAllWarnings(as: .error),
        .enableUpcomingFeature("MemberImportVisibility"),
    ]
}
