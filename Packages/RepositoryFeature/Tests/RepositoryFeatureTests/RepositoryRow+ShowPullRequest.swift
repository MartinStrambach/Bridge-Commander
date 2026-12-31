import GitHosting
import PullRequestMenu
@testable import RepositoryFeature

extension RepositoryRowReducer.State {
	/// As a fetch leaves the row that found `details` for `branch`, by default the row's own.
	mutating func showPullRequest(_ details: PullRequestDetails, of branch: String? = nil) {
		updatePullRequestMenu()
		pullRequestMenu.show(details, of: branch ?? branchName)
	}
}
