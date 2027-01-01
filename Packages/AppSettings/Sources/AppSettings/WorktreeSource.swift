/// Where the create-worktree dialog takes the new worktree's branch from — its tabs.
public nonisolated enum WorktreeSource: String, CaseIterable, Codable, Equatable, Sendable {
	/// A typed branch name off a base branch, or an existing branch checked out as is.
	case branch
	/// A new branch named after a YouTrack ticket, off a base branch.
	case ticket
	/// A new branch named after a YouTrack ticket filed from the dialog itself, off a base branch.
	case newTicket
	/// An open PR/MR's own branch, checked out as is.
	case pullRequest

	/// The dialog's tabs in a group. Without a YouTrack instance there is nothing to search or file
	/// tickets in, so Ticket and New Ticket are not offered. The caller says whether there is one,
	/// since what counts as one is ToolsIntegration's to say (`YouTrackURLBuilder.normalizedBase`).
	public static func offered(hasYouTrack: Bool) -> [WorktreeSource] {
		hasYouTrack ? allCases : [.branch, .pullRequest]
	}

	public var title: String {
		switch self {
		case .branch: "Branch"
		case .ticket: "Ticket"
		case .newTicket: "New Ticket"
		case .pullRequest: "PR / MR"
		}
	}
}
