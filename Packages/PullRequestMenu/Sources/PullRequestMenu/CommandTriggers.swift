import AppSettings
import GitHosting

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
	fileprivate var problems: Self {
		filter(\.isProblem)
	}

	/// What meets each of them now; nil while not all of them are met.
	fileprivate func occurrences(in details: PullRequestDetails) -> [PullRequestTrigger: String]? {
		var occurrences: [PullRequestTrigger: String] = [:]
		for trigger in self {
			guard let occurrence = trigger.occurrence(in: details, besideConflicts: contains(.conflicts)) else {
				return nil
			}
			occurrences[trigger] = occurrence
		}
		return occurrences
	}
}

extension PullRequestTriggers {
	/// The problems in each alternative; nil when one has none. Only when all have is the command one
	/// that solves something, whose count of starts begins again once that is gone: with "its pipeline
	/// failed or it passed" it could otherwise go round for ever.
	var problems: PullRequestTriggers? {
		let problems = alternatives.map(\.problems)
		return problems.isEmpty || problems.contains([]) ? nil : PullRequestTriggers(alternatives: problems)
	}

	/// What meets each trigger of the alternatives that are met now; empty while none is.
	///
	/// They are met anew when any one of these is not what Claude was last started on.
	func occurrences(in details: PullRequestDetails) -> [PullRequestTrigger: String] {
		alternatives.compactMap { $0.occurrences(in: details) }
			.reduce(into: [:]) { $0.merge($1) { first, _ in first } }
	}

	/// Whether an alternative that is met now has conflicts in it.
	func isMetByConflicts(in details: PullRequestDetails) -> Bool {
		alternatives.contains { $0.contains(.conflicts) && $0.occurrences(in: details) != nil }
	}

	/// Whether an alternative has conflicts in it and nothing else that can still be missing.
	func startOnConflicts(in details: PullRequestDetails) -> Bool {
		alternatives.contains { alternative in
			alternative.contains(.conflicts) && alternative.allSatisfy {
				$0 == .conflicts || $0.occurrence(in: details, besideConflicts: true) != nil
			}
		}
	}
}

extension AutomaticFixes.Fix {
	/// What is remembered about a command, brought in line with the PR/MR just fetched. Stands as it
	/// is while the host does not know, as for conflicts after every push.
	mutating func update(_ command: AutomaticFixes.Command, for details: PullRequestDetails) {
		var command = command
		for (trigger, occurrence) in command.startedOn {
			if trigger.isOver(in: details) {
				command.startedOn[trigger] = nil
			}
			else if
				trigger == .unresolvedDiscussions, let count = details.unresolvedDiscussionsCount,
				let startedCount = Int(occurrence.trimmingPrefix("\(trigger.rawValue) ")), count < startedCount
			{
				// Some were resolved: only a new one is to start the command again.
				command.startedOn[trigger] = trigger.occurrence(in: details, besideConflicts: false)
			}
		}

		// Only the problems Claude was started on count: with "conflicts or a failed pipeline" there
		// mostly are no conflicts, which says nothing about a pipeline it cannot fix, and without any
		// pipeline that one never passes.
		let hadProblem = self.command?.startedOn.keys.contains(where: \.isProblem) == true
		if command.triggers.problems != nil, hadProblem, !command.startedOn.keys.contains(where: \.isProblem) {
			attempts = 0
		}
		self.command = command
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
