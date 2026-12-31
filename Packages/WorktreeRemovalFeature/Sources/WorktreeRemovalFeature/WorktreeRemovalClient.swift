import Dependencies
import DependenciesMacros
import Foundation
import GitCore
import ToolsIntegration

/// What removing one worktree takes with it.
struct WorktreeRemoval: Equatable, Sendable {
	/// The branch a caller checked before asking for the removal.
	struct ExpectedBranch: Equatable, Sendable {
		let name: String
		let commit: String
	}

	let name: String
	let path: String
	/// See `ScannedRepository.isFolderMissing`: git runs here when the worktree's folder is gone.
	let repositoryPath: String?
	var defaultBranch: String
	/// Remove even with uncommitted changes, which git otherwise refuses.
	var force = false
	var deletesLocalBranch = true
	var deletesDerivedData = false
	/// See `GitWorktreeRemover.removeWorktree`.
	var onlyIfFolderMissing = false
	/// Refuse, before anything is touched, unless the worktree still has this branch checked out at
	/// this commit, with no changes and no merge or rebase in progress. The branch goes with
	/// `git branch -D`, and with it any commit made since the check.
	var expectedBranch: ExpectedBranch?
}

/// Removes a worktree and what belongs to it. The row's delete button and the cleanup of merged
/// worktrees both go through here, so a worktree is removed the same way from either.
@DependencyClient
struct WorktreeRemovalClient: Sendable {
	/// Whether Xcode has built the worktree, so removing it can delete DerivedData.
	var hasDerivedData: @Sendable (_ worktreePath: String) async -> Bool = { _ in false }
	/// Throws when the worktree is still there. Otherwise it is gone, and what is returned are the
	/// parts of the cleanup that failed after that, worded for the user.
	var remove: @Sendable (_ removal: WorktreeRemoval) async throws -> [String]
}

extension WorktreeRemovalClient: DependencyKey {
	static let liveValue = Self(
		hasDerivedData: { XcodeDerivedDataHelper.hasDerivedData(forWorktreePath: $0) },
		remove: { try await remove($0) }
	)

	static let testValue = Self()

	/// `deleteDerivedData` is a parameter so that a test never reaches the machine's own DerivedData.
	static func remove(
		_ removal: WorktreeRemoval,
		deleteDerivedData: (_ worktreePath: String) throws -> Void = {
			try XcodeDerivedDataHelper.deleteDerivedData(forWorktreePath: $0)
		}
	) async throws -> [String] {
		// The branch and the main repository path must be resolved while the worktree still exists;
		// its directory is gone once removal succeeds. Resolution also applies the guardrails:
		// detached HEAD and the default branch resolve to nil and are never deleted.
		let branch = removal.deletesLocalBranch || removal.expectedBranch != nil
			? await GitLocalBranchDeleter.resolveDeletableBranch(
				worktreePath: removal.path,
				defaultBranch: removal.defaultBranch,
				repositoryPath: removal.repositoryPath
			)
			: nil
		if let expected = removal.expectedBranch {
			guard
				let branch,
				branch.branchName == expected.name,
				await GitLocalBranchDeleter.commit(
					ofBranch: branch.branchName,
					at: branch.mainRepositoryPath
				) == expected.commit
			else {
				throw GitError.worktreeRemovalFailed(
					"It is no longer on '\(expected.name)' at the commit that was checked, so nothing was removed."
				)
			}

			// Git refuses a changed worktree by itself, but not every one: with
			// `status.showUntrackedFiles=no` it deletes untracked files without a word, and a merge
			// in progress that changed nothing yet does not stop it either.
			if !removal.onlyIfFolderMissing {
				let status = await GitStatusDetector.getStatus(at: removal.path)
				guard status.didSucceed else {
					throw GitError.worktreeRemovalFailed("Its state could not be read, so nothing was removed.")
				}
				guard
					status.staged.isEmpty,
					status.unstaged.isEmpty,
					!GitMergeDetector.isGitOperationInProgress(at: removal.path)
				else {
					throw GitError.worktreeRemovalFailed(
						"It has changes or a merge in progress that were not there when it was checked, so nothing was removed."
					)
				}
			}
		}

		let outcome = try await GitWorktreeRemover.removeWorktree(
			name: removal.name,
			path: removal.path,
			force: removal.force,
			repositoryPath: removal.repositoryPath,
			onlyIfFolderMissing: removal.onlyIfFolderMissing
		)
		var warnings: [String] = []
		// Git reports this as a failure, yet the worktree is gone from the repository: the rest of
		// the cleanup still applies, and the folder is the user's to clear.
		if case let .removedLeavingFiles(message) = outcome {
			warnings.append("Git could not delete every file. What is left is still in \(removal.path):\n\(message)")
		}
		if removal.deletesLocalBranch, let branch {
			do {
				try await GitLocalBranchDeleter.deleteBranch(branch, onlyIfAt: removal.expectedBranch?.commit)
			}
			catch {
				warnings.append(error.localizedDescription)
			}
		}
		if removal.deletesDerivedData {
			do {
				try deleteDerivedData(removal.path)
			}
			catch {
				warnings.append("DerivedData cleanup failed: \(error.localizedDescription)")
			}
		}
		return warnings
	}
}
