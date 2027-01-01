import Foundation
import ProcessExecution
import Testing

@testable import GitCore

/// Swift reads "\r\n" as one `Character`, so text with Windows line endings has no "\n" to split at
/// unless it is split by bytes.
@Suite("Diffs of files with Windows line endings")
struct GitWindowsLineEndingsTests {

	// MARK: - Parsing

	@Test("every line is a line of its own, numbered on its own side")
	func parsesEachLine() throws {
		let diff = "diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1,3 +1,4 @@\n"
			+ " one\r\n-two\r\n+TWO\r\n+\r\n three\r\n"

		let lines = try #require(GitDiffHunkParser.parse(diff).first).lines

		#expect(lines.map(\.type) == [.context, .deletion, .addition, .addition, .context])
		#expect(lines.map(\.content) == ["one", "two", "TWO", "", "three"])
		#expect(lines.map(\.oldLineNumber) == [1, 2, nil, nil, 3])
		#expect(lines.map(\.newLineNumber) == [1, nil, 2, 3, 4])
	}

	@Test("a hunk after one with Windows line endings is not swallowed by it")
	func parsesEachHunk() {
		let diff = "--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-a\r\n+b\r\n@@ -9 +9 @@ c\n-d\r\n+e\r\n"

		let hunks = GitDiffHunkParser.parse(diff)

		#expect(hunks.map(\.oldStart) == [1, 9])
		#expect(hunks.map { $0.lines.map(\.content) } == [["a", "b"], ["d", "e"]])
	}

	@Test("a patch gives back the carriage returns the diff had")
	func patchKeepsCarriageReturns() throws {
		// A file changed from Windows to Unix line endings: only the old side has them.
		let diff = "diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1,2 +1,2 @@\n-a\r\n-b\r\n+a\n+b\n"
		let hunk = try #require(GitDiffHunkParser.parse(diff).first)

		let patch = GitStagingHelper.createPatchForHunk(
			at: "/tmp",
			file: FileChange(path: "a.txt", status: .modified),
			hunk: hunk
		)

		#expect(Array(patch.utf8) == Array(diff.utf8))
	}

	// MARK: - Real Repository

	@Test("an untracked file is split into lines and not marked as unterminated")
	func untrackedFile() async throws {
		let repository = try await Repository()
		defer { repository.remove() }
		try repository.write("x\r\n\r\nz\r\n", to: "new.txt")

		let file = FileChange(path: "new.txt", status: .untracked)
		let diff = await GitStagingHelper.fetchFileDiff(at: repository.path, file: file, isStaged: false)

		let hunk = try #require(diff?.hunks.first)
		#expect(hunk.header == "@@ -0,0 +1,3 @@")
		#expect(hunk.lines.map(\.content) == ["x", "", "z"])
		#expect(hunk.lines.map(\.newLineNumber) == [1, 2, 3])
		#expect(hunk.lines.allSatisfy { !$0.hasNoNewlineAtEndOfFile })
	}

	@Test("one hunk of a modified file can be staged, unstaged and discarded")
	func modifiedFileHunkRoundTrip() async throws {
		let repository = try await Repository()
		defer { repository.remove() }
		let original = (1 ... 20).map { "line \($0)\r\n" }.joined()
		try repository.write(original, to: "a.txt")
		try await repository.git("add", ".")
		try await repository.git("commit", "-m", "add")
		let firstEdited = original.replacing("line 2\r\n", with: "LINE 2\r\n")
		try repository.write(firstEdited.replacing("line 19\r\n", with: "LINE 19\r\n"), to: "a.txt")

		let file = FileChange(path: "a.txt", status: .modified)
		let diff = try #require(await GitStagingHelper.fetchFileDiff(at: repository.path, file: file, isStaged: false))
		try #require(diff.hunks.count == 2)

		try await GitStagingHelper.stageHunk(at: repository.path, file: file, hunk: diff.hunks[0])
		#expect(try await repository.indexContent(of: "a.txt") == Data(firstEdited.utf8))

		try await GitStagingHelper.unstageHunk(at: repository.path, file: file, hunk: diff.hunks[0])
		#expect(try await repository.indexContent(of: "a.txt") == Data(original.utf8))

		try await GitStagingHelper.discardHunk(at: repository.path, file: file, hunk: diff.hunks[1])
		#expect(try repository.content(of: "a.txt") == Data(firstEdited.utf8))
	}

