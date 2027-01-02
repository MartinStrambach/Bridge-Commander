import AppSettings
import ClaudeCode
import Foundation

extension PullRequestPrompts {
	/// Whether the prompt can be longer than what a terminal is sure to take. It is typed into one,
	/// and a line typed before the shell's line editor is up goes through the tty's own editing,
	/// which keeps 1024 bytes of it. Measured with links as long as a deeply nested project's.
	func canBeTooLong(for kinds: [Kind]) -> Bool {
		// An automatic fix's command has an option more.
		let isAutomatic = !kinds.allSatisfy(Kind.manual.contains)
		return isTooLong(prompt(for: kinds, value: longValue), reportsWakeUps: isAutomatic)
	}
}

extension PullRequestCommand {
	/// See `PullRequestPrompts.canBeTooLong(for:)`.
	var canBeTooLong: Bool {
		isTooLong(prompt(value: longValue))
	}
}

private func isTooLong(_ prompt: String, reportsWakeUps: Bool = false) -> Bool {
	ClaudeCommand.make(prompt: prompt, reportsWakeUps: reportsWakeUps).utf8.count >= 1024
}

/// What a placeholder stands for when it is long.
private func longValue(for placeholder: PullRequestPrompts.Placeholder) -> String {
	let project = "https://gitlab.example.com/" + String(repeating: "group/", count: 12) + "application/-/"
	return switch placeholder {
	case .url: project + "merge_requests/12345"
	case .pipeline: project + "pipelines/1234567890"
	case .commit: String(repeating: "0", count: 40)
	case .request: "merge request"
	case .tool: "glab"
	}
}
