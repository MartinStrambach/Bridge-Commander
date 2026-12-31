import Testing

@testable import ClaudeCode

struct ClaudeProcessTests {
	@Test func nativeInstallIsClaude() {
		// The native install execs a version-named binary, so argv[0] is the only marker.
		#expect(ClaudeProcess.isClaude(arguments: ["claude"]))
		#expect(ClaudeProcess.isClaude(arguments: ["/Users/me/.local/bin/claude", "--continue"]))
	}

	@Test func npmInstallIsClaude() {
		#expect(ClaudeProcess.isClaude(arguments: [
			"node",
			"/usr/local/lib/node_modules/@anthropic-ai/claude-code/cli.js",
		]))
		#expect(ClaudeProcess.isClaude(arguments: ["/opt/homebrew/bin/node", "/opt/homebrew/bin/claude"]))
	}

	@Test func shellIsNotClaude() {
		#expect(!ClaudeProcess.isClaude(arguments: ["/bin/zsh", "-l"]))
		#expect(!ClaudeProcess.isClaude(arguments: []))
	}

	@Test func mentioningClaudeIsNotClaude() {
		// Editing a Claude config file must not read as a running session.
		#expect(!ClaudeProcess.isClaude(arguments: ["vim", "/Users/me/.claude/settings.json"]))
		#expect(!ClaudeProcess.isClaude(arguments: ["vim", "/Users/me/claude-code/notes.md"]))
		#expect(!ClaudeProcess.isClaude(arguments: ["less", "claude"]))
		#expect(!ClaudeProcess.isClaude(arguments: ["git", "commit", "claude"]))
	}
}
