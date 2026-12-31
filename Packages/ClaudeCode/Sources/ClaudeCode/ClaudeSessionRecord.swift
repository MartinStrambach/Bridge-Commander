import Foundation

/// Claude Code's record of a running interactive process.
///
/// It keeps one at `<config dir>/sessions/<pid>.json` (`ClaudeConfig.sessionsDirectory`), holding
/// the `sessionId` of the conversation the process is in (the name of its transcript under
/// `projects/`, and what `claude --resume` takes), and removes it when the process exits. The file
/// is Claude Code's own, not a documented interface, so anything unexpected in it reads as "no
/// session" rather than failing.
public enum ClaudeSessionRecord {
	/// The session id in a record, provided the record is the one for `pid` and the id is one
	/// `ClaudeCommand.resume(sessionId:)` can safely type.
	public static func sessionId(from data: Data, processId pid: Int32) -> String? {
		struct Record: Decodable {
			let pid: Int32
			let sessionId: String
		}

		guard
			let record = try? JSONDecoder().decode(Record.self, from: data),
			record.pid == pid,
			isWellFormed(record.sessionId)
		else {
			return nil
		}

		return record.sessionId
	}

	/// Session ids are UUIDs. Anything else is refused rather than quoted: the id is typed into a
	/// shell, and it comes from a file this app does not own.
	static func isWellFormed(_ sessionId: String) -> Bool {
		UUID(uuidString: sessionId) != nil
	}
}
