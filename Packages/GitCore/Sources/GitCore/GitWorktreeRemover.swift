import Foundation
import ProcessExecution

public nonisolated enum GitWorktreeRemover {

	public enum Outcome: Equatable, Sendable {
		/// The worktree and its folder are gone.
		case removed
		/// Git took the worktree out of the repository but could not delete every file under it;
		/// what it could not delete is still in the folder. Carries git's message.
		case removedLeavingFiles(String)
	}

	/// Removes a Git worktree at the specified path
	/// - Parameters:
	///   - name: The name of the worktree
	///   - path: The path to the Git worktree
	///   - force: Whether to force removal even if there are uncommitted changes
	///   - repositoryPath: The repository the worktree belongs to. Git runs there when the
	///     worktree's folder is gone, which leaves nothing at `path` to run it in.
	///   - onlyIfFolderMissing: Refuse when something is at `path`. For a removal the user agreed
	///     to because the folder was gone: it may be back (moved, a drive mounted) by the time
	///     they confirm, and git would delete it.
	/// - Returns: Whether the folder went with the worktree. `git worktree remove` deletes the
	///   files first and unregisters the worktree whether or not that worked ("there's no going
	///   back from here", in its source), exiting with an error if it did not — so a failed exit
	///   alone does not say the worktree is still there.
	/// - Throws: An error if the worktree is still there: git refused before touching it.
	@discardableResult
	public static func removeWorktree(
		name: String,
		path: String,
		force: Bool = false,
		repositoryPath: String? = nil,
		onlyIfFolderMissing: Bool = false
	) async throws -> Outcome {
		if onlyIfFolderMissing, FileManager.default.fileExists(atPath: path) {
			throw GitError.worktreeRemovalFailed(
				"The folder is back at \(path), so nothing was removed. Refresh the list and remove the worktree again."
			)
		}

		// Resolved now: the folder's `.git` pointer is dead once git has unregistered the worktree.
		let resolvedMainPath = GitDirectoryResolver.resolveMainRepositoryPath(at: path)
		let mainRepositoryPath = resolvedMainPath ?? repositoryPath
		var wasRegistered = false
		if let mainRepositoryPath {
			wasRegistered = await isRegistered(path, in: mainRepositoryPath) == true
		}

		// Arguments, never a shell script with the path written into it: the folder is named after the
		// branch, and a fork's PR can come from one called `fix$(command)`.
		let result = await ProcessRunner.runGit(
			arguments: ["worktree", "remove"] + (force ? ["--force"] : []) + [path],
			at: resolvedMainPath == nil ? repositoryPath ?? path : path
		)

		guard result.success else {
			let msg = result.trimmedError
			let message = msg.isEmpty ? "Unknown error" : msg
			if wasRegistered, let mainRepositoryPath, await isRegistered(path, in: mainRepositoryPath) == false {
				return .removedLeavingFiles(message)
			}
			throw GitError.worktreeRemovalFailed(message)
		}

		return .removed
	}

	/// Whether git lists `path` among the worktrees of the repository at `mainRepositoryPath`;
	/// nil when the list cannot be read.
	private static func isRegistered(_ path: String, in mainRepositoryPath: String) async -> Bool? {
		let worktrees = await GitWorktreeScanner.listWorktrees(forRepo: mainRepositoryPath, includingBeingCreated: true)
		// The main repository is always listed, so an empty list is a failed one.
		guard !worktrees.isEmpty else {
			return nil
		}

		return GitWorktreeScanner.worktree(at: path, among: worktrees) != nil
	}
}
