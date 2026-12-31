/// Recognises a running Claude Code.
public enum ClaudeProcess {
	/// Matches the shapes Claude Code is launched in:
	/// - the native install execs a version-named binary with `argv[0] == "claude"`, so the
	///   executable path alone (`.../claude/versions/2.1.245`) is not a reliable marker
	/// - an npm install runs `node .../@anthropic-ai/claude-code/cli.js`, putting the marker one
	///   argument in
	///
	/// The second argument counts only for a JavaScript runtime: an editor or pager opened on
	/// something named after Claude (`vim ~/claude-code/notes.md`) is not it, and would swallow
	/// text pasted for Claude.
	public static func isClaude(arguments: [String]) -> Bool {
		func name(_ argument: String) -> String {
			argument.split(separator: "/").last.map(String.init) ?? argument
		}

		guard let program = arguments.first else {
			return false
		}

		if name(program) == "claude" {
			return true
		}

		guard ["node", "bun"].contains(name(program)), arguments.count > 1 else {
			return false
		}

		return name(arguments[1]) == "claude" || arguments[1].contains("claude-code")
	}
}
