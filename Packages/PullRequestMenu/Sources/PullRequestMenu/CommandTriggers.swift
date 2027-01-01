import GitHosting
import Settings

// When the triggers' conditions are met by what the host says about a PR/MR, and when they are met
// anew.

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
	///
	/// - Parameter besideConflicts: Whether the command needs conflicts too.
	fileprivate func occurrence(in details: PullRequestDetails, besideConflicts: Bool) -> String? {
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
			// merging, and so not while there are conflicts or it is still looking for them. A command
			// that needs both would never run, so it takes GitLab's word.
			details.approvals?.isGivenBySomeone == true
				&& (details.provider != .gitlab || details.hasConflicts == false || besideConflicts) ? rawValue : nil
		case .draft:
			details.state == .draft ? rawValue : nil
		case .ready:
			details.state == .ready ? rawValue : nil
		}
	}

	/// Whether the host says that the condition is not met, rather than not knowing.
	fileprivate func isOver(in details: PullRequestDetails) -> Bool {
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

extension Set<PullRequestTrigger> {
	/// See `PullRequestTrigger.isProblem`.
	var problems: Self {
		filter(\.isProblem)
	}

	/// Names what the PR/MR has now, as `DueFix.occurrence`; nil while not all the conditions are
	/// met. Each has a line, so that they are met anew when any one of them is.
	func occurrence(in details: PullRequestDetails) -> String? {
		let occurrences = ordered.compactMap { $0.occurrence(in: details, besideConflicts: contains(.conflicts)) }
		return isEmpty || occurrences.count < count ? nil : occurrences.joined(separator: "\n")
	}

	/// Whether conflicts are among them and the only condition that can still be missing.
	func startOnConflicts(in details: PullRequestDetails) -> Bool {
		contains(.conflicts) && allSatisfy {
			$0 == .conflicts || $0.occurrence(in: details, besideConflicts: true) != nil
		}
	}

	/// What is remembered about a command, brought in line with the PR/MR just fetched. Stands as it
	/// is while the host does not know, as for conflicts after every push.
	func updated(_ fix: AutomaticFixes.Fix, for details: PullRequestDetails) -> AutomaticFixes.Fix {
		var fix = fix
		let over = filter { $0.isOver(in: details) }
		if over.isEmpty {
			fix.startedFor = fix.startedFor.map { lowered($0, for: details) }
		}
		else {
			fix.startedFor = nil
		}
		if !over.problems.isEmpty {
			fix.attempts = 0
		}
		return fix
	}

	/// `occurrence` with no more discussions than there are still: when some were resolved, only a
	/// new one is to start the command again.
	private func lowered(_ occurrence: String, for details: PullRequestDetails) -> String {
		let prefix = "\(PullRequestTrigger.unresolvedDiscussions.rawValue) "
		guard contains(.unresolvedDiscussions), let count = details.unresolvedDiscussionsCount else {
			return occurrence
		}

		return occurrence.split(separator: "\n", omittingEmptySubsequences: false)
			.map { line in
				guard line.hasPrefix(prefix), let started = Int(line.dropFirst(prefix.count)), count < started else {
					return String(line)
				}
				return "\(prefix)\(count)"
			}
			.joined(separator: "\n")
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
