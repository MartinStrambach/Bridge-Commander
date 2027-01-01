/// When Claude is started on one of the user's pull request commands by itself, on the PRs/MRs
/// that has been turned on for.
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
}
