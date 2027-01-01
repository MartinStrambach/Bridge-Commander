import Foundation
import ProcessExecution
import Testing

@testable import GitCore

/// Git reads a path argument as a pattern unless told not to, so `[id].txt` also names `i.txt`.
@Suite("GitStagingHelper takes file names literally")
struct GitStagingHelperLiteralPathTests {

	private static let named = "[id].txt"
	private static let matched = "i.txt"

	@Test("discarding changes keeps the edits of a file the name matches as a pattern")
	func discard() async throws {
		let repository = try await Repository()
		defer { repository.remove() }

		try await GitStagingHelper.discardFileChanges(at: repository.path, filePaths: [Self.named])

		#expect(try repository.content(of: Self.named) == "original\n")
		#expect(try repository.content(of: Self.matched) == "edited\n")
	}

	@Test("deleting a conflicted file keeps a file the name matches as a pattern")
	func deleteConflicted() async throws {
		let repository = try await Repository()
		defer { repository.remove() }
		try await repository.makeConflict(in: Self.named)

		try await GitStagingHelper.deleteConflictedFiles(at: repository.path, filePaths: [Self.named])

		#expect(try await repository.git("ls-files") == "\(Self.matched)\n")
		#expect(throws: (any Error).self) { try repository.content(of: Self.named) }
		#expect(try repository.content(of: Self.matched) == "original\n")
	}

	@Test("unstaging keeps a file the name matches as a pattern staged")
	func unstage() async throws {
		let repository = try await Repository()
		defer { repository.remove() }
		try await repository.git("add", ".")

		try await GitStagingHelper.unstageFiles(at: repository.path, filePaths: [Self.named])

		#expect(try await repository.git("diff", "--cached", "--name-only") == "\(Self.matched)\n")
	}

	// MARK: - Helpers

	/// A repository with both files committed as "original" and edited since.
	private struct Repository {
		let path: String

		init() async throws {
			let url = FileManager.default.temporaryDirectory
				.appendingPathComponent("GitStagingHelperLiteralPathTests-\(UUID().uuidString)")
			try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
			path = url.path
			try await git("init", "--initial-branch=main")
			try await git("config", "user.email", "test@example.com")
			try await git("config", "user.name", "Test")
			try await git("config", "commit.gpgsign", "false")
			try write("original\n", to: named)
			try write("original\n", to: matched)
			try await git("add", ".")
			try await git("commit", "-m", "add")
			try write("edited\n", to: named)
			try write("edited\n", to: matched)
		}

		@discardableResult
		func git(_ arguments: String...) async throws -> String {
			let result = await ProcessRunner.runGit(arguments: arguments, at: path)
			guard result.success else {
				throw GitError.logFailed("git \(arguments.joined(separator: " ")): \(result.errorString)")
			}
			return result.outputString
		}

		/// Drops the edits and leaves a merge stopped on a conflict in `file`.
		func makeConflict(in file: String) async throws {
			try await git("reset", "--hard")
			try await git("switch", "-c", "other")
			try write("theirs\n", to: file)
			try await git("commit", "-am", "theirs")
			try await git("switch", "main")
			try write("ours\n", to: file)
			try await git("commit", "-am", "ours")
			let merge = await ProcessRunner.runGit(arguments: ["merge", "other"], at: path)
			try #require(!merge.success)
		}

		func write(_ content: String, to file: String) throws {
			try Data(content.utf8).write(to: URL(fileURLWithPath: path).appendingPathComponent(file))
		}

		func content(of file: String) throws -> String {
			try String(contentsOf: URL(fileURLWithPath: path).appendingPathComponent(file), encoding: .utf8)
		}

		func remove() {
			try? FileManager.default.removeItem(atPath: path)
		}
	}
}
