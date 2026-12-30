import Foundation
import ProcessExecution

/// A scheme whose Run action launches an app — what the pane's Run button can build and start.
public struct XcodeScheme: Equatable, Identifiable, Sendable {
	public var name: String
	/// The app the Run action launches, as it is named in the build products ("MyApp.app");
	/// `nil` for a scheme Xcode makes up, which has no file to read it from — the run script then
	/// takes the first app among the targets the scheme builds.
	public var productName: String?
	/// What the app is built for, read from its target's build settings; `nil` when the project
	/// file does not say (they are in an `.xcconfig`), which is run on the simulator.
	public var platform: Platform?

	public var id: String { name }

	/// Whether Run builds the app for this Mac and starts it here, rather than on the simulator.
	public var runsOnMac: Bool { platform == .macOS }

	public init(name: String, productName: String?, platform: Platform? = nil) {
		self.name = name
		self.productName = productName
		self.platform = platform
	}

	public enum Platform: Equatable, Sendable {
		/// Runs on the simulator — including an app that runs on the Mac as well.
		case iOS
		/// Runs only on the Mac.
		case macOS
	}
}

/// Finds the runnable schemes of a workspace or project by reading their `.xcscheme` files rather
/// than asking `xcodebuild -list`, which lists every framework and test scheme with no way to tell
/// which of them launch an app: a Tuist workspace has around a hundred schemes, of which a handful
/// run something.
///
/// A project with no scheme files at all (XcodeGen without `schemes:`, a project whose schemes
/// Xcode makes up per target) has its schemes listed by `xcodebuild -list` instead, unfiltered.
public nonisolated enum XcodeSchemeScanner {
	/// The runnable schemes of the `.xcworkspace` or `.xcodeproj` at `containerPath`, sorted by
	/// name — or, when it has no scheme files, every scheme `xcodebuild -list` names.
	public static func schemes(in containerPath: String, userName: String = NSUserName()) async -> [XcodeScheme] {
		let scan = scanSchemeFiles(in: containerPath, userName: userName)
		guard !scan.foundSchemeFiles else {
			return scan.schemes
		}

		let flag = containerPath.hasSuffix(".xcworkspace") ? "-workspace" : "-project"
		let result = await ProcessRunner.run(
			executableURL: URL(fileURLWithPath: "/usr/bin/xcrun"),
			arguments: ["xcodebuild", "-list", "-json", flag, containerPath]
		)
		guard result.success else {
			return []
		}
		// Xcode names the schemes it makes up after their targets.
		let isProject = containerPath.hasSuffix(".xcodeproj")
		var projects = XcodeTargetPlatform.Projects()
		return schemeNames(inListJSON: result.output)
			.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
			.map { name in
				let platform = isProject ? projects.platform(ofTargetNamed: name, inProject: containerPath) : nil
				return XcodeScheme(name: name, productName: nil, platform: platform)
			}
	}

	/// The schemes `xcodebuild -list -json` printed, for a workspace or a project.
	static func schemeNames(inListJSON data: Data) -> [String] {
		struct Listing: Decodable {
			struct Container: Decodable {
				var schemes: [String]?
			}

			var workspace: Container?
			var project: Container?
		}

		guard let listing = try? JSONDecoder().decode(Listing.self, from: data) else {
			return []
		}
		return listing.workspace?.schemes ?? listing.project?.schemes ?? []
	}

	/// The runnable schemes among the container's scheme files, sorted by name: shared ones and
	/// `userName`'s own, from the container and, for a workspace, from every project it
	/// references. A name found twice keeps the first. `foundSchemeFiles` tells a container whose
	/// schemes all launch nothing from one that has no scheme files.
	static func scanSchemeFiles(in containerPath: String, userName: String) -> (schemes: [XcodeScheme], foundSchemeFiles: Bool) {
		let fileManager = FileManager.default
		var containers = [containerPath]
		if containerPath.hasSuffix(".xcworkspace") {
			let contentsPath = (containerPath as NSString).appendingPathComponent("contents.xcworkspacedata")
			if let data = fileManager.contents(atPath: contentsPath) {
				let workspaceDirectory = (containerPath as NSString).deletingLastPathComponent
				containers += projectPaths(inWorkspaceContents: data, workspaceDirectory: workspaceDirectory)
			}
		}

		var schemes: [XcodeScheme] = []
		var seen: Set<String> = []
		var foundSchemeFiles = false
		var projects = XcodeTargetPlatform.Projects()
		for container in containers {
			// A scheme's `container:` references are relative to the folder of the workspace or
			// project that holds it.
			let containerFolder = (container as NSString).deletingLastPathComponent
			let folders = [
				"xcshareddata/xcschemes",
				"xcuserdata/\(userName).xcuserdatad/xcschemes",
			].map { (container as NSString).appendingPathComponent($0) }

			for folder in folders {
				let files = (try? fileManager.contentsOfDirectory(atPath: folder)) ?? []
				for file in files.sorted() where file.hasSuffix(".xcscheme") {
					foundSchemeFiles = true
					let name = (file as NSString).deletingPathExtension
					guard
						!seen.contains(name),
						let data = fileManager.contents(atPath: (folder as NSString).appendingPathComponent(file)),
						let runnable = runnable(inScheme: data)
					else {
						continue
					}
					seen.insert(name)
					schemes.append(XcodeScheme(
						name: name,
						productName: runnable.productName,
						platform: runnable.platform(containerFolder: containerFolder, projects: &projects)
					))
				}
			}
		}
		let sorted = schemes.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
		return (sorted, foundSchemeFiles)
	}

	/// The `.app` a scheme's Run action launches (its `LaunchAction`'s `BuildableProductRunnable`),
	/// or `nil` when it launches nothing or something else — a test bundle, a command-line tool.
	static func runnableProductName(inScheme data: Data) -> String? {
		runnable(inScheme: data)?.productName
	}

	/// The app a scheme's Run action launches, and where its target is.
	static func runnable(inScheme data: Data) -> Runnable? {
		let delegate = SchemeParserDelegate()
		let parser = XMLParser(data: data)
		parser.delegate = delegate
		parser.parse()
		guard let name = delegate.runnable.productName, name.hasSuffix(".app") else {
			return nil
		}
		return delegate.runnable
	}

	/// A scheme's `BuildableProductRunnable`.
	struct Runnable: Equatable {
		var productName: String?
		/// The target's id in its project (`BlueprintIdentifier`).
		var targetId: String?
		/// The project holding the target, as the scheme names it (`container:App.xcodeproj`).
		var referencedContainer: String?
		/// The build configuration the Run action uses, whose settings decide the platform.
		var configuration: String?

		/// The platform of the target, whose project the scheme names relative to
		/// `containerFolder`.
		func platform(containerFolder: String, projects: inout XcodeTargetPlatform.Projects) -> XcodeScheme.Platform? {
			guard
				let targetId,
				let referencedContainer,
				referencedContainer.hasPrefix("container:")
			else {
				return nil
			}
			let project = (containerFolder as NSString)
				.appendingPathComponent(String(referencedContainer.dropFirst("container:".count)))
			return projects.platform(ofTargetId: targetId, inProject: project, configuration: configuration)
		}
	}

	/// The `.xcodeproj`s a workspace's `contents.xcworkspacedata` references, as absolute paths.
	/// A location is relative to the enclosing group (`group:`), to the workspace's folder
	/// (`container:`), or absolute (`absolute:`); groups nest.
	static func projectPaths(inWorkspaceContents data: Data, workspaceDirectory: String) -> [String] {
		let delegate = WorkspaceParserDelegate(workspaceDirectory: workspaceDirectory)
		let parser = XMLParser(data: data)
		parser.delegate = delegate
		parser.parse()
		return delegate.projectPaths
	}
}

