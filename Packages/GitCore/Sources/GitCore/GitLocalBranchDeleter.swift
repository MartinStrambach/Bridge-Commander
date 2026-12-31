import Foundation
import ProcessExecution

/// Deletes the local branch a worktree had checked out after the worktree
/// itself is removed.
///
/// Git refuses to delete a branch that is still checked out in a worktree, and
/// once the worktree is removed its directory can no longer serve as a working
/// directory for git. The branch name and the main repository path therefore
/// have to be resolved while the worktree still exists, and the deletion runs
/// afterwards from the main repository.
public nonisolated enum GitLocalBranchDeleter {

	public struct ResolvedBranch: Equatable, Sendable {
		public let branchName: String
		public let mainRepositoryPath: String
	}

	/// Resolves which branch the worktree has checked out and where the main
	/// repository lives. Returns nil when there is nothing safe to delete:
	/// the worktree is on a detached HEAD (no branch), the checked-out branch
	/// is the group's default branch, or resolution itself fails.
	///
	/// A worktree whose folder is gone cannot be asked, so its branch is read from the worktree
	/// list of `repositoryPath`, the repository it belongs to.
	public static func resolveDeletableBranch(
		worktreePath: String,
		defaultBranch: String,
		repositoryPath: String? = nil
	) async -> ResolvedBranch? {
		if let repositoryPath, GitDirectoryResolver.resolveGitDirectory(at: worktreePath) == nil {
			return await resolveRegisteredBranch(
				worktreePath: worktreePath,
				defaultBranch: defaultBranch,
				repositoryPath: repositoryPath
			)
		}

		guard let branch = await GitPushHelper.currentBranch(at: worktreePath) else {
			return nil
		}
		guard !DefaultBranchResolver.isDefaultBranch(branch, configured: defaultBranch) else {
			return nil
		}

		// Not `repositoryPath`, which is the folder the user added and may be this very worktree.
		guard
			let main = await GitWorktreeScanner.listWorktrees(
				forRepo: worktreePath,
				includingBeingCreated: true
			).first
		else {
			return nil
		}

		return ResolvedBranch(branchName: branch, mainRepositoryPath: main.path)
	}

	private static func resolveRegisteredBranch(
		worktreePath: String,
		defaultBranch: String,
		repositoryPath: String
	) async -> ResolvedBranch? {
		let worktrees = await GitWorktreeScanner.listWorktrees(forRepo: repositoryPath, includingBeingCreated: true)
		guard
			let main = worktrees.first,
			let worktree = GitWorktreeScanner.worktree(at: worktreePath, among: worktrees), worktree.isWorktree,
			let branch = worktree.branchName,
			!DefaultBranchResolver.isDefaultBranch(branch, configured: defaultBranch)
		else {
			return nil
		}

		return ResolvedBranch(branchName: branch, mainRepositoryPath: main.path)
	}

	/// The commit a local branch points at, or nil when there is no such branch.
	public static func commit(ofBranch branchName: String, at repositoryPath: String) async -> String? {
		await GitWorktreeCreator.revision("refs/heads/\(branchName)^{commit}", at: repositoryPath)
	}

	/// Deletes the branch with `git branch -D`, so unmerged branches are
	/// deleted too. Git still refuses branches checked out in another worktree.
	///
	/// With `expectedCommit`, only a branch still at that commit is deleted: for a caller that
	/// checked what the branch holds, and must not delete commits made since.
	/// - Throws: `GitError.branchDeletionFailed` when git refuses or fails, or the branch moved.
	public static func deleteBranch(_ branch: ResolvedBranch, onlyIfAt expectedCommit: String? = nil) async throws {
		if let expectedCommit {
			guard await commit(ofBranch: branch.branchName, at: branch.mainRepositoryPath) == expectedCommit else {
				throw GitError.branchDeletionFailed("'\(branch.branchName)' has other commits now, so it was kept.")
			}
		}

		let result = await ProcessRunner.runGit(
			arguments: ["branch", "-D", branch.branchName],
			at: branch.mainRepositoryPath
		)
		guard result.success else {
			let msg = result.trimmedError
			throw GitError.branchDeletionFailed(msg.isEmpty ? "Unknown error" : msg)
		}
	}
}
