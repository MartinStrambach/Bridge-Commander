import Foundation

/// The files of one `git diff` output, each with its own part of it.
///
/// A pathspec that names a file also matches everything below a folder of that name, so where one
/// replaced the other (a submodule turned into plain files, a file into a folder) git answers with
/// more files than were asked for. Parsed as one diff, their hunks would pass for the one file's.
///
/// Expects `core.quotePath=false` and the prefixes `a/` and `b/`.
nonisolated struct GitDiffSections {
	private static let headerStart = Data("diff --git ".utf8)

	/// By header line. A file that changed its type (to a symbolic link, say) has two parts under
	/// one header, the old file deleted and the new one added. They are kept apart, because the
	/// `---` and `+++` lines of the second would pass for changed lines of the first.
	private var sections: [Data: [String]] = [:]

	/// Works on bytes: in a `String`, a carriage return and the line feed after it are one character.
	init(_ output: Data) {
		// Every line of a file's content has a prefix, so a header is always git's own.
		let headers = output
			.split(separator: UInt8(ascii: "\n"))
			.filter { $0.starts(with: Self.headerStart) }
		for (index, header) in headers.enumerated() {
			let end = index + 1 < headers.count ? headers[index + 1].startIndex : output.endIndex
			// Lossy, so that a file in another encoding still shows its diff.
			sections[Data(header), default: []].append(String(decoding: output[header.endIndex ..< end], as: UTF8.self))
		}
	}

	func parts(from oldPath: String, to newPath: String) -> [String]? {
		sections[Data("diff --git \(Self.quoted("a/" + oldPath)) \(Self.quoted("b/" + newPath))".utf8)]
	}

	/// The name as git prints it: in quotes, with escapes, when it holds a character that needs them.
	static func quoted(_ name: String) -> String {
		var needsQuotes = false
		var escaped = ""
		for scalar in name.unicodeScalars {
			let escape: String? = switch scalar {
			case "\"": "\\\""
			case "\\": "\\\\"
			case "\u{07}": "\\a"
			case "\u{08}": "\\b"
			case "\t": "\\t"
			case "\n": "\\n"
			case "\u{0B}": "\\v"
			case "\u{0C}": "\\f"
			case "\r": "\\r"
			case "\u{00}" ..< " ",
			     "\u{7F}":
				"\\" + String(format: "%03o", scalar.value)
			default: nil
			}
			needsQuotes = needsQuotes || escape != nil
			escaped += escape ?? String(scalar)
		}
		return needsQuotes ? "\"\(escaped)\"" : name
	}
}
