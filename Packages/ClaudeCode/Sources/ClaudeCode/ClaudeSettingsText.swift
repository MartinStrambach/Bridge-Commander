import Foundation

public enum ClaudeSettingsError: LocalizedError, Equatable, Sendable {
	case notJSON
	case unknownStatusLine
	case editChangedMore

	public var errorDescription: String? {
		switch self {
		case .notJSON:
			"Claude Code's settings.json is not valid JSON, so it was left as it is. Fix the file and try again."
		case .unknownStatusLine:
			"The statusLine in Claude Code's settings.json is not one that runs a command, so it was left as it is."
		case .editChangedMore:
			"Changing the statusLine would have changed something else in Claude Code's settings.json too, so the file was left as it is."
		}
	}
}

/// The text of a Claude Code `settings.json`, with edits to its `statusLine` that leave every other
/// byte alone.
///
/// The file is the user's own, often kept by hand or in a dotfiles repository, so it is edited as
/// text. Decoding and encoding it again would reorder its keys and change its spacing.
public struct ClaudeSettingsText: Equatable, Sendable {
	/// What a missing file counts as.
	public static let empty = Self(bytes: Array("{\n}\n".utf8), root: JSONObjectText(open: 0, members: []))

	private let bytes: [UInt8]
	private let root: JSONObjectText

	public var data: Data {
		Data(bytes)
	}

	/// - Throws: `ClaudeSettingsError.notJSON` unless the text is one JSON object in UTF-8.
	public init(data: Data) throws {
		// JSONSerialization also takes UTF-16, which the scanner below would misread.
		guard
			!data.contains(0),
			String(data: data, encoding: .utf8) != nil,
			(try? JSONSerialization.jsonObject(with: data)) is [String: Any]
		else {
			throw ClaudeSettingsError.notJSON
		}

		let bytes = Array(data)
		guard
			!JSONObjectText.hasTrailingComma(in: bytes),
			let start = bytes.firstIndex(of: UInt8(ascii: "{")),
			let root = JSONObjectText(in: bytes, at: start)
		else {
			throw ClaudeSettingsError.notJSON
		}

		self.init(bytes: bytes, root: root)
	}

	private init(bytes: [UInt8], root: JSONObjectText) {
		self.bytes = bytes
		self.root = root
	}

	/// The `statusLine` value as written, or `nil` when there is none.
	public var statusLine: String? {
		root.lastMember(named: "statusLine").map { String(decoding: bytes[$0.value], as: UTF8.self) }
	}

	/// The command the status line runs, or `nil` when there is no status line.
	/// - Throws: `ClaudeSettingsError.unknownStatusLine` for one that is not of the command kind.
	public func statusLineCommand() throws -> String? {
		guard let literal = try statusLineCommandLiteral() else {
			return nil
		}

		return Self.string(fromLiteral: bytes[literal])
	}

	/// Makes the status line run `wrapper`, with the command it runs now as one single-quoted argument
	/// after it. Without a status line, one that runs `wrapper` alone is added at the end.
	///
	/// The command is quoted as it is written in the file, escapes and all, so that unwrapping gives
	/// back the same bytes.
	public func wrappingStatusLineCommand(in wrapper: String) throws -> Self {
		let wrapperText = Self.literal(for: wrapper).dropFirst().dropLast()
		if let range = try statusLineCommandLiteral() {
			let literal = Array("\"".utf8) + wrapperText + Array(" '".utf8)
				+ Self.characters(ofLiteral: bytes[range]).flatMap(\.quoted)
				+ Array("'\"".utf8)
			return try replacing(range, with: literal)
		}

		let literal = Array("\"".utf8) + wrapperText + Array("\"".utf8)
		// The new member is spaced like the first one, on lines of its own or all on one.
		let spacing = root.members.first.map { Array(bytes[(root.open + 1) ..< $0.start]) } ?? Array("\n  ".utf8)
		let member: [UInt8]
		if let lineBreak = spacing.lastIndex(of: UInt8(ascii: "\n")) {
			let inner = spacing + spacing[(lineBreak + 1)...]
			member = spacing + Array("\"statusLine\": {".utf8)
				+ inner + Array("\"type\": \"command\",".utf8)
				+ inner + Array("\"command\": ".utf8) + literal
				+ spacing + Array("}".utf8)
		}
		else {
			member = spacing + Array("\"statusLine\": {\"type\": \"command\", \"command\": ".utf8) + literal + Array("}".utf8)
		}

		if let last = root.members.last {
			return try replacing(last.value.upperBound ..< last.value.upperBound, with: Array(",".utf8) + member)
		}
		return try replacing((root.open + 1) ..< (root.open + 1), with: member)
	}

