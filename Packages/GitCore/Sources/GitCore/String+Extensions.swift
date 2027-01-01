import Foundation

public nonisolated extension String {
	/// Returns true if the string contains "Already up to date" or "Already up-to-date"
	var isAlreadyUpToDate: Bool {
		contains("Already up to date") || contains("Already up-to-date")
	}

	/// Whether the text ends in a line feed. `hasSuffix("\n")` is false after "\r\n", which is one
	/// `Character`.
	internal var endsWithLineFeed: Bool {
		utf8.last == UInt8(ascii: "\n")
	}

	/// The text split at every line feed, each line keeping the carriage return of a Windows line
	/// ending. `split(separator: "\n")` does not split such text at all: "\r\n" is one `Character`.
	internal func splitAtLineFeeds() -> [String] {
		utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
			.map { String(Substring($0)) }
	}
}
