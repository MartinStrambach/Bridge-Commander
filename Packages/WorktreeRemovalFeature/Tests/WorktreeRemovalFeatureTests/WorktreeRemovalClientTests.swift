import Foundation
import GitCore
import Testing
@testable import WorktreeRemovalFeature

// The live removal against a real repository. DerivedData is left alone throughout, so no test
// looks into the machine's real one.
@Suite("Removing a worktree that was checked beforehand")
struct WorktreeRemovalClientTests {
	@Test("a worktree still as it was checked goes with its branch")
	func removesUnchangedWorktree() async throws {
		let repository = try TestRepository()
		defer { repository.remove() }

		let warnings = try await WorktreeRemovalClient.liveValue.remove(repository.removal(at: repository.git("rev-parse", "feature")))

		#expect(warnings.isEmpty)
		#expect(!FileManager.default.fileExists(atPath: repository.worktreePath))
		#expect(try repository.git("branch", "--list", "feature").isEmpty)
	}

	/// Git then writes the branch's short name as `heads/feature`.
	@Test("a tag of the branch's name does not get in the way")
	func removesWorktreeWithTagOfSameName() async throws {
		let repository = try TestRepository()
		defer { repository.remove() }
		let checked = try repository.git("rev-parse", "refs/heads/feature")
		try repository.git("tag", "feature")

		let warnings = try await WorktreeRemovalClient.liveValue.remove(repository.removal(at: checked))

		#expect(warnings.isEmpty)
		#expect(!FileManager.default.fileExists(atPath: repository.worktreePath))
		#expect(try repository.git("branch", "--list", "feature").isEmpty)
	}

	/// Its worktrees name a git directory that is not inside the repository's folder.
	@Test("a repository with its git directory elsewhere loses the branch too")
	func removesWorktreeOfSeparateGitDirectory() async throws {
		let repository = try TestRepository(separateGitDirectory: true)
		defer { repository.remove() }

		let warnings = try await WorktreeRemovalClient.liveValue.remove(repository.removal(at: repository.git("rev-parse", "feature")))

		#expect(warnings.isEmpty)
		#expect(!FileManager.default.fileExists(atPath: repository.worktreePath))
		#expect(try repository.git("branch", "--list", "feature").isEmpty)
	}

	/// The user can add a linked worktree as the repository, which every row then names as its own.
	@Test("a worktree that was itself added as the repository loses its branch too")
	func removesWorktreeAddedAsRepository() async throws {
		let repository = try TestRepository()
		defer { repository.remove() }

		let warnings = try await WorktreeRemovalClient.liveValue.remove(
			repository.removal(at: repository.git("rev-parse", "feature"), repositoryPath: repository.worktreePath)
		)

		#expect(warnings.isEmpty)
		#expect(try repository.git("branch", "--list", "feature").isEmpty)
	}

	@Test("a commit made since the check keeps the worktree and its branch")
	func keepsWorktreeWithNewCommit() async throws {
		let repository = try TestRepository()
		defer { repository.remove() }
		let checked = try repository.git("rev-parse", "feature")
		try repository.git("-C", repository.worktreePath, "commit", "--allow-empty", "-m", "since the check")

		await #expect(throws: GitError.self) {
			try await WorktreeRemovalClient.liveValue.remove(repository.removal(at: checked))
		}

		#expect(FileManager.default.fileExists(atPath: repository.worktreePath))
		#expect(try !repository.git("branch", "--list", "feature").isEmpty)
	}

	@Test("another branch checked out since the check keeps the worktree")
	func keepsWorktreeOnAnotherBranch() async throws {
		let repository = try TestRepository()
		defer { repository.remove() }
		let checked = try repository.git("rev-parse", "feature")
		try repository.git("-C", repository.worktreePath, "checkout", "-b", "other")

		await #expect(throws: GitError.self) {
			try await WorktreeRemovalClient.liveValue.remove(repository.removal(at: checked))
		}

		#expect(FileManager.default.fileExists(atPath: repository.worktreePath))
	}

	/// With `status.showUntrackedFiles=no`, git itself removes such a worktree without asking.
	@Test("a file added since the check keeps the worktree and its branch", arguments: ["all", "no"])
	func keepsWorktreeWithNewFile(showUntrackedFiles: String) async throws {
		let repository = try TestRepository()
		defer { repository.remove() }
		try repository.git("config", "status.showUntrackedFiles", showUntrackedFiles)
		let checked = try repository.git("rev-parse", "feature")
		try "new".write(toFile: repository.worktreePath + "/new", atomically: true, encoding: .utf8)

		await #expect(throws: GitError.self) {
			try await WorktreeRemovalClient.liveValue.remove(repository.removal(at: checked))
		}

		#expect(FileManager.default.fileExists(atPath: repository.worktreePath + "/new"))
		#expect(try !repository.git("branch", "--list", "feature").isEmpty)
	}

	@Test("a merge started since the check keeps the worktree, even one that changes no file")
	func keepsWorktreeWithMergeInProgress() async throws {
		let repository = try TestRepository()
		defer { repository.remove() }
		let checked = try repository.git("rev-parse", "feature")
		try repository.git("commit", "--allow-empty", "-m", "on main")
		try repository.git("-C", repository.worktreePath, "merge", "--no-ff", "--no-commit", "main")

		await #expect(throws: GitError.self) {
			try await WorktreeRemovalClient.liveValue.remove(repository.removal(at: checked))
		}

		#expect(FileManager.default.fileExists(atPath: repository.worktreePath))
	}
}