	/// Undoes `wrappingStatusLineCommand(in:)`, from what is in the file now: a change made to the
	/// quoted command stays. A status line that runs `wrapper` alone is taken out.
	///
	/// - Returns: `nil` when the command is anything but `wrapper` and, at most, one single-quoted
	///   argument, so that nothing is ever put back by guesswork.
	public func unwrappingStatusLineCommand(from wrapper: String) throws -> Self? {
		guard let range = try statusLineCommandLiteral() else {
			return nil
		}

		var rest = Self.characters(ofLiteral: bytes[range])[...]
		guard Self.removePrefix(Array(wrapper.utf8), from: &rest) else {
			return nil
		}

		if rest.isEmpty {
			return try removingStatusLine()
		}

		guard Self.removePrefix(Array(" '".utf8), from: &rest) else {
			return nil
		}

		var command: [UInt8] = []
		while let character = rest.popFirst() {
			guard character.isQuote else {
				command += character.raw
				continue
			}

			// The closing quote.
			if rest.isEmpty {
				return try replacing(range, with: Array("\"".utf8) + command + Array("\"".utf8))
			}

			// One quote of the command is written as: close, escaped quote, open.
			guard Self.removePrefix(Array(#"\'"#.utf8), from: &rest), rest.popFirst()?.isQuote == true else {
				return nil
			}
			command += character.raw
		}
		return nil
	}

	private func removingStatusLine() throws -> Self {
		guard let index = root.members.lastIndex(where: { $0.key == "statusLine" }) else {
			return self
		}

		let member = root.members[index]
		let range = if index > 0 {
			root.members[index - 1].value.upperBound ..< member.value.upperBound
		}
		else if root.members.count > 1 {
			member.start ..< root.members[1].start
		}
		else {
			(root.open + 1) ..< member.value.upperBound
		}
		return try replacing(range, with: [])
	}

	private func statusLineCommandLiteral() throws -> Range<Int>? {
		guard let member = root.lastMember(named: "statusLine") else {
			return nil
		}

		guard
			let object = JSONObjectText(in: bytes, at: member.value.lowerBound),
			let type = object.lastMember(named: "type"),
			Self.string(fromLiteral: bytes[type.value]) == "command",
			let command = object.lastMember(named: "command"),
			Self.string(fromLiteral: bytes[command.value]) != nil
		else {
			throw ClaudeSettingsError.unknownStatusLine
		}

		return command.value
	}

	/// The result is read again and compared, so a mistake here can never reach the user's file.
	private func replacing(_ range: Range<Int>, with replacement: [UInt8]) throws -> Self {
		var edited = bytes
		edited.replaceSubrange(range, with: replacement)
		guard
			let result = try? Self(data: Data(edited)),
			result.withoutStatusLine == withoutStatusLine
		else {
			throw ClaudeSettingsError.editChangedMore
		}

		return result
	}

	private var withoutStatusLine: NSDictionary? {
		guard var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
			return nil
		}

		object["statusLine"] = nil
		return object as NSDictionary
	}

	private static func literal(for string: String) -> [UInt8] {
		let encoder = JSONEncoder()
		encoder.outputFormatting = .withoutEscapingSlashes
		// A string always encodes.
		return (try? encoder.encode(string)).map(Array.init) ?? Array("\"\"".utf8)
	}

	/// A character, or a byte of one, of a string in JSON.
	private struct Character {
		/// As written, perhaps as an escape.
		let raw: [UInt8]
		/// What it stands for, in UTF-8.
		let value: [UInt8]

		var isQuote: Bool {
			value == [UInt8(ascii: "'")]
		}

		/// As it is written inside single quotes in a shell command.
		var quoted: [UInt8] {
			isQuote ? raw + Array(#"\\"#.utf8) + raw + raw : raw
		}
	}

	/// - Parameter literal: With its quotes, and already known to be a valid string.
	private static func characters(ofLiteral literal: ArraySlice<UInt8>) -> [Character] {
		var characters: [Character] = []
		var rest = literal.dropFirst().dropLast()
		while let first = rest.first {
			var length = 1
			if first == UInt8(ascii: "\\") {
				length = rest.dropFirst().first == UInt8(ascii: "u") ? 6 : 2
				// Half of a surrogate pair stands for nothing without the other.
				if length == 6, "dD".utf8.contains(rest[rest.startIndex + 2]), "89abAB".utf8.contains(rest[rest.startIndex + 3]) {
					length = 12
				}
			}
			let raw = Array(rest.prefix(length))
			let quote = [UInt8(ascii: "\"")]
			let value = length == 1 ? raw : string(fromLiteral: (quote + raw + quote)[...]).map { Array($0.utf8) } ?? []
			characters.append(Character(raw: raw, value: value))
			rest = rest.dropFirst(length)
		}
		return characters
	}

