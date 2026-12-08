// swift-tools-version: 6.2
import PackageDescription

// Converts GitCore's diff models into AppUI's, for every feature that renders a diff. A package of
// its own so that AppUI's manifest does not depend on GitCore (see README.md).
let package = Package(
	name: "DiffModelMapping",
	platforms: [.macOS(.v26)],
	products: [
		.library(name: "DiffModelMapping", targets: ["DiffModelMapping"]),
	],
	dependencies: [
		.package(path: "../AppUI"),
		.package(path: "../GitCore"),
	],
	targets: [
		.target(
			name: "DiffModelMapping",
			dependencies: [
				.product(name: "AppUI", package: "AppUI"),
				.product(name: "GitCore", package: "GitCore"),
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
