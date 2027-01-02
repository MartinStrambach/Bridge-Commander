import Foundation

/// The shell commands that start Claude Code, typed into a terminal.
public enum ClaudeCommand {
	/// `claude` on its own, or `claude '<prompt>'` with the prompt single-quoted for the shell.
	///
	/// The command is typed into an interactive shell, so the prompt must survive as one argument:
	/// single quotes stop every expansion, and a quote inside the prompt is closed, escaped and
	/// reopened (`'\''`). Quotes do not hold back a key press, though, and a typed control character
	/// is one: Return submits the line early, Tab completes, Ctrl-C drops the line and leaves the
	/// rest of the prompt to be run as a command. Each run of them becomes a space.
	///
	/// A prompt that starts with a dash, such as a list, gets a space before it: `claude` would
	/// otherwise read it as an option, quoted or not.
	///
	/// With `reportsWakeUps`, Claude also runs `ClaudeWakeUpHook`, which takes the variable it makes
	/// in the shell's environment.
	public static func make(prompt: String = "", reportsWakeUps: Bool = false) -> String {
		let claude = reportsWakeUps ? "claude --settings \"$\(ClaudeWakeUpHook.settingsVariable)\"" : "claude"
		let line = prompt.unicodeScalars
			.split(whereSeparator: isControl)
			.map(String.init)
			.joined(separator: " ")
			.trimmingCharacters(in: .whitespaces)
		guard !line.isEmpty else {
			return claude
		}

		return claude + " '" + (line.hasPrefix("-") ? " " : "") + line.replacingOccurrences(of: "'", with: "'\\''") + "'"
	}

	/// What a reopened tab types to pick a conversation back up, or `nil` when `sessionId` is not
	/// one that can safely be typed (`ClaudeSessionRecord.isWellFormed(_:)`).
	public static func resume(sessionId: String) -> String? {
		ClaudeSessionRecord.isWellFormed(sessionId) ? "claude --resume \(sessionId)" : nil
	}

	private static func isControl(_ scalar: Unicode.Scalar) -> Bool {
		switch scalar.properties.generalCategory {
		case .control,
		     .lineSeparator,
		     .paragraphSeparator:
			true
		default:
			false
		}
	}
}
