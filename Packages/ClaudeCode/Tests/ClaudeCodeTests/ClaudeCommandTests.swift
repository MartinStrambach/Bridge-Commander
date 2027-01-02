import Foundation
import Testing

@testable import ClaudeCode

@Suite("Claude command")
struct ClaudeCommandTests {
	@Test("no prompt starts Claude bare")
	func bare() {
		#expect(ClaudeCommand.make() == "claude")
		#expect(ClaudeCommand.make(prompt: "") == "claude")
		#expect(ClaudeCommand.make(prompt: "  \n ") == "claude")
		#expect(ClaudeCommand.make(reportsWakeUps: true) == #"claude --settings "$BC_CLAUDE_SETTINGS""#)
	}

	@Test("the prompt is one single-quoted argument, with quotes inside it escaped")
	func quotesPrompt() {
		#expect(ClaudeCommand.make(prompt: "Fix Martin's $HOME `bug`") == #"claude 'Fix Martin'\''s $HOME `bug`'"#)
		#expect(
			ClaudeCommand.make(prompt: "it's", reportsWakeUps: true)
				== #"claude --settings "$BC_CLAUDE_SETTINGS" 'it'\''s'"#
		)
	}

	@Test("line breaks become spaces so typing the command does not submit it early")
	func flattensNewlines() {
		#expect(ClaudeCommand.make(prompt: "first\nsecond\r\nthird") == "claude 'first second third'")
		#expect(ClaudeCommand.make(prompt: "first\u{2028}second\u{85}third") == "claude 'first second third'")
	}

	@Test("a control character in a title cannot press a key in the shell")
	func dropsControlCharacters() {
		#expect(
			ClaudeCommand.make(prompt: "Fix\tthe\u{3}\u{15} touch x\u{1B}[A \u{7F}crash")
				== "claude 'Fix the  touch x [A  crash'"
		)
	}

	@Test("a prompt starting with a dash is not an option")
	func leadingDash() {
		#expect(ClaudeCommand.make(prompt: "- Fix it\n- Check it") == "claude ' - Fix it - Check it'")
		#expect(ClaudeCommand.make(prompt: "\n --version") == "claude ' --version'")
	}

	@Test("text that is not a control character is kept as it is")
	func keepsOtherText() {
		#expect(ClaudeCommand.make(prompt: "Žluťoučký  kůň 👩‍💻") == "claude 'Žluťoučký  kůň 👩‍💻'")
	}

	@Test("a hostile prompt reaches claude as one argument")
	func survivesARealShell() throws {
		let shell = Process()
		let output = Pipe()
		shell.executableURL = URL(filePath: "/bin/zsh")
		shell.arguments = [
			"-fc",
			"claude() { print -rn -- \"$#|$1\" }; " + ClaudeCommand.make(prompt: #"it's $(id) `id` "x" & \ !"#),
		]
		shell.standardOutput = output
		try shell.run()
		let read = output.fileHandleForReading.readDataToEndOfFile()
		shell.waitUntilExit()

		#expect(String(decoding: read, as: UTF8.self) == #"1|it's $(id) `id` "x" & \ !"#)
	}

	@Test("only a UUID is typed as a conversation to resume")
	func resumesOnlyAUUID() {
		let sessionId = "948fa96a-ed30-4a60-ad45-46cd868d3433"
		#expect(ClaudeCommand.resume(sessionId: sessionId) == "claude --resume \(sessionId)")
		#expect(ClaudeCommand.resume(sessionId: "x; rm -rf ~") == nil)
	}
}
