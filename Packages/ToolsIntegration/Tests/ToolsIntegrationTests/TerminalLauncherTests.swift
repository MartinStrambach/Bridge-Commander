import Foundation
import ProcessExecution
import Testing
@testable import ToolsIntegration

@Suite("Terminal launcher command building")
struct TerminalLauncherTests {

	// MARK: - Shell Command

	@Test("a plain path becomes a bare cd")
	func plainPath() {
		#expect(TerminalLauncher.shellCommand(at: "/tmp/repo", command: nil) == "cd '/tmp/repo'")
	}

	@Test("a command is chained onto the cd")
	func chainedCommand() {
		#expect(
			TerminalLauncher.shellCommand(at: "/tmp/repo", command: "claude")
				== "cd '/tmp/repo' && claude"
		)
	}

	@Test("an empty command is treated as no command")
	func emptyCommand() {
		#expect(TerminalLauncher.shellCommand(at: "/tmp/repo", command: "") == "cd '/tmp/repo'")
	}

	@Test("spaces in the path stay inside the quotes")
	func pathWithSpaces() {
		#expect(
			TerminalLauncher.shellCommand(at: "/Users/me/My Repos/app", command: nil)
				== "cd '/Users/me/My Repos/app'"
		)
	}

	@Test("an apostrophe in the path is closed, escaped and reopened")
	func pathWithApostrophe() {
		#expect(
			TerminalLauncher.shellCommand(at: "/Users/me/Martin's repo", command: "claude")
				== "cd '/Users/me/Martin'\\''s repo' && claude"
		)
	}

	@Test("shell metacharacters in the path are never interpreted")
	func pathWithShellMetacharacters() {
		#expect(
			TerminalLauncher.shellCommand(at: "/tmp/$HOME `whoami` \"x\"", command: nil)
				== "cd '/tmp/$HOME `whoami` \"x\"'"
		)
	}

	/// A worktree's folder is named after its branch, which on a fork's PR is a stranger's choice.
	@Test("a folder name that is shell code is entered, not run", arguments: ["fix$(echo>PWNED)", "fix`echo>PWNED`", "it's\";echo>PWNED"])
	func folderNameIsNotRun(name: String) async throws {
		let root = FileManager.default.temporaryDirectory.appending(path: "TerminalLauncherTests-\(UUID().uuidString)")
		let folder = root.appending(path: name)
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: root) }

		let result = await ProcessRunner.run(
			executableURL: URL(filePath: "/bin/zsh"),
			arguments: ["-f", "-c", TerminalLauncher.shellCommand(at: folder.path, command: "pwd")],
			currentDirectory: root
		)

		#expect(result.trimmedOutput.hasSuffix("/" + name))
		#expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [name])
	}

	// MARK: - Warp URL

	@Test("a folder name cannot end the path or add a parameter to Warp's URL", arguments: ["fix&command=x", "a+b", "a b#c%20;d"])
	func warpURLHoldsOnlyThePath(name: String) throws {
		let url = try #require(TerminalLauncher.warpURL(at: "/tmp/" + name, action: "new_tab"))
		let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems

		#expect(items == [URLQueryItem(name: "path", value: "/tmp/" + name)])
		#expect(!url.absoluteString.contains("+"))
	}

	// MARK: - AppleScript Literal

	@Test("a plain string is simply quoted")
	func plainLiteral() {
		#expect(TerminalLauncher.appleScriptLiteral("cd '/tmp'") == "\"cd '/tmp'\"")
	}

	@Test("double quotes are escaped so the literal cannot be closed early")
	func literalWithDoubleQuote() {
		#expect(TerminalLauncher.appleScriptLiteral("say \"hi\"") == "\"say \\\"hi\\\"\"")
	}

	@Test("backslashes are escaped before the quotes are")
	func literalWithBackslash() {
		#expect(TerminalLauncher.appleScriptLiteral("a\\b") == "\"a\\\\b\"")
		#expect(TerminalLauncher.appleScriptLiteral("a\\\"b") == "\"a\\\\\\\"b\"")
	}
}
