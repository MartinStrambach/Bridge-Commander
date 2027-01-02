import Foundation

/// Lines of a file as some commit has it, to be found again in what a branch's diff shows.
public nonisolated struct GitLinePosition: Hashable, Sendable {
	/// The commit whose version of the file the numbers belong to.
	public enum Revision: Hashable, Sendable {
		case commit(String)
		/// The merge base of two commits.
		case mergeBase(String, String)
	}

	/// The side of the branch's diff to find the lines on.
	public enum Side: Hashable, Sendable {
		/// The files on disk.
		case new
		/// The files where the branch left its base.
		case old
	}

	public let path: String
	public let lines: ClosedRange<Int>
	public let revision: Revision
	public let side: Side

	public init(path: String, lines: ClosedRange<Int>, revision: Revision, side: Side) {
		self.path = path
		self.lines = lines
		self.revision = revision
		self.side = side
	}
}

/// Where the lines of a `GitLinePosition` are now.
public nonisolated enum GitLinePlace: Equatable, Sendable {
	/// Unchanged, at these numbers.
	case unchanged(ClosedRange<Int>)
	/// At least one of them was changed or removed since; the number is where that happened.
	case changed(near: Int)
	/// Their commit, or the file in it, is not in this repository, or git could not compare with it.
	case unknown
}

/// How the line numbers of one version of a file translate to another's, from the hunk headers of
/// a diff without context lines.
nonisolated struct GitLineMap {
	private struct Hunk {
		let oldStart: Int
		let oldCount: Int
		let newStart: Int
		let newCount: Int
	}

	private let hunks: [Hunk]

	/// `parts` are the diff's text, as `GitDiffSections` gives it; none for a file without changes.
	init(parts: [String]) {
		hunks = parts.flatMap { $0.splitAtLineFeeds() }.compactMap { line in
			// Every line of content has a prefix, so this is always git's own.
			guard let match = line.prefixMatch(of: /@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/) else {
				return nil
			}

			// A count git leaves out is 1. With a count of 0 the start is the line before.
			let oldCount = match.output.2.map { Int($0) ?? 0 } ?? 1
			let newCount = match.output.4.map { Int($0) ?? 0 } ?? 1
			return Hunk(
				oldStart: (Int(match.output.1) ?? 0) + (oldCount == 0 ? 1 : 0),
				oldCount: oldCount,
				newStart: Int(match.output.3) ?? 0,
				newCount: newCount
			)
		}
	}

	func place(of lines: ClosedRange<Int>) -> GitLinePlace {
		let last = place(of: lines.upperBound)
		guard case let .unchanged(end) = last else {
			return last
		}

		// Nothing was put between them or taken out either, or they would not be as far apart.
		if case let .unchanged(start) = place(of: lines.lowerBound),
		   end.upperBound - start.lowerBound == lines.upperBound - lines.lowerBound,
		   !hunks.contains(where: { $0.oldCount > 0 && lines.contains($0.oldStart) }) {
			return .unchanged(start.lowerBound ... end.upperBound)
		}
		return .changed(near: end.upperBound)
	}

	private func place(of line: Int) -> GitLinePlace {
		var shift = 0
		for hunk in hunks {
			guard line >= hunk.oldStart else {
				break
			}

			if line < hunk.oldStart + hunk.oldCount {
				return .changed(near: hunk.newCount == 0
					? max(hunk.newStart, 1)
					: hunk.newStart + min(line - hunk.oldStart, hunk.newCount - 1))
			}
			shift += hunk.newCount - hunk.oldCount
		}
		return .unchanged(line + shift ... line + shift)
	}
}
