import ClaudeCode
import Darwin
import Foundation

/// Finds the Claude Code running in a pane, and the conversation it is in.
enum ClaudeSession {
	/// The conversation Claude Code is in, if it holds the foreground of the terminal behind
	/// `ptyDescriptor`.
	///
	/// Every process of the foreground group is considered, not only its leader: a wrapper script
	/// that runs `claude` as its child leads the group itself. Only a process that is Claude by its
	/// arguments is looked up, so a record left behind by a crashed Claude cannot be attributed to
	/// whatever later reused its pid.
	static func id(
		inForegroundOf ptyDescriptor: Int32,
		sessionsDirectory: URL = ClaudeConfig.sessionsDirectory()
	) -> String? {
		for pid in processes(inForegroundOf: ptyDescriptor) {
			if
				let data = try? Data(contentsOf: sessionsDirectory.appending(component: "\(pid).json")),
				let id = ClaudeSessionRecord.sessionId(from: data, processId: pid)
			{
				return id
			}
		}
		return nil
	}

	/// Whether Claude Code holds the foreground of the terminal behind `ptyDescriptor`, told by its
	/// arguments alone: unlike `id(inForegroundOf:sessionsDirectory:)` this needs no record of it.
	static func isRunning(inForegroundOf ptyDescriptor: Int32) -> Bool {
		processes(inForegroundOf: ptyDescriptor).contains { _ in true }
	}

	/// The foreground processes that are Claude Code. Lazy, so a caller that needs one stops there.
	private static func processes(inForegroundOf ptyDescriptor: Int32) -> some Sequence<pid_t> {
		let group = ptyDescriptor >= 0 ? tcgetpgrp(ptyDescriptor) : -1
		return PtyForegroundProcess.processes(inGroup: group).lazy.filter { pid in
			PtyForegroundProcess.arguments(ofProcess: pid).map(ClaudeProcess.isClaude) ?? false
		}
	}
}
