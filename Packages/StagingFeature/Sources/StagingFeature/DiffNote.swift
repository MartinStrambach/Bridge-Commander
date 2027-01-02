import AppUI
import ComposableArchitecture
import Foundation

/// A note the user wrote about lines of a diff, to send to the worktree's Claude.
struct DiffNote: Identifiable, Equatable, Sendable {
	let id: UUID
	var location: Location
	let text: String

	/// The note as one line of text:
	/// `- Sources/App.swift:12-15, at "let user = session.user": handle the nil case here`.
	///
	/// Line breaks and other control characters become spaces. A file name may hold them too, and
	/// this is pasted into a terminal.
	var message: String {
		let quote = location.quote.map { ", at \"\($0)\"" } ?? ""
		return "- \(location.description)\(quote): \(text)".onOneLine
	}
}

extension String {
	/// With a space for every line break and other control character, each of which would be a key
	/// press in a terminal.
	var onOneLine: String {
		let scalars = unicodeScalars.map { scalar -> Unicode.Scalar in
			switch scalar.properties.generalCategory {
			case .control,
			     .lineSeparator,
			     .paragraphSeparator:
				" "
			default:
				scalar
			}
		}
		return String(String.UnicodeScalarView(scalars))
	}
}

extension DiffNote {
	/// The file and lines a note is about.
	struct Location: Equatable, Sendable {
		let path: String
		/// The selected lines in the diff the numbers were read from.
		let lineIds: Set<AppUI.DiffLine.ID>
		/// Line numbers in the file as the diff leaves it, or as it was before when only removed
		/// lines are selected.
		let lines: [ClosedRange<Int>]
		let isRemovedLinesOnly: Bool
		/// Whether the numbers are those of the staged version, which the file on disk may have
		/// moved on from.
		let isStaged: Bool
		/// The first selected line that says something, shortened, so the place can be found when the
		/// numbers are out of date. `nil` when the lines hold only blanks and brackets.
		let quote: String?

		private static let maxQuoteLength = 60

		/// `nil` when none of `selectedLineIds` is in the diff.
		init?(diff: AppUI.FileDiff, selectedLineIds: Set<AppUI.DiffLine.ID>, isStaged: Bool) {
			guard !selectedLineIds.isEmpty else {
				return nil
			}

			let selected = diff.hunks.flatMap(\.lines).filter { selectedLineIds.contains($0.id) }
			let newNumbers = selected.compactMap(\.newLineNumber)
			let numbers = newNumbers.isEmpty ? selected.compactMap(\.oldLineNumber) : newNumbers
			guard !numbers.isEmpty else {
				return nil
			}

			self.path = diff.fileChange.path
			self.lineIds = Set(selected.map(\.id))
			self.lines = Self.ranges(of: numbers)
			self.isRemovedLinesOnly = newNumbers.isEmpty
			self.isStaged = isStaged
			// A removed line among kept ones is not in the file, so quoting it would mislead.
			self.quote = selected
				.filter { newNumbers.isEmpty || $0.newLineNumber != nil }
				.first { $0.content.contains { $0.isLetter || $0.isNumber } }
				.map { Self.shortened($0.content) }
		}

		var isOneLine: Bool {
			lines.count == 1 && lines[0].count == 1
		}

		/// `12-15,40`
		var lineDescription: String {
			lines
				.map { $0.count == 1 ? "\($0.lowerBound)" : "\($0.lowerBound)-\($0.upperBound)" }
				.joined(separator: ",")
		}

		/// `Sources/App.swift:12-15 (staged)`
		var description: String {
			var remarks: [String] = []
			if isStaged {
				remarks.append("staged")
			}
			if isRemovedLinesOnly {
				remarks.append("removed, numbered as before the change")
			}
			let suffix = remarks.isEmpty ? "" : " (\(remarks.joined(separator: "; ")))"
			return "\(path):\(lineDescription)\(suffix)"
		}

		/// Without invisible characters (zero-width, text direction), which would make the quote read
		/// differently from what is sent.
		private static func shortened(_ code: String) -> String {
			let visible = code.unicodeScalars.filter { $0.properties.generalCategory != .format }
			let code = String(String.UnicodeScalarView(visible)).trimmingCharacters(in: .whitespacesAndNewlines)
			return code.count > maxQuoteLength ? code.prefix(maxQuoteLength) + "…" : code
		}

		private static func ranges(of numbers: [Int]) -> [ClosedRange<Int>] {
			numbers.sorted().reduce(into: []) { ranges, number in
				if let last = ranges.last, number <= last.upperBound + 1 {
					ranges[ranges.count - 1] = last.lowerBound ... max(last.upperBound, number)
				}
				else {
					ranges.append(number ... number)
				}
			}
		}
	}
}

extension AppUI.FileDiff {
	/// Where lines of an earlier load of this diff are now: a hunk is recognised by its lines, not
	/// by its header, whose numbers change whenever an earlier hunk is staged, discarded or edited —
	/// and with them every line id. Lines of a hunk that itself changed are left out.
	func lineIds(_ ids: Set<AppUI.DiffLine.ID>, from earlier: AppUI.FileDiff) -> Set<AppUI.DiffLine.ID> {
		var result: Set<AppUI.DiffLine.ID> = []
		for old in earlier.hunks where old.lines.contains(where: { ids.contains($0.id) }) {
			let text = old.lines.map(\.rawLine)
			let sameLines = hunks.filter { $0.lines.map(\.rawLine) == text }
			// Of several alike, before or now, only an unmoved one is sure to be the same: the one
			// left may be the twin of a hunk that was just staged.
			let isOnlyOne = sameLines.count == 1
				&& earlier.hunks.count(where: { $0.lines.map(\.rawLine) == text }) == 1
			guard let new = sameLines.first(where: { $0.id == old.id }) ?? (isOnlyOne ? sameLines[0] : nil) else {
				continue
			}

			result.formUnion(zip(old.lines, new.lines).filter { ids.contains($0.0.id) }.map(\.1.id))
		}
		return result
	}
}

/// What is collected for one worktree's Claude and has not been sent yet.
struct DiffNotes: Equatable, Sendable {
	var notes: [DiffNote] = []
	/// Review discussions to send along.
	var discussions: [ChosenDiscussion] = []
	/// What is typed in the note field.
	var draft = ""

	/// One line of text each: the notes, then the discussions with what to do about them.
	var messages: [String] {
		notes.map(\.message)
			+ (discussions.isEmpty ? [] : [discussions.introduction] + discussions.map(\.message))
	}
}

extension SharedKey where Self == InMemoryKey<[String: DiffNotes]>.Default {
	/// Unsent notes by repository path. Kept outside the staging panel's own state, which goes with
	/// the sheet: closing it to start Claude, or with Escape while typing, must not lose them.
	static var diffNotes: Self {
		Self[.inMemory("diffNotes"), default: [:]]
	}
}
