import Foundation
import ProcessExecution
import Testing

@testable import GitCore

/// `git branch -D` asks nothing, so a caller that checked what a branch holds has to be protected
/// from commits made since.
@Suite("GitLocalBranchDeleter")
struct GitLocalBranchDeleterTests {
	private struct Repository {
		let path: String

		init() async throws {
			path = NSTemporaryDirectory() + "GitLocalBranchDeleterTests-" + UUID().uuidString
			try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
			try await git("init", "--initial-branch=main")
			try await git("config", "user.email", "test@example.com")
			try await git("config", "user.name", "Test")
			try await git("config", "commit.gpgsign", "false")
			try await git("commit", "--allow-empty", "-m", "base")
			try await git("branch", "feature")
		}

		@discardableResult
		func git(_ arguments: String...) async throws -> String {
			let result = await ProcessRunner.runGit(arguments: arguments, at: path)
			guard result.success else {
				throw GitError.logFailed("git \(arguments.joined(separator: " ")): \(result.errorString)")
			}
			return result.outputString.trimmingCharacters(in: .whitespacesAndNewlines)
		}

		func remove() {
			try? FileManager.default.removeItem(atPath: path)
		}
	}

	@Test("a branch's commit is read by its exact name")
	func commitOfBranch() async throws {
		let repository = try await Repository()
		defer { repository.remove() }
		// A tag of the same name must not answer for the branch.
		try await repository.git("commit", "--allow-empty", "-m", "newer")
		try await repository.git("tag", "feature")

		let commit = await GitLocalBranchDeleter.commit(ofBranch: "feature", at: repository.path)

		#expect(try await commit == repository.git("rev-parse", "main~1"))
		#expect(await GitLocalBranchDeleter.commit(ofBranch: "missing", at: repository.path) == nil)
	}

	@Test("a branch still at the checked commit is deleted")
	func deletesUnmovedBranch() async throws {
		let repository = try await Repository()
		defer { repository.remove() }
		let commit = try await repository.git("rev-parse", "feature")

		try await GitLocalBranchDeleter.deleteBranch(
			.init(branchName: "feature", mainRepositoryPath: repository.path),
			onlyIfAt: commit
		)

		#expect(try await repository.git("branch", "--list", "feature").isEmpty)
	}

	@Test("a branch that moved since the check is kept")
	func keepsMovedBranch() async throws {
		let repository = try await Repository()
		defer { repository.remove() }
		let commit = try await repository.git("rev-parse", "feature")
		try await repository.git("checkout", "feature")
		try await repository.git("commit", "--allow-empty", "-m", "since the check")
		try await repository.git("checkout", "main")

		await #expect(throws: GitError.self) {
			try await GitLocalBranchDeleter.deleteBranch(
				.init(branchName: "feature", mainRepositoryPath: repository.path),
				onlyIfAt: commit
			)
		}

		#expect(try await !repository.git("branch", "--list", "feature").isEmpty)
	}
}
