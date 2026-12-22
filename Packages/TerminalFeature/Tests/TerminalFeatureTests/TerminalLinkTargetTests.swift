import Foundation
import Testing

@testable import TerminalFeature

@Suite("TerminalLinkTarget")
struct TerminalLinkTargetTests {

	/// The files that exist, for a `fileExists` that never touches the disk.
	private static let files: Set<String> = [
		"/repo/Packages/App/Sources/View.swift",
		"/repo/README.md",
		"/repo/Sources",
		"/repo/a/Own.swift",
		"/repo/Own.swift",
		"/repo/Sources/README.md",
		"/repo/Issue#L4",
		"/shell/cwd/notes.txt",
		"/abs/Thing.swift",
	]

	private func target(_ link: String, in directories: [String] = ["/repo"]) -> TerminalLinkTarget? {
		TerminalLinkTarget(link: link, relativeTo: directories, fileExists: { Self.files.contains($0) })
	}

	@Test("a relative path is found under the pane's directory, not the app's")
	func relativePath() {
		#expect(target("Packages/App/Sources/View.swift") == .file(.init(
			path: "/repo/Packages/App/Sources/View.swift",
			line: nil
		)))
	}

	@Test("a :line suffix is kept as the line, and a :line:column one too")
	func lineSuffix() {
		#expect(target("Packages/App/Sources/View.swift:42") == .file(.init(
			path: "/repo/Packages/App/Sources/View.swift",
			line: 42
		)))
		#expect(target("Packages/App/Sources/View.swift:42:7") == .file(.init(
			path: "/repo/Packages/App/Sources/View.swift",
			line: 42
		)))
	}

	@Test("a range of lines opens at its first line", arguments: [
		"Packages/App/Sources/View.swift:12-20",
		"Packages/App/Sources/View.swift:12:5-20",
		"Packages/App/Sources/View.swift:12:5-20:8",
	])
	func lineRange(link: String) {
		#expect(target(link) == .file(.init(path: "/repo/Packages/App/Sources/View.swift", line: 12)))
	}

	@Test("a GitHub line anchor is kept as the line", arguments: [
		"Packages/App/Sources/View.swift#L12",
		"Packages/App/Sources/View.swift#L12-L20",
		"Packages/App/Sources/View.swift#L12-20",
		"Packages/App/Sources/View.swift#L12C3-L20C8",
	])
	func lineAnchor(link: String) {
		#expect(target(link) == .file(.init(path: "/repo/Packages/App/Sources/View.swift", line: 12)))
	}

	@Test("a file whose own name ends like a line anchor is opened whole")
	func nameEndingLikeAnchor() {
		#expect(target("Issue#L4") == .file(.init(path: "/repo/Issue#L4", line: nil)))
	}

	@Test("a web URL keeps its line anchor")
	func webURLWithAnchor() throws {
		let link = "https://github.com/org/repo/blob/main/View.swift#L12-L20"
		#expect(try target(link) == .url(#require(URL(string: link))))
	}

	@Test("the a/ and b/ of a git diff are left out")
	func diffPrefix() {
		let path = "/repo/Packages/App/Sources/View.swift"
		#expect(target("a/Packages/App/Sources/View.swift") == .file(.init(path: path, line: nil)))
		#expect(target("b/Packages/App/Sources/View.swift:7") == .file(.init(path: path, line: 7)))
	}

	@Test("a directory really called a wins over the diff prefix")
	func directoryNamedLikeDiffPrefix() {
		#expect(target("a/Own.swift") == .file(.init(path: "/repo/a/Own.swift", line: nil)))
		#expect(target("b/Own.swift") == .file(.init(path: "/repo/Own.swift", line: nil)))
	}

	@Test("a diff's path is looked up at the repository root before the shell's directory")
	func diffPathDirectoryOrder() {
		let directories = ["/repo/Sources", "/repo"]
		#expect(target("README.md", in: directories) == .file(.init(path: "/repo/Sources/README.md", line: nil)))
		#expect(target("a/README.md", in: directories) == .file(.init(path: "/repo/README.md", line: nil)))
	}

	@Test("what follows a diff prefix stays a relative path")
	func diffPrefixAlone() {
		#expect(target("a//abs/Thing.swift") == nil)
		#expect(target("a/") == nil)
		#expect(target("c/README.md") == nil)
	}

	@Test("a bare file name with a line is a file, not a URL whose scheme is its name")
	func bareNameWithLine() {
		#expect(target("README.md:3") == .file(.init(path: "/repo/README.md", line: 3)))
	}

	@Test("directories are tried in order")
	func directoryOrder() {
		#expect(target("notes.txt", in: ["/repo", "/shell/cwd"]) == .file(.init(
			path: "/shell/cwd/notes.txt",
			line: nil
		)))
	}

	@Test("an absolute path is not joined to any directory")
	func absolutePath() {
		#expect(target("/abs/Thing.swift:9") == .file(.init(path: "/abs/Thing.swift", line: 9)))
	}

	@Test("./ and ../ are resolved")
	func dotSegments() {
		#expect(target("./README.md") == .file(.init(path: "/repo/README.md", line: nil)))
		#expect(target("../README.md", in: ["/repo/Sources"]) == .file(.init(
			path: "/repo/README.md",
			line: nil
		)))
	}

	@Test("a file URL is a file")
	func fileURL() {
		#expect(target("file:///abs/Thing.swift") == .file(.init(path: "/abs/Thing.swift", line: nil)))
	}

	@Test("a web URL goes to the default handler")
	func webURL() throws {
		let url = try #require(URL(string: "https://github.com/org/repo/pull/12"))
		#expect(target("https://github.com/org/repo/pull/12") == .url(url))
	}

	@Test("a missing file names nothing, whatever it parses as")
	func missingFile() {
		#expect(target("Missing.swift:12") == nil)
		#expect(target("Missing.swift:12:3") == nil)
		#expect(target("Packages/Missing.swift") == nil)
		#expect(target("Packages/Missing.swift:12-20") == nil)
		#expect(target("Packages/Missing.swift#L12") == nil)
		#expect(target("a/Packages/Missing.swift") == nil)
		#expect(target("file:///nowhere/Thing.swift") == nil)
		#expect(target("   ") == nil)
	}
}
