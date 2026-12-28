import ClaudeCode
import Foundation
import ProcessExecution

/// Adds the simulator MCP server to Claude Code's user-scope configuration, once.
///
/// The entry is static, and works in every pane because Claude Code expands environment variables
/// in an MCP server's `url` and `headers` when it loads them:
///
/// - `url` is `${BC_SIMULATOR_MCP_URL:-<an address nothing listens on>}`. Panes get the running
///   app's own URL (the debug build's port differs).
/// - The session header carries `${BC_TERMINAL_SESSION_ID}`, the pane's token, without which the
///   server refuses the call. It also tells the server which tab a call came from, so that it opens
///   the pane beside it.
///
/// A `claude` started outside the app has neither: it lists the server as failed to connect, and
/// carries on without it. Registrations made before the token (2026-12-29) fall back to the release
/// app's address instead, where the server refuses them.
public nonisolated enum ClaudeCodeRegistration {
	public static let serverName = SimulatorMCPHandler.serverName

	static var configuration: String {
		let json: JSONValue = [
			"type": "http",
			"url": .string("${\(SimulatorMCPServer.urlEnvironmentVariable):-\(SimulatorMCPServer.unavailableURL)}"),
			"headers": [
				"X-Bridge-Commander-Session": .string("${\(SimulatorMCPServer.sessionEnvironmentVariable):-none}"),
			],
		]
		let encoder = JSONEncoder()
		encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
		return (try? encoder.encode(json)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
	}

	/// Whether the user-scope config already has the server.
	public static func isRegistered() -> Bool {
		guard let data = try? Data(contentsOf: ClaudeConfig.globalFile()) else {
			return false
		}
		return isRegistered(inConfig: data)
	}

	static func isRegistered(inConfig data: Data) -> Bool {
		guard let config = try? JSONDecoder().decode(JSONValue.self, from: data) else {
			return false
		}
		return config["mcpServers"]?[serverName] != nil
	}

	/// Runs `claude mcp add-json --scope user` in an interactive login shell, where `claude` is on
	/// the PATH the user's own terminals have. It must be interactive (`-i`): Claude Code's
	/// installer adds `~/.local/bin` to PATH in `~/.zshrc`, which a non-interactive `zsh -l` skips.
	public static func register() async throws {
		let result = await ProcessRunner.run(
			executableURL: URL(fileURLWithPath: "/bin/zsh"),
			arguments: [
				"-ilc",
				#"claude mcp add-json --scope user "$1" "$2""#,
				"zsh",
				serverName,
				configuration,
			],
			environment: EnvironmentHelper.setupEnvironment()
		)
		guard result.success else {
			let output = (result.errorString + result.outputString).trimmingCharacters(in: .whitespacesAndNewlines)
			throw SimulatorError.commandFailed(output.isEmpty ? "claude mcp add-json failed (exit \(result.exitCode))" : output)
		}
	}
}
