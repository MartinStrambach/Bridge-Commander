// swift-tools-version: 6.2
import PackageDescription

let package = Package(
	name: "TerminalFeature",
	platforms: [.macOS(.v26)],
	products: [
		.library(name: "TerminalFeature", targets: ["TerminalFeature"]),
	],
	dependencies: [
		.package(path: "../ClaudeCode"),
		.package(url: "https://github.com/pointfreeco/swift-identified-collections", from: "1.1.1"),
		.package(url: "https://github.com/migueldeicaza/SwiftTerm", from: "1.99.7", traits: []),
	],
	targets: [
		.target(
			name: "TerminalFeature",
			dependencies: [
				.product(name: "ClaudeCode", package: "ClaudeCode"),
				.product(name: "IdentifiedCollections", package: "swift-identified-collections"),
				.product(name: "SwiftTerm", package: "SwiftTerm"),
			]
		),
		.testTarget(
			name: "TerminalFeatureTests",
			dependencies: [
				"TerminalFeature",
				.product(name: "ClaudeCode", package: "ClaudeCode"),
				.product(name: "IdentifiedCollections", package: "swift-identified-collections"),
				.product(name: "SwiftTerm", package: "SwiftTerm"),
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
