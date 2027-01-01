/// A condition for starting Claude on one of the user's pull request commands by itself, on the
/// PRs/MRs that has been turned on for. A command can have several, which all have to be met.
public enum PullRequestTrigger: String, CaseIterable, Codable, Identifiable, Sendable {
	case conflicts
	case failedPipeline
	case unresolvedDiscussions
	case passedPipeline
	case changesRequested
	case approved
	case draft
	case ready

	public var id: Self { self }

	/// What has to be so, to follow "when" or "that".
	public var condition: String {
		switch self {
		case .conflicts: "it has conflicts"
		case .failedPipeline: "its pipeline failed"
		case .unresolvedDiscussions: "it has unresolved discussions"
		case .passedPipeline: "its pipeline passed"
		case .changesRequested: "a reviewer requested changes"
		case .approved: "it is approved"
		case .draft: "it is a draft"
		case .ready: "it is ready for review"
		}
	}

	/// The condition that is never met together with this one.
	var opposite: Self? {
		switch self {
		case .conflicts, .unresolvedDiscussions: nil
		case .failedPipeline: .passedPipeline
		case .passedPipeline: .failedPipeline
		case .changesRequested: .approved
		case .approved: .changesRequested
		case .draft: .ready
		case .ready: .draft
		}
	}
}

extension Set<PullRequestTrigger> {
	/// In the order they are named and stored in, whatever the order they were chosen in.
	public var ordered: [PullRequestTrigger] {
		PullRequestTrigger.allCases.filter(contains)
	}

	/// What all has to be so, to follow "when" or "that".
	public var condition: String {
		let conditions = ordered.map(\.condition)
		guard let last = conditions.last, conditions.count > 1 else {
			return conditions.first ?? ""
		}
		return conditions.dropLast().joined(separator: ", ") + " and " + last
	}

	/// Those that can be added: not there yet, and possible together with the ones that are.
	var addable: [PullRequestTrigger] {
		PullRequestTrigger.allCases.filter { trigger in
			!contains(trigger) && !(trigger.opposite.map(contains) ?? false)
		}
	}
}
