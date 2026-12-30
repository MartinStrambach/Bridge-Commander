import Foundation
import ProcessExecution

public nonisolated enum GitWorktreeScanner {

	/// Lists all worktrees for a given repository using `git worktree list --porcelain`
	/// - Parameters:
	///   - repositoryPath: The path to the main Git repository
	///   - includingBeingCreated: Also list worktrees `git worktree add` is still checking out
	///     (`isBeingCreated`), which a row should not show yet but git has registered
	/// - Returns: An array of ScannedRepository entries (main repo first, then worktrees)
	public static func listWorktrees(
		forRepo repositoryPath: String,
		includingBeingCreated: Bool = false
	) async -> [ScannedRepository] {
		let result = await ProcessRunner.runGit(
			arguments: ["worktree", "list", "--porcelain"],
			at: repositoryPath
		)

		guard result.success else {
			return []
		}

		let output = result.outputString
		let blocks = output.components(separatedBy: "\n\n")

		var repositories: [ScannedRepository] = []

		for (index, block) in blocks.enumerated() {
			let trimmed = block.trimmingCharacters(in: .whitespacesAndNewlines)
			guard !trimmed.isEmpty else {
				continue
			}
			guard let worktreePath = extractValue(from: trimmed, prefix: "worktree ") else {
				continue
			}

			let isWorktree = index != 0
			if isWorktree, !includingBeingCreated, isBeingCreated(block: trimmed, worktreePath: worktreePath) {
				continue
			}

			let url = URL(fileURLWithPath: worktreePath)
			let name = url.lastPathComponent
			let directory = url.deletingLastPathComponent().path

			// Branch name is available directly in the porcelain block as
			// "branch refs/heads/<name>" — no extra file I/O needed.
			// Merge state is deliberately not probed here: each row resolves it from its own
			// status fetch (see RepositoryRowReducer.fetchBranchInfo), so doing it per worktree
			// during the scan was a filesystem hit nothing ever read.
			// A rebase detaches HEAD until it finishes; the row stays on the branch being rebased,
			// as `GitStatusDetector.getStatus` reports it.
			let branchName = extractBranch(from: trimmed)
				?? GitMergeDetector.branchBeingRebased(at: worktreePath)

			let repo = ScannedRepository(
				path: worktreePath,
				name: name,
				directory: directory,
				isWorktree: isWorktree,
				branchName: branchName,
				isFolderMissing: isPrunable(block: trimmed)
					&& !FileManager.default.fileExists(atPath: worktreePath)
			)
			repositories.append(repo)
		}

		return repositories
	}

	/// A lock left behind by a `git worktree add` that was killed is this old before the worktree
	/// is listed again, so the broken worktree does not stay hidden for good.
	static let staleCreationLockAge: TimeInterval = 10 * 60

	/// Whether `git worktree add` is still checking the worktree out. A row for it would show a
	/// half-written tree and run `git status` on every batch of files the checkout writes —
	/// hundreds of runs, each cancelling the last.
	///
	/// Git locks the worktree (`worktrees/<id>/locked`, reason "initializing") for the whole
	/// checkout and writes its `index` only at the end (checked 2026-12-08 against git 2.54.0,
	/// Apple Git-157). The reason is translated in a localized git, so the missing `index` is what
	/// tells a checkout from a worktree locked with `git worktree lock`. The lock's removal at the
	/// end rescans the group (`GitChangeClassifier`).
	static func isBeingCreated(block: String, worktreePath: String, now: Date = Date()) -> Bool {
		let isLocked = block.components(separatedBy: "\n").contains { $0 == "locked" || $0.hasPrefix("locked ") }
		guard isLocked, let gitDirectory = GitDirectoryResolver.resolveGitDirectory(at: worktreePath) else {
			return false
		}

		let fileManager = FileManager.default
		guard
			!fileManager.fileExists(atPath: gitDirectory + "/index"),
			let attributes = try? fileManager.attributesOfItem(atPath: gitDirectory + "/locked"),
			let lockedAt = attributes[.modificationDate] as? Date
		else {
			return false
		}

		return now.timeIntervalSince(lockedAt) < staleCreationLockAge
	}

	/// The one of `worktrees` at `path`. Git lists resolved paths; the caller's may go through a
	/// symlink.
	static func worktree(at path: String, among worktrees: [ScannedRepository]) -> ScannedRepository? {
		let resolved = URL(filePath: path).resolvingSymlinksInPath().path
		return worktrees.first {
			$0.path == path || URL(filePath: $0.path).resolvingSymlinksInPath().path == resolved
		}
	}

	/// Whether git would prune the worktree: there is no `.git` file at its path, though the folder
	/// itself may still be there. The reason after the word is translated in a localized git, so
	/// only the word is matched. Git does not say it of a locked worktree, which may be on a drive
	/// that is not mounted.
	private static func isPrunable(block: String) -> Bool {
		block.components(separatedBy: "\n").contains { $0 == "prunable" || $0.hasPrefix("prunable ") }
	}

	private static func extractValue(from block: String, prefix: String) -> String? {
		for line in block.components(separatedBy: "\n") {
			if line.hasPrefix(prefix) {
				return String(line.dropFirst(prefix.count))
			}
		}
		return nil
	}

	/// Parses the branch name from a `git worktree list --porcelain` block.
	/// Returns nil if the worktree is in detached HEAD state.
	private static func extractBranch(from block: String) -> String? {
		guard let ref = extractValue(from: block, prefix: "branch ") else {
			return nil
		}

		let headsPrefix = "refs/heads/"
		guard ref.hasPrefix(headsPrefix) else {
			return nil
		}

		return String(ref.dropFirst(headsPrefix.count))
	}
}
