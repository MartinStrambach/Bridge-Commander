import Foundation
import Testing
@testable import ClaudeCode

@Suite("Wake-up hook")
struct ClaudeWakeUpHookTests {
	/// Quotes and `$(…)` in the path must reach the file system as they are.
	private let marker = FileManager.default.temporaryDirectory.appending(component: "it's $(id) `x` & \(UUID().uuidString)")

	private func runHook(_ input: String) throws {
		struct Settings: Decodable {
			struct Matcher: Decodable {
				struct Hook: Decodable {
					var type: String
					var command: String
				}

				var hooks: [Hook]
			}

			var hooks: [String: [Matcher]]
		}

		let variable = ClaudeWakeUpHook.environment(marker: marker)
		let prefix = ClaudeWakeUpHook.settingsVariable + "="
		#expect(variable.hasPrefix(prefix))
		let settings = try JSONDecoder().decode(Settings.self, from: Data(variable.dropFirst(prefix.count).utf8))
		let hook = try #require(settings.hooks["Stop"]?.first?.hooks.first)
		#expect(hook.type == "command")

		let shell = Process()
		shell.executableURL = URL(fileURLWithPath: "/bin/sh")
		shell.arguments = ["-c", hook.command]
		let pipe = Pipe()
		shell.standardInput = pipe
		try shell.run()
		try pipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))
		try pipe.fileHandleForWriting.close()
		shell.waitUntilExit()
		#expect(shell.terminationStatus == 0)
	}

	private var isMarked: Bool {
		FileManager.default.fileExists(atPath: marker.path(percentEncoded: false))
	}

	@Test("the file is there from the turn that leaves a wake-up to the one that leaves none")
	func marks() throws {
		defer { try? FileManager.default.removeItem(at: marker) }
		try runHook(#"{"background_tasks":[],"session_crons":[]}"#)
		#expect(!isMarked)
		try runHook(#"{"background_tasks":[],"session_crons":[{"id":"1","schedule":"1 12 2 1 *"}]}"#)
		#expect(isMarked)
		try runHook(#"{"background_tasks":[],"session_crons":[]}"#)
		#expect(!isMarked)
	}

	@Test("Claude writing about a wake-up is not one, and neither is an input without the list")
	func ignoresText() throws {
		defer { try? FileManager.default.removeItem(at: marker) }
		try runHook(#"{"last_assistant_message":"\"session_crons\":[{","session_crons":[]}"#)
		#expect(!isMarked)
		try runHook("{}")
		#expect(!isMarked)
	}
}
