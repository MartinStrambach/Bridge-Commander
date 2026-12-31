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

	/// Removes a Git worktree at the specified path. The folders git ignores in it are gone from
	/// there on return but may still be being deleted (`BackgroundTrash`).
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

		let setAside = await setAsideIgnoredFolders(ofWorktreeAt: path, force: force)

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
				setAside?.delete()
				return .removedLeavingFiles(message)
			}
			let stuck = setAside?.putBack() ?? []
			throw GitError.worktreeRemovalFailed(
				stuck.isEmpty
					? message
					: "\(message)\n\nThese ignored folders could not be moved back into the worktree:\n"
						+ stuck.joined(separator: "\n")
			)
		}

		setAside?.delete()
		return .removed
	}

	// MARK: - Ignored folders

	/// The folder in a repository's common git directory where ignored folders wait to be deleted.
	static let trashFolderName = "bridge-commander-trash"

	/// Deletes, in the background, what removals from this repository left when the app quit
	/// before all of it was deleted.
	public static func deleteLeftovers(ofRepositoryAt path: String) {
		GitDirectoryResolver.resolveCommonGitDirectory(at: path).map(trash(inGitDirectory:))?.deleteLeftovers()
	}

	private static func trash(inGitDirectory commonGitDirectory: String) -> BackgroundTrash {
		BackgroundTrash(folder: commonGitDirectory + "/" + trashFolderName)
	}

	/// Moves the folders git ignores (build output, mostly) out of the worktree, so that git has
	/// only the rest to delete. Git deletes file by file, and a worktree that was built in can hold
	/// hundreds of times more ignored files than tracked ones.
	///
	/// Only ignored folders: git still decides whether the worktree may go, by the same files as
	/// before. Nothing is moved when it is known to refuse; after a refusal
	/// that was not foreseen (a submodule with its git directory inside it), they are put back.
	static func setAsideIgnoredFolders(ofWorktreeAt path: String, force: Bool) async -> BackgroundTrash.Batch? {
		guard
			let gitDirectory = GitDirectoryResolver.resolveGitDirectory(at: path),
			let commonGitDirectory = GitDirectoryResolver.resolveCommonGitDirectory(at: path),
			// Not a main checkout, nor a locked worktree.
			gitDirectory != commonGitDirectory,
			!FileManager.default.fileExists(atPath: gitDirectory + "/locked"),
			// Git refuses initialised submodules too, and no status shows them.
			force || !hasInitialisedSubmodules(gitDirectory: gitDirectory)
		else {
			return nil
		}

		// `matching` names a folder only when an ignore rule matches it and nothing in it is
		// tracked. The untracked mode is given because that combination fails with the user's
		// `status.showUntrackedFiles=no`.
		let status = await ProcessRunner.runGit(
			arguments: [
				"--no-optional-locks", "status", "--porcelain", "-z",
				"--ignored=matching", "--untracked-files=normal", "--ignore-submodules=none",
			],
			at: path
		)
		guard status.success else {
			return nil
		}

		let (folders, hasChanges) = ignoredFolders(inStatus: status.outputString)
		guard force || !hasChanges else {
			return nil
		}

		return trash(inGitDirectory: commonGitDirectory).moveAside(folders.map { path + "/" + $0 })
	}

	private static func hasInitialisedSubmodules(gitDirectory: String) -> Bool {
		(try? FileManager.default.contentsOfDirectory(atPath: gitDirectory + "/modules"))?.isEmpty == false
	}

	/// Reads `git status --porcelain -z --ignored=matching`.
	/// - Returns: The ignored folders, relative to the worktree, and whether anything else but
	///   ignored files was listed.
	static func ignoredFolders(inStatus output: String) -> (folders: [String], hasChanges: Bool) {
		var folders: [String] = []
		var hasChanges = false
		var entries = output.split(separator: "\0").makeIterator()
		while let entry = entries.next() {
			let code = entry.prefix(2)
			guard code == "!!" else {
				hasChanges = true
				// The old path follows as an entry of its own, without a code.
				if code.contains("R") || code.contains("C") {
					_ = entries.next()
				}
				continue
			}

			if entry.hasSuffix("/") {
				folders.append(String(entry.dropFirst(3).dropLast()))
			}
		}
		return (folders, hasChanges)
	}

	// MARK: - Worktree list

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
