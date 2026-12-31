import Foundation
import GitCore
import Testing
@testable import WorktreeRemovalFeature

// The live removal against a real repository. A test that deletes DerivedData passes its own
// closure, so none looks into the machine's real one.
@Suite("Removing a worktree")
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

	/// A corrupt index: git still names the branch and lists the worktree, but has no status for it.
	@Test("a worktree whose status cannot be read is kept with its branch")
	func keepsWorktreeWithUnreadableStatus() async throws {
		let repository = try TestRepository()
		defer { repository.remove() }
		let checked = try repository.git("rev-parse", "feature")
		let gitDirectory = try repository.git("-C", repository.worktreePath, "rev-parse", "--absolute-git-dir")
		try Data("not an index".utf8).write(to: URL(filePath: gitDirectory + "/index"))

		let error = await #expect(throws: GitError.self) {
			try await WorktreeRemovalClient.liveValue.remove(repository.removal(at: checked))
		}

		// This check, not git's own refusal after it.
		#expect(error?.localizedDescription.contains("could not be read") == true)
		#expect(FileManager.default.fileExists(atPath: repository.worktreePath))
		#expect(try !repository.git("branch", "--list", "feature").isEmpty)
	}

	// MARK: - The default branch

	@Test("a worktree checked beforehand is refused when it is on the default branch")
	func refusesDefaultBranch() async throws {
		let repository = try TestRepository()
		defer { repository.remove() }
		var removal = try repository.removal(at: repository.git("rev-parse", "feature"))
		removal.defaultBranch = "feature"

		await #expect(throws: GitError.self) {
			try await WorktreeRemovalClient.liveValue.remove(removal)
		}

		#expect(FileManager.default.fileExists(atPath: repository.worktreePath))
		#expect(try !repository.git("branch", "--list", "feature").isEmpty)
	}

	/// The row's delete button: the worktree is the user's to remove, its branch is not.
	@Test("a worktree on the default branch goes without its branch", arguments: [false, true])
	func keepsDefaultBranch(force: Bool) async throws {
		let repository = try TestRepository()
		defer { repository.remove() }
		let removal = WorktreeRemoval(
			name: "feature",
			path: repository.worktreePath,
			repositoryPath: repository.path,
			defaultBranch: "feature",
			force: force,
			deletesLocalBranch: true
		)

		let warnings = try await WorktreeRemovalClient.liveValue.remove(removal)

		#expect(warnings.isEmpty)
		#expect(!FileManager.default.fileExists(atPath: repository.worktreePath))
		#expect(try !repository.git("branch", "--list", "feature").isEmpty)
	}

	// MARK: - DerivedData

	@Test("DerivedData is deleted for the removed worktree, and only when asked", arguments: [true, false])
	func deletesDerivedData(isAsked: Bool) async throws {
		let repository = try TestRepository()
		defer { repository.remove() }
		var removal = try repository.removal(at: repository.git("rev-parse", "feature"))
		removal.deletesDerivedData = isAsked

		var deletedPaths: [String] = []
		let warnings = try await WorktreeRemovalClient.remove(removal) { deletedPaths.append($0) }

		#expect(warnings.isEmpty)
		#expect(deletedPaths == (isAsked ? [repository.worktreePath] : []))
	}

	@Test("DerivedData that cannot be deleted is a warning: the worktree and its branch are gone")
	func derivedDataFailureIsWarning() async throws {
		let repository = try TestRepository()
		defer { repository.remove() }
		var removal = try repository.removal(at: repository.git("rev-parse", "feature"))
		removal.deletesDerivedData = true

		let warnings = try await WorktreeRemovalClient.remove(removal) { _ in throw CocoaError(.fileWriteNoPermission) }

		#expect(warnings.count == 1)
		#expect(warnings.first?.hasPrefix("DerivedData cleanup failed") == true)
		#expect(!FileManager.default.fileExists(atPath: repository.worktreePath))
		#expect(try repository.git("branch", "--list", "feature").isEmpty)
	}

	@Test("a refused removal leaves DerivedData alone")
	func refusalKeepsDerivedData() async throws {
		let repository = try TestRepository()
		defer { repository.remove() }
		var removal = repository.removal(at: "another commit")
		removal.deletesDerivedData = true

		await #expect(throws: GitError.self) {
			try await WorktreeRemovalClient.remove(removal) { _ in Issue.record("DerivedData was deleted") }
		}
	}
}
