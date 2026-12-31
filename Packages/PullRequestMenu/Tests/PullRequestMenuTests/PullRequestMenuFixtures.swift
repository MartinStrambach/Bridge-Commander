import ComposableArchitecture
import Foundation
import GitHosting
@testable import PullRequestMenu

let prUrl = "https://github.com/owner/app/pull/7"

let autoMerge = AutoMerge(
	isOn: false,
	method: .squash,
	headCommit: "aaa",
	target: .gitHub(owner: "owner", pullRequestId: "PR_1")
)

func details(
	url: String = prUrl,
	state: PullRequestState = .ready,
	pipeline: PipelineState? = .failed,
	hasConflicts: Bool? = nil,
	discussions: Int? = nil,
	head: String = "aaa",
	autoMerge: AutoMerge? = autoMerge
) -> PullRequestDetails {
	PullRequestDetails(
		url: url,
		state: state,
		provider: .github,
		pipeline: pipeline.map { PipelineStatus(state: $0, url: url + "/checks") },
		unresolvedDiscussionsCount: discussions,
		hasConflicts: hasConflicts,
		headCommit: head,
		autoMerge: autoMerge
	)
}

/// The menu of a clean checkout of a PR whose checks have failed.
func menu(_ details: PullRequestDetails = details()) -> PullRequestMenuReducer.State {
	var menu = PullRequestMenuReducer.State(
		path: "/repos/app-fix",
		repositoryPath: "/repos/app",
		checkout: .init(branch: "fix", headCommit: "aaa")
	)
	menu.show(details, of: "fix")
	return menu
}

func fixes(
	_ kinds: Set<AutomaticFixKind> = [.failedPipeline],
	path: String = "/repos/app-fix"
) -> AutomaticFixes {
	AutomaticFixes(
		repositoryPath: "/repos/app",
		path: path,
		fixes: Dictionary(uniqueKeysWithValues: kinds.map { ($0, AutomaticFixes.Fix()) })
	)
}

extension PullRequestMenuReducer.State {
	/// Turned on without the question.
	func remembering(_ fixes: AutomaticFixes) -> Self {
		$automaticFixes.withLock { $0[prUrl] = fixes }
		return self
	}

	func fix(_ kind: AutomaticFixKind) -> AutomaticFixes.Fix? {
		automaticFixes[prUrl]?.fixes[kind]
	}
}
