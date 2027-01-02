import Foundation

/// A review discussion as a diff shows it.
public struct DiffDiscussion: Identifiable, Equatable, Sendable {
	public struct Comment: Identifiable, Equatable, Sendable {
		public let id: String
		public let author: String
		/// Markdown, as written.
		public let body: String
		public let createdAt: Date?

		public init(id: String, author: String, body: String, createdAt: Date?) {
			self.id = id
			self.author = author
			self.body = body
			self.createdAt = createdAt
		}
	}

	public let id: String
	public let url: URL
	/// What it is about: `Lines 12–15`.
	public let place: String
	/// Why it is not simply on those lines, when it is not.
	public let remark: String?
	public let comments: [Comment]
	public let hasMoreComments: Bool

	public init(
		id: String,
		url: URL,
		place: String,
		remark: String?,
		comments: [Comment],
		hasMoreComments: Bool
	) {
		self.id = id
		self.url = url
		self.place = place
		self.remark = remark
		self.comments = comments
		self.hasMoreComments = hasMoreComments
	}
}

/// The discussions of one file's diff.
public struct DiffDiscussions: Equatable, Sendable {
	/// Each shown under its line.
	public var byLine: [DiffLine.ID: [DiffDiscussion]]
	/// Shown above the first hunk.
	public var onFile: [DiffDiscussion]

	public var isEmpty: Bool {
		byLine.isEmpty && onFile.isEmpty
	}

	public init(byLine: [DiffLine.ID: [DiffDiscussion]] = [:], onFile: [DiffDiscussion] = []) {
		self.byLine = byLine
		self.onFile = onFile
	}
}

extension DiffDiscussions {
	/// Consecutive lines of a hunk, and the discussions shown under the last of them.
	struct Segment: Identifiable {
		let lines: ArraySlice<DiffLine>
		let discussions: [DiffDiscussion]

		var id: DiffLine.ID? { lines.first?.id }
	}

	/// A hunk's lines cut after each one with a discussion, so that the list can go through lines and
	/// discussions in loops of one view per element. A loop with sometimes one view and sometimes two
	/// makes `List` build every element to count its rows.
	func segments(of lines: [DiffLine]) -> [Segment] {
		guard !byLine.isEmpty else {
			return [Segment(lines: lines[...], discussions: [])]
		}

		var segments: [Segment] = []
		var start = lines.startIndex
		for index in lines.indices {
			if let discussions = byLine[lines[index].id] {
				segments.append(Segment(lines: lines[start ... index], discussions: discussions))
				start = index + 1
			}
		}
		if start < lines.endIndex {
			segments.append(Segment(lines: lines[start...], discussions: []))
		}
		return segments
	}
}

/// A comment's text cut into prose and fenced code. `AttributedString` reads Markdown inline only
/// where line breaks are to be kept, and would run the lines of a code block together.
enum CommentPart: Equatable {
	case prose(String)
	case code(String)

	static func parts(of body: String) -> [CommentPart] {
		var parts: [CommentPart] = []
		var lines: [Substring] = []
		var fence: Substring?

		func finishPart() {
			let text = lines.joined(separator: "\n")
			lines = []
			if fence != nil {
				parts.append(.code(text))
			}
			else if text.contains(where: { !$0.isWhitespace }) {
				parts.append(.prose(text.trimmingCharacters(in: .newlines)))
			}
		}

		for line in body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
			let text = line.drop { $0 == " " || $0 == "\t" }
			let marks = text.prefix { $0 == text.first }
			let isFence = marks.count >= 3 && (marks.first == "`" || marks.first == "~")
			if let open = fence {
				// Closed by at least as many of the same marks and nothing else.
				if isFence, marks.hasPrefix(open), text.allSatisfy({ $0 == open.first || $0.isWhitespace }) {
					finishPart()
					fence = nil
				}
				else {
					lines.append(line)
				}
			}
			else if isFence, !text.dropFirst(marks.count).contains("`") {
				finishPart()
				fence = marks
			}
			else {
				lines.append(line)
			}
		}
		finishPart()
		return parts
	}

	/// The first `limit` lines, or nil when there are not many more than that.
	static func beginning(of body: String, limit: Int = 12) -> String? {
		let lines = body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
		return lines.count > limit + 3 ? lines.prefix(limit).joined(separator: "\n") : nil
	}
}