	private static func removePrefix(_ prefix: [UInt8], from characters: inout ArraySlice<Character>) -> Bool {
		var remaining = prefix[...]
		while !remaining.isEmpty {
			guard let value = characters.popFirst()?.value, !value.isEmpty, remaining.starts(with: value) else {
				return false
			}

			remaining = remaining.dropFirst(value.count)
		}
		return true
	}

	fileprivate static func string(fromLiteral literal: ArraySlice<UInt8>) -> String? {
		try? JSONDecoder().decode(String.self, from: Data(literal))
	}
}

/// Where the members of one JSON object lie in text already known to be valid JSON.
private struct JSONObjectText: Equatable {
	struct Member: Equatable {
		let key: String
		/// Where the key's opening quote is.
		let start: Int
		let value: Range<Int>
	}

	/// Where the opening brace is.
	let open: Int
	let members: [Member]

	init(open: Int, members: [Member]) {
		self.open = open
		self.members = members
	}

	init?(in bytes: [UInt8], at open: Int) {
		guard bytes.indices.contains(open), bytes[open] == UInt8(ascii: "{") else {
			return nil
		}

		var members: [Member] = []
		var index = Self.skipSpace(in: bytes, from: open + 1)
		while index < bytes.count, bytes[index] == UInt8(ascii: "\"") {
			let keyEnd = Self.endOfString(in: bytes, from: index)
			guard let key = ClaudeSettingsText.string(fromLiteral: bytes[index ..< keyEnd]) else {
				return nil
			}

			let colon = Self.skipSpace(in: bytes, from: keyEnd)
			let valueStart = Self.skipSpace(in: bytes, from: colon + 1)
			let valueEnd = Self.endOfValue(in: bytes, from: valueStart)
			guard valueStart < valueEnd else {
				return nil
			}

			members.append(Member(key: key, start: index, value: valueStart ..< valueEnd))
			index = Self.skipSpace(in: bytes, from: valueEnd)
			if index < bytes.count, bytes[index] == UInt8(ascii: ",") {
				index = Self.skipSpace(in: bytes, from: index + 1)
			}
		}
		self.init(open: open, members: members)
	}

	/// The last one, since that is the one a parser keeps when a key is there twice.
	func lastMember(named key: String) -> Member? {
		members.last { $0.key == key }
	}

	/// Foundation's parsers let a comma before a closing bracket pass, which JSON does not allow.
	static func hasTrailingComma(in bytes: [UInt8]) -> Bool {
		var index = 0
		while index < bytes.count {
			switch bytes[index] {
			case UInt8(ascii: "\""):
				index = endOfString(in: bytes, from: index)
			case UInt8(ascii: ","):
				index = skipSpace(in: bytes, from: index + 1)
				if index < bytes.count, [UInt8(ascii: "}"), UInt8(ascii: "]")].contains(bytes[index]) {
					return true
				}
			default:
				index += 1
			}
		}
		return false
	}

	private static func skipSpace(in bytes: [UInt8], from start: Int) -> Int {
		var index = start
		while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) {
			index += 1
		}
		return index
	}

	/// - Parameter start: Where the opening quote is.
	private static func endOfString(in bytes: [UInt8], from start: Int) -> Int {
		var index = start + 1
		while index < bytes.count, bytes[index] != UInt8(ascii: "\"") {
			index += bytes[index] == UInt8(ascii: "\\") ? 2 : 1
		}
		return min(index + 1, bytes.count)
	}

	private static func endOfValue(in bytes: [UInt8], from start: Int) -> Int {
		var index = start
		var depth = 0
		while index < bytes.count {
			switch bytes[index] {
			case UInt8(ascii: "\""):
				index = endOfString(in: bytes, from: index)
				if depth == 0 {
					return index
				}
			case UInt8(ascii: "{"), UInt8(ascii: "["):
				depth += 1
				index += 1
			case UInt8(ascii: "}"), UInt8(ascii: "]"):
				// The end of the object around a number, `true`, `false` or `null`.
				if depth == 0 {
					return index
				}
				depth -= 1
				index += 1
				if depth == 0 {
					return index
				}
			case UInt8(ascii: ","), 0x20, 0x09, 0x0A, 0x0D:
				if depth == 0 {
					return index
				}
				index += 1
			default:
				index += 1
			}
		}
		return index
	}
}