private nonisolated final class SchemeParserDelegate: NSObject, XMLParserDelegate {
	private var isInLaunchAction = false
	private var isInRunnable = false
	private(set) var runnable = XcodeSchemeScanner.Runnable()

	func parser(
		_ parser: XMLParser,
		didStartElement elementName: String,
		namespaceURI: String?,
		qualifiedName: String?,
		attributes: [String: String] = [:]
	) {
		switch elementName {
		case "LaunchAction":
			isInLaunchAction = true
			runnable.configuration = attributes["buildConfiguration"]
		case "BuildableProductRunnable" where isInLaunchAction:
			isInRunnable = true
		case "BuildableReference" where isInRunnable && runnable.productName == nil:
			runnable.productName = attributes["BuildableName"]
			runnable.targetId = attributes["BlueprintIdentifier"]
			runnable.referencedContainer = attributes["ReferencedContainer"]
		default:
			break
		}
	}

	func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
		switch elementName {
		case "LaunchAction":
			isInLaunchAction = false
		case "BuildableProductRunnable":
			isInRunnable = false
		default:
			break
		}
	}
}

private nonisolated final class WorkspaceParserDelegate: NSObject, XMLParserDelegate {
	private let workspaceDirectory: String
	/// The folder each open `Group` stands for, innermost last.
	private var groupFolders: [String]
	private(set) var projectPaths: [String] = []

	init(workspaceDirectory: String) {
		self.workspaceDirectory = workspaceDirectory
		self.groupFolders = [workspaceDirectory]
	}

	private func resolve(_ location: String?) -> String? {
		guard let location, let colon = location.firstIndex(of: ":") else {
			return nil
		}
		let kind = location[..<colon]
		let path = String(location[location.index(after: colon)...])
		switch kind {
		case "group":
			return ((groupFolders.last ?? workspaceDirectory) as NSString).appendingPathComponent(path)
		case "container":
			return (workspaceDirectory as NSString).appendingPathComponent(path)
		case "absolute":
			return path
		default:
			return nil
		}
	}

	func parser(
		_ parser: XMLParser,
		didStartElement elementName: String,
		namespaceURI: String?,
		qualifiedName: String?,
		attributes: [String: String] = [:]
	) {
		switch elementName {
		case "Group":
			// A group with no location of its own is only a folder in the navigator.
			groupFolders.append(resolve(attributes["location"]) ?? groupFolders.last ?? workspaceDirectory)
		case "FileRef":
			if let path = resolve(attributes["location"]), path.hasSuffix(".xcodeproj") {
				projectPaths.append((path as NSString).standardizingPath)
			}
		default:
			break
		}
	}

	func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
		if elementName == "Group", groupFolders.count > 1 {
			groupFolders.removeLast()
		}
	}
}
