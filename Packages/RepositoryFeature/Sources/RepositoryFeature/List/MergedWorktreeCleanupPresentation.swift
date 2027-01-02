import AppSettings
import ComposableArchitecture
import Foundation
import GitCore
import GitHosting
import PullRequestMenu
import WorktreeRemovalFeature

// What the list knows about merged worktrees: the count on a group's "merged" chip, and what the
// cleanup sheet starts from.

extension RepositoryRowReducer.State {
	/// Whether the row's PR/MR is merged, and is that of the branch the row is on now.
	var isPullRequestMerged: Bool {
		pullRequestMenu.mergedBranch != nil && pullRequestMenu.mergedBranch == branchName
	}

	/// Whether the row counts toward its group's "merged" chip: its PR/MR is merged and nothing
	/// known says the branch has moved on since. A row whose commit is not read yet counts; the
	/// sheet reads it.
	var isMergedAndUnchanged: Bool {
		// In this order, so a row without a merged PR does not have the group's header observe its
		// commit, which changes with every one the user makes.
		guard isPullRequestMerged, !deleteWorktreeButton.holdsRowAfterRemoval else {
			return false
		}
		guard let prHeadCommit, let headCommit else {
			return true
		}
		return prHeadCommit == headCommit
	}
}

extension RepoGroupReducer.State {
	var mergedWorktreeCount: Int {
		worktrees.count(where: \.isMergedAndUnchanged)
	}
}

extension MergedWorktreeCleanupReducer.State {
	init(group: RepoGroupReducer.State, workingPaths: Set<String>) {
		self.init(
			groupId: group.id,
			repositoryPath: group.header.path,
			repositoryName: group.header.name,
			defaultBranch: group.header.settings.defaultBranch,
			youtrackBaseURL: group.header.settings.youtrackBaseURL,
			targets: group.worktrees.compactMap(MergedWorktreeCleanupReducer.Target.init(row:)),
			workingPaths: workingPaths
		)
	}
}

extension MergedWorktreeCleanupReducer.Target {
	/// Nil for a row that cannot have a PR/MR of its own (detached HEAD, the default branch) and
	/// for one already being removed.
	init?(row: RepositoryRowReducer.State) {
		guard
			let branchName = row.branchName,
			!DefaultBranchResolver.isDefaultBranch(branchName, configured: row.settings.defaultBranch),
			!row.deleteWorktreeButton.holdsRowAfterRemoval
		else {
			return nil
		}

		var knownMerge: Merge?
		if row.isPullRequestMerged, let url = row.prUrl, let provider = row.prProvider,
		   let commit = row.prHeadCommit {
			knownMerge = Merge(url: url, provider: provider, commit: commit)
		}
		self.init(
			path: row.path,
			title: row.formattedBranchName,
			branchName: branchName,
			isFolderMissing: row.isFolderMissing,
			ticketId: row.ticketId,
			ticketState: row.ticketState,
			knownMerge: knownMerge
		)
	}
}
