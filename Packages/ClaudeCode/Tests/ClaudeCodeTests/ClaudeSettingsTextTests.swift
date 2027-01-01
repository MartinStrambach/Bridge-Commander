import Foundation
import Testing

@testable import ClaudeCode

struct ClaudeSettingsTextTests {
	private func settings(_ text: String) throws -> ClaudeSettingsText {
		try ClaudeSettingsText(data: Data(text.utf8))
	}

	private func text(_ settings: ClaudeSettingsText) -> String {
		String(decoding: settings.data, as: UTF8.self)
	}

	/// Odd spacing, escapes, a nested `statusLine` and a brace in a string, all of which must stay.
	private static let existing = #"""
	{
	   "env": {"statusLine": "no", "X": "}\" ,{"},
	  "statusLine" : { "padding": 2, "type": "command",
	      "command": "jq -r '\"a\\(.b)\" \u2026'", "refreshInterval":5 } ,
		"model":"opus", "list": [1, {"a": [ ]}, null , -1.5e3]
	}
	"""#

	@Test func readsTheCommand() throws {
		#expect(try settings(Self.existing).statusLineCommand() == #"jq -r '"a\(.b)" …'"#)
		#expect(try settings("{}").statusLineCommand() == nil)
	}

	private static let wrapper = #"/bin/sh -c 'run "$0"' "é/x""#

	@Test func wrapsOnlyTheCommand() throws {
		let original = try settings(Self.existing)
		let wrapped = try original.wrappingStatusLineCommand(in: Self.wrapper)
		#expect(
			text(wrapped) == Self.existing.replacingOccurrences(
				of: #""jq -r '\"a\\(.b)\" \u2026'""#,
				with: #""/bin/sh -c 'run \"$0\"' \"é/x\" 'jq -r '\\''\"a\\(.b)\" \u2026'\\'''""#
			)
		)
		#expect(try wrapped.unwrappingStatusLineCommand(from: Self.wrapper) == original)
	}

	/// As written in the file, so each has to come back with the same escapes.
	@Test(arguments: [
		"", "'", "''", "'a'", "a'b'c", #"\\'"#, #"'\\''"#, #"\u0027x\u0027"#, #"\ud83d\ude00 😀 é \u00e9"#,
		#"$(x) `y` \"z\" & \n\t\/ / \\"#, #" trailing \\\\"#,
	])
	func theCommandComesBackAsItWasWritten(literal: String) throws {
		let original = try settings(#"{"statusLine":{"type":"command","command":""# + literal + #"","padding":1}}"#)
		let wrapped = try original.wrappingStatusLineCommand(in: Self.wrapper)
		let command = try #require(try original.statusLineCommand())
		#expect(
			try wrapped.statusLineCommand()
				== Self.wrapper + " '" + command.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
		)
		#expect(try wrapped.unwrappingStatusLineCommand(from: Self.wrapper) == original)
	}

	@Test(arguments: [
		"{\n  \"a\": 1,\n  \"b\": {\n    \"c\": 2\n  }\n}",
		"{\n\t\"a\": 1\n}\n",
		"{\"a\":1}",
		"{ \"a\": 1 }",
		"{}",
		"{\n}\n",
		"{\r\n  \"a\": true\r\n}",
		"\u{FEFF}{\"a\":1}",
	])
	func addingAndRemovingLeavesTheTextAsItWas(original: String) throws {
		let changed = try settings(original).wrappingStatusLineCommand(in: "x")
		#expect(try changed.statusLineCommand() == "x")
		let restored = try #require(try changed.unwrappingStatusLineCommand(from: "x"))
		#expect(text(restored) == original)
	}

	@Test func anAddedStatusLineIsIndentedLikeTheRest() throws {
		let changed = try settings("{\n  \"a\": 1\n}\n").wrappingStatusLineCommand(in: "x")
		#expect(
			text(changed) == """
			{
			  "a": 1,
			  "statusLine": {
			    "type": "command",
			    "command": "x"
			  }
			}

			"""
		)
	}

	/// What was changed in the meantime, in the quoted command or beside it, is there to stay.
	@Test func unwrappingKeepsChanges() throws {
		let edited = try settings(#"{"statusLine":{"type":"command","command":"x 'new '\\''one'\\'''","padding":1},"b":2}"#)
		let unwrapped = try #require(try edited.unwrappingStatusLineCommand(from: "x"))
		#expect(text(unwrapped) == #"{"statusLine":{"type":"command","command":"new 'one'","padding":1},"b":2}"#)
	}

	@Test(arguments: [
		"y", "x ", "x a", "x 'a", "x 'a' ", "x 'a' | cat", "x 'a' 'b'", "x 'a''b'", "x 'a'b'", "x  'a'", "x \"a\"", "xx 'a'", "x '", #"x 'a'\''"#,
	])
	func refusesToGuessAtWhatWasWrapped(command: String) throws {
		let data = try JSONSerialization.data(withJSONObject: ["statusLine": ["type": "command", "command": command]])
		#expect(try ClaudeSettingsText(data: data).unwrappingStatusLineCommand(from: "x") == nil)
	}

	@Test func removesAStatusLineThatIsNoLongerLast() throws {
		let status = #""statusLine":{"type":"command","command":"x"}"#
		for (before, after) in [
			("{\(status), \"b\":1}", #"{"b":1}"#),
			("{\"a\":1, \(status), \"b\":1}", #"{"a":1, "b":1}"#),
		] {
			let unwrapped = try #require(try settings(before).unwrappingStatusLineCommand(from: "x"))
			#expect(text(unwrapped) == after)
		}
	}

	@Test(arguments: ["", "[]", "{\"a\":1,}", "{\"a\":[1, ]}", "// note\n{}", "{\"a\":1", "nonsense"])
	func refusesWhatIsNotAJSONObject(text: String) {
		#expect(throws: ClaudeSettingsError.notJSON) { try settings(text) }
	}

	@Test func refusesUTF16() throws {
		let data = try #require("{}".data(using: .utf16))
		#expect(throws: ClaudeSettingsError.notJSON) { try ClaudeSettingsText(data: data) }
	}

	@Test(arguments: [
		#"{"statusLine": null}"#,
		#"{"statusLine": "x"}"#,
		#"{"statusLine": {"type": "other", "command": "x"}}"#,
		#"{"statusLine": {"type": "command"}}"#,
	])
	func refusesAnUnknownStatusLine(text: String) throws {
		let settings = try settings(text)
		#expect(throws: ClaudeSettingsError.unknownStatusLine) { try settings.wrappingStatusLineCommand(in: "x") }
	}
}
