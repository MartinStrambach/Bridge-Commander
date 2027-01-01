import Foundation
import ProcessExecution
import Testing
@testable import GitCore

@Suite("Aborting a merge, rebase or git am")
struct GitAbortHelperTests {
	@Test("the operation is told apart, and aborting it restores the branch", arguments: GitOngoingOperation.allCases)
	func abort(operation: GitOngoingOperation) async throws {
		let repository = try await Repository()
		defer { repository.remove() }
		#expect(GitMergeDetector.ongoingOperation(at: repository.path) == nil)

		let head = try await repository.git("rev-parse", "feature")
		try await repository.stop(in: operation)
		#expect(GitMergeDetector.ongoingOperation(at: repository.path) == operation)

		try await GitAbortHelper.abort(operation, at: repository.path)

		#expect(GitMergeDetector.ongoingOperation(at: repository.path) == nil)
		#expect(try await repository.git("rev-parse", "HEAD") == head)
		#expect(try await repository.git("symbolic-ref", "--short", "HEAD") == "feature")
		#expect(try await repository.git("status", "--porcelain").isEmpty)
	}

	@Test("what the question says is lost is what git throws away", arguments: GitOngoingOperation.allCases, [false, true])
	func unrelatedEdits(operation: GitOngoingOperation, isStaged: Bool) async throws {
		let repository = try await Repository()
		defer { repository.remove() }
		try await repository.stop(in: operation)
		try "edited".write(toFile: repository.path + "/other", atomically: true, encoding: .utf8)
		if isStaged {
			try await repository.git("add", "other")
		}

		try await GitAbortHelper.abort(operation, at: repository.path)

		let isKept = try String(contentsOfFile: repository.path + "/other", encoding: .utf8) == "edited"
		let isSaidToBeLost = operation.abortExplanation.contains("all uncommitted changes") ||
			(isStaged && operation.abortExplanation.contains("all staged changes"))
		#expect(isKept == !isSaidToBeLost)
	}

	@Test("an abort whose caller is cancelled still finishes")
	func cancelledCaller() async throws {
		let repository = try await Repository()
		defer { repository.remove() }
		try await repository.stop(in: .merge)

		let path = repository.path
		let abort = Task {
			withUnsafeCurrentTask { $0?.cancel() }
			try await GitAbortHelper.abort(.merge, at: path)
		}
		try await abort.value

		#expect(GitMergeDetector.ongoingOperation(at: path) == nil)
	}

	@Test("aborting the other operation fails and leaves the one under way alone")
	func wrongOperation() async throws {
		let repository = try await Repository()
		defer { repository.remove() }
		try await repository.stop(in: .rebase)

		await #expect(throws: GitError.self) {
			try await GitAbortHelper.abort(.merge, at: repository.path)
		}
		#expect(GitMergeDetector.ongoingOperation(at: repository.path) == .rebase)
	}

	@Test("a rebase stopped inside a merge it recreates is a rebase")
	func rebaseStoppedInMerge() throws {
		let path = NSTemporaryDirectory() + "ongoing-operation-" + UUID().uuidString
		defer { try? FileManager.default.removeItem(atPath: path) }
		try FileManager.default.createDirectory(atPath: path + "/.git/rebase-merge", withIntermediateDirectories: true)
		FileManager.default.createFile(atPath: path + "/.git/MERGE_HEAD", contents: Data())

		#expect(GitMergeDetector.ongoingOperation(at: path) == .rebase)
	}

	/// On `feature`, which conflicts with `main`.
	private struct Repository {
		let path: String

		init() async throws {
			path = NSTemporaryDirectory() + "abort-helper-" + UUID().uuidString
			try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
			try await git("init", "-b", "main")
			try await git("config", "user.name", "Test")
			try await git("config", "user.email", "test@example.com")
			try await git("config", "commit.gpgsign", "false")
			try "other".write(toFile: path + "/other", atomically: true, encoding: .utf8)
			try await git("add", "other")
			try await commit("base")
			try await git("checkout", "-b", "feature")
			try await commit("feature")
			try await git("checkout", "main")
			try await commit("main")
			try await git("checkout", "feature")
		}

		func remove() {
			try? FileManager.default.removeItem(atPath: path)
		}

		/// Starts the operation with `main`'s commit, which stops on the conflict.
		func stop(in operation: GitOngoingOperation) async throws {
			var source = "main"
			if operation == .applyPatches {
				source = try await git("format-patch", "-1", "main", "-o", path + "/.git/patches")
			}
			let result = await ProcessRunner.runGit(arguments: [operation.rawValue, source], at: path)
			try #require(!result.success)
		}

		private func commit(_ text: String) async throws {
			try text.write(toFile: path + "/file", atomically: true, encoding: .utf8)
			try await git("add", "file")
			try await git("commit", "-m", text)
		}

		@discardableResult
		func git(_ arguments: String...) async throws -> String {
			let result = await ProcessRunner.runGit(arguments: arguments, at: path)
			try #require(result.success, "git \(arguments.joined(separator: " ")): \(result.trimmedError)")
			return result.trimmedOutput
		}
	}
}
