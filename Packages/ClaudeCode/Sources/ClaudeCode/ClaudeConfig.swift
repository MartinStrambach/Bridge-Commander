import Foundation

/// Where Claude Code keeps its files.
///
/// `CLAUDE_CONFIG_DIR` is read from this app's environment: a value exported only from the user's
/// shell profile is not seen here, and the default is assumed. It is taken as it is, `~` included,
/// because Claude Code does not expand one either.
public enum ClaudeConfig {
	/// The records of running interactive processes, one `<pid>.json` each (`ClaudeSessionRecord`).
	public static func sessionsDirectory(
		environment: [String: String] = ProcessInfo.processInfo.environment
	) -> URL {
		directory(environment: environment).appending(component: "sessions")
	}

	/// The config directory itself: `~/.claude`, or the one `CLAUDE_CONFIG_DIR` names.
	public static func directory(
		environment: [String: String] = ProcessInfo.processInfo.environment
	) -> URL {
		configuredDirectory(environment) ?? home.appending(component: ".claude")
	}

	/// The user-scope settings in a config directory, which every session of the user reads.
	public static func userSettingsFile(in directory: URL) -> URL {
		directory.appending(component: "settings.json")
	}

	/// The global config, which holds the user-scope MCP servers: `~/.claude.json`, beside the
	/// default config directory, but inside one that `CLAUDE_CONFIG_DIR` names.
	public static func globalFile(
		environment: [String: String] = ProcessInfo.processInfo.environment
	) -> URL {
		(configuredDirectory(environment) ?? home).appending(component: ".claude.json")
	}

	private static var home: URL {
		FileManager.default.homeDirectoryForCurrentUser
	}

	private static func configuredDirectory(_ environment: [String: String]) -> URL? {
		guard let path = environment["CLAUDE_CONFIG_DIR"], !path.isEmpty else {
			return nil
		}

		// `URL(fileURLWithPath:)` expands a `~` the path starts with, so it is given a full path.
		return URL(fileURLWithPath: path.hasPrefix("/") ? path : FileManager.default.currentDirectoryPath + "/" + path)
	}
}
