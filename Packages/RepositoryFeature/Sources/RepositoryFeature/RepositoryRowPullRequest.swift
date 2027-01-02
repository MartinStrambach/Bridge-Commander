import Foundation
import GitActionsMenu
import GitCore
import GitHosting
import PullRequestMenu
import StagingFeature

// What the row shows of its branch's PR/MR, which the pull request menu's state holds, and what it
// tells that menu about the folder.

extension RepositoryRowReducer.State {
	private var pullRequest: PullRequestDetails? {
		pullRequestMenu.pullRequest?.details
	}

	private var openPullRequest: PullRequestDetails? {
		pullRequestMenu.pullRequest?.openDetails
	}

	var prUrl: String? {
		pullRequest?.url
	}

	var prState: PullRequestState? {
		pullRequest?.state
	}

	var prProvider: PullRequestProvider? {
		pullRequest?.provider
	}

	/// The PR's own last commit. PRs are looked up by branch name, so a merged one says nothing about
	/// commits the branch has beyond this.
	var prHeadCommit: String? {
		pullRequest?.headCommit
	}

	/// What the changes panel compares the whole branch with.
	var reviewTarget: BranchReviewTarget {
		BranchReviewTarget(
			pullRequestTarget: openPullRequest?.targetBranch,
			configuredDefaultBranch: defaultBranch
		)
	}

	/// Whose discussions the changes panel shows.
	var reviewedPullRequest: ReviewedPullRequest? {
		openPullRequest.map {
			ReviewedPullRequest(url: $0.url, unresolvedDiscussionsCount: $0.unresolvedDiscussionsCount)
		}
	}

	var pipelineState: PipelineState? {
		pullRequest?.pipeline?.state
	}

	var pipelineUrl: String? {
		pullRequest?.pipeline?.url
	}

	/// Whether the pipeline is a merge train's rather than the MR's own; changes its badge.
	var pipelineIsMergeTrain: Bool {
		pullRequest?.pipeline?.isMergeTrain == true
	}

	/// The open MR's place on a GitLab merge train, shown in the pipeline badge's tooltip.
	var prMergeTrain: MergeTrainStatus? {
		openPullRequest?.mergeTrain
	}

	/// The open PR/MR's page while it conflicts with its target branch. Nil without conflicts, and
	/// while the host has not worked them out, as after every push.
	var prConflictsUrl: URL? {
		guard let openPullRequest, openPullRequest.hasConflicts == true else {
			return nil
		}

		return URL(string: openPullRequest.url)
	}

	/// Nil once merged or closed too: the discussions are no longer actionable.
	var prUnresolvedDiscussions: Int? {
		openPullRequest?.unresolvedDiscussionsCount
	}

	/// Nil once merged or closed too: there is nothing left to approve. `approvalSlot` narrows this
	/// further for drafts.
	var prApprovals: ApprovalStatus? {
		openPullRequest?.approvals
	}

	/// What the action bar's approval slot shows.
	///
	/// Draft PRs deliberately report `.draft` instead of their review state: nobody
	/// is expected to review yet, so an "awaiting review" icon would read as a
	/// missing sign-off rather than a change that is not ready to be looked at.
	///
	/// Nil while the fetch has not answered yet, and for merged/closed PRs, whose
	/// review state is no longer actionable.
	///
	/// Also nil when the project requires no approvals at all: every MR there is
	/// trivially signed off, so the slot would sit on every row saying nothing.
	/// Requested changes are the exception — a blocking review does not come from
	/// an approval rule, so it is real regardless of how many approvals are
	/// required, and it is the row's only sign that someone is holding the
	/// change up.
	var approvalSlot: ApprovalSlot? {
		switch prState {
		case .draft:
			.draft
		case .ready:
			if let prApprovals,
			   !prApprovals.requiresNoApprovals || prApprovals.decision == .changesRequested {
				.review(prApprovals)
			}
			else {
				nil
			}
		case .merged,
		     .closed,
		     .none:
			nil
		}
	}

	/// Tells the pull request menu how the folder stands. After every row action, and wherever the
	/// list writes into a row itself.
	mutating func updatePullRequestMenu() {
		let checkout = PullRequestMenuReducer.Checkout(
			branch: branchName,
			headCommit: headCommit,
			hasUncommittedChanges: unstagedChangesCount + stagedChangesCount > 0,
			isMergeInProgress: gitActionsMenu.isMergeInProgress,
			isOutdated: isStatusOutdated,
			isFolderMissing: isFolderMissing
		)
		if checkout != pullRequestMenu.checkout {
			pullRequestMenu.checkout = checkout
		}
	}
}