	@Test("staging an untracked file's hunk converts its line endings as git add does")
	func untrackedHunkIsNormalized() async throws {
		let repository = try await Repository()
		defer { repository.remove() }
		try repository.write("* text=auto\n", to: ".gitattributes")
		try repository.write("x\r\ny\r\n", to: "new.txt")

		let file = FileChange(path: "new.txt", status: .untracked)
		let diff = await GitStagingHelper.fetchFileDiff(at: repository.path, file: file, isStaged: false)
		try await GitStagingHelper.stageHunk(at: repository.path, file: file, hunk: #require(diff?.hunks.first))

		#expect(try await repository.indexContent(of: "new.txt") == Data("x\ny\n".utf8))
	}

	@Test("staging an untracked file's hunk leaves files its name matches as a pattern alone")
	func untrackedHunkStagesOnlyItsFile() async throws {
		let repository = try await Repository()
		defer { repository.remove() }
		try repository.write("x\r\n", to: "[id].txt")
		try repository.write("other\n", to: "i.txt")

		let file = FileChange(path: "[id].txt", status: .untracked)
		let diff = await GitStagingHelper.fetchFileDiff(at: repository.path, file: file, isStaged: false)
		try await GitStagingHelper.stageHunk(at: repository.path, file: file, hunk: #require(diff?.hunks.first))

		#expect(try await repository.git("ls-files") == Data("[id].txt\n".utf8))
	}

	@Test("a commit's diff is split into lines")
	func commitDiff() async throws {
		let repository = try await Repository()
		defer { repository.remove() }
		try repository.write("a\r\nb\r\n", to: "a.txt")
		try await repository.git("add", ".")
		try await repository.git("commit", "-m", "add")

		let diff = await GitCommitDiffHelper.fetchFileDiff(
			at: repository.path,
			commitHash: "HEAD",
			file: FileChange(path: "a.txt", status: .added)
		)

		#expect(diff?.hunks.first?.lines.map(\.content) == ["a", "b"])
		#expect(diff?.hunks.first?.lines.map(\.newLineNumber) == [1, 2])
	}

	// MARK: - Helpers

	private struct Repository {
		let path: String

		init() async throws {
			let url = FileManager.default.temporaryDirectory
				.appendingPathComponent("GitWindowsLineEndingsTests-\(UUID().uuidString)")
			try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
			path = url.path
			try await git("init", "--initial-branch=main")
			try await git("config", "user.email", "test@example.com")
			try await git("config", "user.name", "Test")
			try await git("config", "commit.gpgsign", "false")
			try await git("config", "core.autocrlf", "false")
		}

		@discardableResult
		func git(_ arguments: String...) async throws -> Data {
			let result = await ProcessRunner.runGit(arguments: arguments, at: path)
			guard result.success else {
				throw GitError.logFailed("git \(arguments.joined(separator: " ")): \(result.errorString)")
			}
			return result.output
		}

		func indexContent(of file: String) async throws -> Data {
			try await git("cat-file", "blob", ":\(file)")
		}

		func write(_ content: String, to file: String) throws {
			try Data(content.utf8).write(to: URL(fileURLWithPath: path).appendingPathComponent(file))
		}

		func content(of file: String) throws -> Data {
			try Data(contentsOf: URL(fileURLWithPath: path).appendingPathComponent(file))
		}

		func remove() {
			try? FileManager.default.removeItem(atPath: path)
		}
	}
}
