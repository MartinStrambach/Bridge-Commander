import Foundation
import GitHosting
import ToolsIntegration

/// A worktree whose PR/MR is merged, as the cleanup sheet lists it, and the rule for whether it is
/// safe to remove.
///
/// PRs are looked up by branch name, so "merged" alone does not say the branch holds only merged
/// commits: the name may have been used again, or a commit made after the merge. The branch goes
/// with `git branch -D`, which asks nothing. Hence the comparison of the two commits.
struct MergedWorktree: Equatable, Identifiable, Sendable {
	/// A reason not to remove the worktree without looking at it first.
	enum Obstacle: Equatable, Sendable {
		/// `git status` failed, or the branch could not be read.
		case unreadable
		/// The provider did not say which commit was merged.
		case mergedCommitUnknown
		/// The branch is not at the commit that was merged.
		case otherCommits
		case operationInProgress
		case uncommittedChanges(Int)
		case claudeWorking

		/// Whether the worktree cannot be picked at all. A working Claude is the user's to interrupt;
		/// for the rest, git would refuse, or commits could be lost.
		var preventsRemoval: Bool {
			self != .claudeWorking
		}

		var explanation: String {
			switch self {
			case .unreadable:
				"Its state could not be read"
			case .mergedCommitUnknown:
				"Which commit was merged is unknown"
			case .otherCommits:
				"The branch is not at the commit that was merged, so it may hold unmerged commits"
			case .operationInProgress:
				"A merge or rebase is in progress"
			case let .uncommittedChanges(count):
				count == 1 ? "1 uncommitted change" : "\(count) uncommitted changes"
			case .claudeWorking:
				"Claude is working in its terminal"
			}
		}
	}

	enum Outcome: Equatable, Sendable {
		/// Gone; `warnings` are the parts of the cleanup that failed.
		case removed(warnings: [String])
		/// Still there.
		case failed(String)
	}

	let path: String
	let title: String
	let branchName: String
	let isFolderMissing: Bool
	let pullRequestURL: String
	let provider: PullRequestProvider
	var ticketId: String?
	var ticketState: TicketState?
	/// The commit the PR/MR was merged from.
	var mergedCommit: String?
	/// The commit the branch is at; nil when it could not be read.
	var localCommit: String?
	var changeCount = 0
	var isOperationInProgress = false

	var isClaudeWorking = false
	var isSelected = false
	var outcome: Outcome?

	var id: String {
		path
	}

	var obstacles: [Obstacle] {
		var obstacles: [Obstacle] = []
		if let localCommit {
			if let mergedCommit {
				if localCommit != mergedCommit {
					obstacles.append(.otherCommits)
				}
			}
			else {
				obstacles.append(.mergedCommitUnknown)
			}
		}
		else {
			obstacles.append(.unreadable)
		}
		if isOperationInProgress {
			obstacles.append(.operationInProgress)
		}
		if changeCount > 0 {
			obstacles.append(.uncommittedChanges(changeCount))
		}
		if isClaudeWorking {
			obstacles.append(.claudeWorking)
		}
		return obstacles
	}

	/// No commit or change git knows of would be lost, and no work interrupted: ticked when the sheet
	/// lists it. Files git ignores go with the folder all the same, which the sheet says.
	var isSafeToRemove: Bool {
		obstacles.isEmpty
	}

	var canBeRemoved: Bool {
		!obstacles.contains(where: \.preventsRemoval)
	}

	/// "PR #12" or "MR !12", from the link's last component.
	var pullRequestLabel: String {
		let number = URL(string: pullRequestURL)?.lastPathComponent ?? ""
		return provider == .gitlab ? "MR !\(number)" : "PR #\(number)"
	}
}

extension RepositoryRowReducer.State {
	/// Whether the row's PR/MR is merged, and is that of the branch the row is on now.
	var isPullRequestMerged: Bool {
		prState == .merged && prBranch != nil && prBranch == branchName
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
