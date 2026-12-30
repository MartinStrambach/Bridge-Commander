import Foundation

/// Which platform a project's target builds for, read from the build settings in its
/// `project.pbxproj` — what tells a Mac app, which Run starts on this Mac, from one it runs on the
/// simulator.
///
/// Only settings written in the project file count: `SDKROOT` and `SUPPORTED_PLATFORMS` from an
/// `.xcconfig` file are not seen. Without any in the project file, the platform is unknown and the
/// app runs on the simulator, as before; a target whose `.xcconfig` overrides the project's `SDKROOT`
/// is taken for the project's platform.
nonisolated enum XcodeTargetPlatform {
	/// The project files a scan of schemes has read, each parsed once however many schemes name it:
	/// a large app's takes a noticeable part of a second.
	struct Projects {
		private var objectsByPath: [String: [String: [String: Any]]] = [:]

		/// The platform of the target with `targetId` (a scheme's `BlueprintIdentifier`) in the
		/// `.xcodeproj` at `projectPath`, with `configuration`'s build settings.
		mutating func platform(ofTargetId targetId: String, inProject projectPath: String, configuration: String?) -> XcodeScheme.Platform? {
			XcodeTargetPlatform.platform(ofTarget: targetId, objects: objects(inProject: projectPath), configuration: configuration)
		}

		/// The platform of the target named `name` in the `.xcodeproj` at `projectPath` — for a
		/// scheme Xcode made up, which is named after its target and has no file naming the
		/// target's id.
		mutating func platform(ofTargetNamed name: String, inProject projectPath: String) -> XcodeScheme.Platform? {
			let objects = objects(inProject: projectPath)
			guard
				let targetId = objects.first(where: { ($0.value["isa"] as? String) == "PBXNativeTarget" && ($0.value["name"] as? String) == name })?.key
			else {
				return nil
			}
			return XcodeTargetPlatform.platform(ofTarget: targetId, objects: objects, configuration: nil)
		}

		/// Empty for a project file that cannot be read, which is not tried again.
		private mutating func objects(inProject projectPath: String) -> [String: [String: Any]] {
			if let objects = objectsByPath[projectPath] {
				return objects
			}
			let file = (projectPath as NSString).appendingPathComponent("project.pbxproj")
			let objects = FileManager.default.contents(atPath: file).flatMap(XcodeTargetPlatform.objects(inProjectFile:)) ?? [:]
			objectsByPath[projectPath] = objects
			return objects
		}
	}

	/// The platform the build settings name: `SUPPORTED_PLATFORMS` when it is set — a target that
	/// can run on the simulator does, even when it also runs on the Mac — else `SDKROOT`.
	static func platform(buildSettings: [String: Any]) -> XcodeScheme.Platform? {
		if let platforms = words(buildSettings["SUPPORTED_PLATFORMS"]), !platforms.isEmpty {
			if platforms.contains("iphonesimulator") {
				return .iOS
			}
			return platforms.contains("macosx") ? .macOS : nil
		}
		switch words(buildSettings["SDKROOT"])?.first {
		case "macosx": return .macOS
		case "iphoneos": return .iOS
		default: return nil
		}
	}

	/// The project file's objects by id.
	static func objects(inProjectFile data: Data) -> [String: [String: Any]]? {
		// The project file is an old-style (OpenStep) property list, which Foundation still reads.
		let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
		return (plist as? [String: Any])?["objects"] as? [String: [String: Any]]
	}

	/// The target's build settings over the project's, so a target inherits what it does not set.
	static func platform(ofTarget targetId: String, objects: [String: [String: Any]], configuration: String?) -> XcodeScheme.Platform? {
		func settings(ofConfigurationList listId: Any?) -> [String: Any] {
			guard
				let listId = listId as? String,
				let configurationIds = objects[listId]?["buildConfigurations"] as? [String]
			else {
				return [:]
			}
			let configurations = configurationIds.compactMap { objects[$0] }
			let wanted = configuration ?? objects[listId]?["defaultConfigurationName"] as? String
			let chosen = configurations.first { ($0["name"] as? String) == wanted } ?? configurations.first
			return chosen?["buildSettings"] as? [String: Any] ?? [:]
		}

		guard let target = objects[targetId] else {
			return nil
		}
		let project = objects.values.first { ($0["isa"] as? String) == "PBXProject" }
		let merged = settings(ofConfigurationList: project?["buildConfigurationList"])
			.merging(settings(ofConfigurationList: target["buildConfigurationList"])) { _, target in target }
		return platform(buildSettings: merged)
	}

	/// A setting's words, without `$(inherited)` and other references, which name no platform.
	private static func words(_ value: Any?) -> [String]? {
		let words: [String]
		switch value {
		case let string as String:
			words = string.split(whereSeparator: \.isWhitespace).map(String.init)
		case let array as [String]:
			words = array
		default:
			return nil
		}
		return words.filter { !$0.hasPrefix("$") }
	}
}
