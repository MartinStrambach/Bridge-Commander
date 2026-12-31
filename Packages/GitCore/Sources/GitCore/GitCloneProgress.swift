import Foundation

/// How far a `git clone` has come, as its progress meter says.
public nonisolated struct GitCloneProgress: Equatable, Sendable {
	/// The step under way, in git's words: "Receiving objects", "Resolving deltas", …
	public let phase: String
	/// How much of that step is done, 0 to 1. Each step starts from 0 again.
	public let fraction: Double

	public init(phase: String, fraction: Double) {
		self.phase = phase
		self.fraction = fraction
	}

	/// Reads a line of the meter, such as `Receiving objects:  45% (450/1000), 1.20 MiB | 2.00 MiB/s`.
	/// Nil for any other line. The phase is not matched, since a localized git translates it.
	init?(line: String) {
		guard
			let match = line.firstMatch(of: /^(?:remote: )?(?<phase>[^:]+):\s+(?<percent>\d{1,3})%/),
			let percent = Double(match.output.percent)
		else {
			return nil
		}

		self.init(phase: String(match.output.phase), fraction: min(percent / 100, 1))
	}
}

/// Puts the meter's lines back together from the chunks a pipe delivers, which end anywhere.
nonisolated struct GitCloneProgressReader {
	private var unfinishedLine = Data()

	/// The latest progress `chunk` completes a line of, if any.
	mutating func read(_ chunk: Data) -> GitCloneProgress? {
		unfinishedLine.append(chunk)
		// The meter ends each step with a carriage return and the last one of a phase with a newline.
		var lines = unfinishedLine.split(omittingEmptySubsequences: false) { $0 == UInt8(ascii: "\r") || $0 == UInt8(ascii: "\n") }
		unfinishedLine = Data(lines.removeLast())
		return lines.reversed().lazy
			.compactMap { GitCloneProgress(line: String(decoding: $0, as: UTF8.self)) }
			.first
	}
}
