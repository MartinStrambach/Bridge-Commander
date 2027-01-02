import Foundation
import Testing
@testable import AppUI

@Suite("Discussions in a diff")
struct DiffDiscussionTests {
	private func line(_ id: String) -> DiffLine {
		DiffLine(id: id, rawLine: "", type: .context, content: "", oldLineNumber: nil, newLineNumber: nil)
	}

	private func discussion(_ id: String) throws -> DiffDiscussion {
		let url = try #require(URL(string: "https://github.com/acme/app/pull/1"))
		return DiffDiscussion(id: id, url: url, place: "", remark: nil, comments: [], hasMoreComments: false)
	}

	@Test("a hunk is cut after each line with discussions, and keeps every line in order")
	func segments() throws {
		let lines = ["a", "b", "c", "d"].map(line)
		let discussions = try DiffDiscussions(byLine: ["b": [discussion("1"), discussion("2")], "d": [discussion("3")]])
		let segments = discussions.segments(of: lines)
		#expect(segments.map { $0.lines.map(\.id) } == [["a", "b"], ["c", "d"]])
		#expect(segments.map { $0.discussions.map(\.id) } == [["1", "2"], ["3"]])
		#expect(Set(segments.map(\.id)).count == 2)
	}

	@Test("lines after the last discussion are not lost, and a hunk without one stays whole")
	func remainingLines() throws {
		let lines = ["a", "b", "c"].map(line)
		let first = try DiffDiscussions(byLine: ["a": [discussion("1")]])
		#expect(first.segments(of: lines).map(\.lines.count) == [1, 2])
		#expect(DiffDiscussions().segments(of: lines).map(\.lines.count) == [3])
		let elsewhere = try DiffDiscussions(byLine: ["x": [discussion("1")]])
		#expect(elsewhere.segments(of: lines).map(\.lines.count) == [3])
	}

	@Test("fenced code is told from prose", arguments: [
		("Just text\nand more", [.prose("Just text\nand more")]),
		("Use this:\n\n```suggestion\nlet a = 1\n  let b = 2\n```\nThanks", [
			.prose("Use this:"), .code("let a = 1\n  let b = 2"), .prose("Thanks"),
		]),
		("~~~\n```\n~~~", [.code("```")]),
		("````\n```\n````", [.code("```")]),
		// Never closed: code to the end, as the hosts read it.
		("```\r\nlet a = 1", [.code("let a = 1")]),
		("```inline``` code", [.prose("```inline``` code")]),
		("", []),
	] as [(String, [CommentPart])])
	func commentParts(body: String, parts: [CommentPart]) {
		#expect(CommentPart.parts(of: body) == parts)
	}

	@Test("only a comment much longer than the limit is cut")
	func beginning() {
		let lines = { (count: Int) in (1...count).map(String.init).joined(separator: "\n") }
		#expect(CommentPart.beginning(of: lines(15)) == nil)
		#expect(CommentPart.beginning(of: lines(16)) == lines(12))
	}
}
