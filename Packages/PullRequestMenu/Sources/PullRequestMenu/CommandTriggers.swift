import GitHosting
import Settings

// When a trigger's condition is met by what the host says about a PR/MR, and when it is met anew.

extension PullRequestTrigger {
	/// Whether its being gone shows that the command worked, so that the count of tries starts again.
	/// With the others a command could go round for ever: one that pushes brings about the next
	/// passed pipeline itself, and a review bot answers every push with a new discussion.
	var isProblem: Bool {
		switch self {
		case .conflicts, .failedPipeline: true
		case .unresolvedDiscussions, .passedPipeline, .changesRequested, .approved, .draft, .ready: false
		}
	}

	/// Names what the PR/MR has now, as `DueFix.occurrence`; nil while the condition is not met.
	///
	/// The states a person puts a PR/MR in are named without the commit: they outlast a push, which
	/// would otherwise start the command again. They are met anew once the PR/MR has left them.
	func occurrence(in details: PullRequestDetails) -> String? {
		switch self {
		case .conflicts:
			details.conflictsOccurrence.map { "\(rawValue) \($0)" }
		case .failedPipeline:
			details.failedPipelineOccurrence.map { "\(rawValue) \($0)" }
		case .unresolvedDiscussions:
			details.unresolvedDiscussionsCount.flatMap { $0 > 0 ? "\(rawValue) \($0)" : nil }
		case .passedPipeline:
			// Not the pipeline's address: GitLab can run several for one commit.
			details.pipeline?.state == .success ? "\(rawValue) \(details.headCommit ?? "")" : nil
		case .changesRequested:
			details.approvals?.decision == .changesRequested ? rawValue : nil
		case .approved:
			// GitLab can call an MR approved whose requested changes it names only as a reason for not
			// merging, and so not while there are conflicts or it is still looking for them.
			details.approvals?.isGivenBySomeone == true
				&& (details.provider != .gitlab || details.hasConflicts == false) ? rawValue : nil
		case .draft:
			details.state == .draft ? rawValue : nil
		case .ready:
			details.state == .ready ? rawValue : nil
		}
	}

	/// What is remembered about a command, brought in line with the PR/MR just fetched. Stands as it
	/// is while the host does not know, as for conflicts after every push.
	func updated(_ fix: AutomaticFixes.Fix, for details: PullRequestDetails) -> AutomaticFixes.Fix {
		var fix = fix
		if isOver(in: details) {
			fix.startedFor = nil
			if isProblem {
				fix.attempts = 0
			}
		}
		else if
			self == .unresolvedDiscussions, let count = details.unresolvedDiscussionsCount,
			let startedCount = fix.startedFor.flatMap({ Int($0.trimmingPrefix("\(rawValue) ")) }),
			count < startedCount
		{
			// Some were resolved: only a new one is to start the command again.
			fix.startedFor = occurrence(in: details)
		}
		return fix
	}

	/// Whether the host says that the condition is not met, rather than not knowing.
	private func isOver(in details: PullRequestDetails) -> Bool {
		switch self {
		case .conflicts: details.hasConflicts == false
		case .failedPipeline: details.pipeline?.state == .success
		case .unresolvedDiscussions: details.unresolvedDiscussionsCount == 0
		// Each commit is an occurrence of its own.
		case .passedPipeline: false
		// GitLab can name one reason only for not merging, and names conflicts, or that it is still
		// looking for them, before requested changes.
		case .changesRequested:
			details.hasConflicts == false && details.approvals.map { $0.decision != .changesRequested } ?? false
		case .approved: details.approvals.map { !$0.isGivenBySomeone } ?? false
		case .draft: details.state == .ready
		case .ready: details.state == .draft
		}
	}
}

extension PullRequestDetails {
	/// Names the conflicts it has; nil without any.
	var conflictsOccurrence: String? {
		// Not the target's commit: a target that moves on would start another Claude on conflicts
		// the last one could not resolve.
		hasConflicts == true ? headCommit ?? "" : nil
	}

	/// Names the failure it has; nil without one.
	var failedPipelineOccurrence: String? {
		// The commit too, since GitHub's address for the checks is the same for every commit.
		pipeline?.state == .failed ? "\(headCommit ?? "") \(pipeline?.url ?? "")" : nil
	}
}

private extension ApprovalStatus {
	/// GitLab calls an MR that needs no approval approved from the start.
	var isGivenBySomeone: Bool {
		decision == .approved && !(requiresNoApprovals && approvedBy.isEmpty)
	}
}
