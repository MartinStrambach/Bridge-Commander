import Foundation

/// Has Claude Code say whether it has a wake-up scheduled: a prompt it gives itself later
/// (`CronCreate`, `ScheduleWakeup`, `/loop`). It reports itself done in the meantime, so only the
/// input of its `Stop` hook tells a finished Claude from one that will carry on.
///
/// The hook is added for one Claude with `--settings`, beside the user's own. It keeps an empty
/// file for as long as a wake-up is pending.
public enum ClaudeWakeUpHook {
	/// Holds the settings with the hook. In the environment rather than in the command, since a
	/// command typed into a terminal has to stay short (`ClaudeCommand.make(prompt:)`'s callers).
	static let settingsVariable = "BC_CLAUDE_SETTINGS"

	/// The variable for the shell a command made with `reportsWakeUps` is typed into, as
	/// `NAME=value`. `marker` is the file that is there while a wake-up is pending.
	public static func environment(marker: URL) -> String {
		let file = "'" + marker.path(percentEncoded: false).replacingOccurrences(of: "'", with: "'\\''") + "'"
		// An opening brace: the list has an entry. Text in the input that looks the same has its
		// quotes escaped, so it does not match.
		let command = #"if grep -q '"session_crons":\[{'; then : > \#(file); else rm -f \#(file); fi"#
		let settings = Settings(hooks: ["Stop": [.init(hooks: [.init(type: "command", command: command)])]])
		let encoder = JSONEncoder()
		encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
		// Strings alone always encode.
		let json = (try? encoder.encode(settings)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
		return "\(settingsVariable)=\(json)"
	}

	private struct Settings: Encodable {
		struct Matcher: Encodable {
			var hooks: [Hook]
		}

		struct Hook: Encodable {
			var type: String
			var command: String
		}

		var hooks: [String: [Matcher]]
	}
}
