import Foundation
import Testing

@testable import ClaudeCode

struct ClaudeConfigTests {
	private let home = FileManager.default.homeDirectoryForCurrentUser.path

	@Test(arguments: [[:], ["CLAUDE_CONFIG_DIR": ""]])
	func defaultsToTheHomeDirectory(environment: [String: String]) {
		#expect(ClaudeConfig.sessionsDirectory(environment: environment).path == home + "/.claude/sessions")
		#expect(ClaudeConfig.globalFile(environment: environment).path == home + "/.claude.json")
		#expect(ClaudeConfig.directory(environment: environment).path == home + "/.claude")
	}

	@Test func aConfiguredDirectoryHoldsBoth() {
		let environment = ["CLAUDE_CONFIG_DIR": "/opt/claude"]
		#expect(ClaudeConfig.sessionsDirectory(environment: environment).path == "/opt/claude/sessions")
		#expect(ClaudeConfig.globalFile(environment: environment).path == "/opt/claude/.claude.json")
		#expect(ClaudeConfig.directory(environment: environment).path == "/opt/claude")
	}

	/// Claude Code makes a folder called `~` of it, so the home directory would be the wrong place.
	@Test func aTildeIsNotExpanded() {
		let environment = ["CLAUDE_CONFIG_DIR": "~/claude"]
		#expect(ClaudeConfig.sessionsDirectory(environment: environment).path.hasSuffix("/~/claude/sessions"))
		#expect(ClaudeConfig.globalFile(environment: environment).path.hasSuffix("/~/claude/.claude.json"))
	}
}
