import Foundation
import Testing
@testable import GitHosting

@Suite("Auto-merge")
struct AutoMergeTests {
	// MARK: - GitHub

	private func gitHub(_ fields: String, repository: String = #""autoMergeAllowed": true, "viewerDefaultMergeMethod": "SQUASH""#) throws -> GitHubPullRequestResponse {
		let json = #"{"data": {"repository": {\#(repository), "pullRequests": {"nodes": [{"url": "https://github.com/o/r/pull/7", "id": "PR_1", "headRefOid": "aaa", \#(fields)}]}}}}"#
		return try JSONDecoder().decode(GitHubPullRequestResponse.self, from: Data(json.utf8))
	}

	@Test("GitHub: offered with the merge method the user last used")
	func gitHubOffered() throws {
		let autoMerge = try gitHub(#""state": "OPEN", "viewerCanEnableAutoMerge": true"#).autoMerge(owner: "o")
		#expect(autoMerge == AutoMerge(
			isOn: false,
			method: .squash,
			headCommit: "aaa",
			target: .gitHub(owner: "o", pullRequestId: "PR_1")
		))
	}

	@Test("GitHub: on with the method it was set to, and says when the account may not turn it off")
	func gitHubOn() throws {
		let on = #""state": "OPEN", "autoMergeRequest": {"mergeMethod": "REBASE"}, "viewerCanDisableAutoMerge": "#
		let mine = try #require(gitHub(on + "true").autoMerge(owner: "o"))
		#expect(mine.isOn)
		#expect(mine.method == .rebase)
		#expect(mine.unavailableReason == nil)
		#expect(try gitHub(on + "false").autoMerge(owner: "o")?.unavailableReason != nil)
	}

	@Test("GitHub: names why it is not offered")
	func gitHubReasons() throws {
		let off = #""autoMergeAllowed": false, "viewerDefaultMergeMethod": "MERGE""#
		let open = #""state": "OPEN", "viewerCanEnableAutoMerge": false"#
		#expect(try gitHub(open, repository: off).autoMerge(owner: "o")?.unavailableReason?.contains("settings") == true)
		#expect(try gitHub(open + #", "isDraft": true"#).autoMerge(owner: "o")?.unavailableReason == "It is a draft.")
		#expect(try gitHub(open).autoMerge(owner: "o")?.unavailableReason?.contains("ready to merge") == true)

		let queued = try #require(gitHub(open + #", "isInMergeQueue": true, "isMergeQueueEnabled": true"#).autoMerge(owner: "o"))
		#expect(queued.isOn)
		#expect(queued.method == .mergeQueue)
		#expect(queued.unavailableReason != nil)
	}

	@Test("a merged PR has none")
	func merged() throws {
		#expect(try gitHub(#""state": "MERGED""#).autoMerge(owner: "o") == nil)
		#expect(try gitLab(#""state": "merged", "autoMergeEnabled": false"#)?.autoMerge(projectPath: "g/p") == nil)
	}

	@Test("GitHub: checks become a pipeline and a conflict is reported")
	func gitHubChecks() throws {
		let failed = try #require(gitHub(#""state": "OPEN", "mergeable": "CONFLICTING", "statusCheckRollup": {"state": "FAILURE"}"#).pullRequest)
		#expect(failed.pipelineStatus == PipelineStatus(state: .failed, url: "https://github.com/o/r/pull/7/checks"))
		#expect(failed.hasConflicts == true)

		let unknown = try #require(gitHub(#""state": "OPEN", "mergeable": "UNKNOWN", "statusCheckRollup": null"#).pullRequest)
		#expect(unknown.pipelineStatus == nil)
		#expect(unknown.hasConflicts == nil)
		#expect(try gitHub(#""state": "OPEN", "mergeable": "MERGEABLE""#).pullRequest?.hasConflicts == false)
	}

	@Test("GitHub: every rollup state", arguments: [
		("SUCCESS", PipelineState.success), ("FAILURE", .failed), ("ERROR", .failed), ("PENDING", .running), ("EXPECTED", .pending),
	])
	func rollup(name: String, state: PipelineState) {
		#expect(PipelineState(gitHubRollup: name) == state)
		#expect(PipelineState(gitHubRollup: "SOMETHING_NEW") == nil)
	}

	@Test("GitHub: a refusal of the checks costs only them; one that takes the PR along is asked again without")
	func refusedFields() throws {
		let forbidden = #""errors": [{"type": "FORBIDDEN", "message": "Resource not accessible by personal access token"}]"#
		let pullRequest = #"{"url": "https://github.com/o/r/pull/7", "state": "OPEN", "statusCheckRollup": null}"#
		func isLost(nodes: String, errors: String = forbidden) -> Bool {
			let json = #"{"data": {"repository": {"pullRequests": {"nodes": [\#(nodes)]}}}, \#(errors)}"#
			return GitHubPullRequestResponse.isLostToRefusal(Data(json.utf8))
		}

		#expect(!isLost(nodes: pullRequest))
		#expect(isLost(nodes: "null"))
		#expect(isLost(nodes: "null", errors: #""errors": [{"type": "INSUFFICIENT_SCOPES", "message": "Your token has not been granted the required scopes"}]"#))
		#expect(!isLost(nodes: "null", errors: #""errors": [{"type": "RATE_LIMITED", "message": "API rate limit exceeded"}]"#))
		#expect(GitHubPullRequestResponse.isLostToRefusal(Data(#"{"data": {"repository": null}, \#(forbidden)}"#.utf8)))
		#expect(!isLost(nodes: "", errors: #""extensions": {}"#))

		let request = GitHubService.pullRequestRequest(owner: "o", repo: "r", branch: "b", withMergeState: false)
		#expect(try variables(request) == ["owner": "o", "name": "r", "branch": "b", "mergeState": false])
	}

	// MARK: - GitLab

	private func gitLab(_ fields: String) throws -> GitLabMergeRequestResponse.MergeRequest? {
		let json = #"{"data": {"project": {"mergeRequests": {"nodes": [{"webUrl": "https://gitlab.com/g/p/-/merge_requests/7", "iid": "7", "diffHeadSha": "aaa", \#(fields)}]}}}}"#
		return try JSONDecoder().decode(GitLabMergeRequestResponse.self, from: Data(json.utf8)).mergeRequest
	}

	@Test("GitLab: takes the first strategy it can name, and keeps the MR's squash")
	func gitLabOffered() throws {
		let autoMerge = try gitLab("""
		"state": "opened", "autoMergeEnabled": false, "squashOnMerge": true, "userPermissions": {"canMerge": true},
		"availableAutoMergeStrategies": ["something_new", "merge_when_checks_pass"]
		""")?.autoMerge(projectPath: "g/p")
		#expect(autoMerge == AutoMerge(
			isOn: false,
			method: .squash,
			headCommit: "aaa",
			target: .gitLab(projectPath: "g/p", iid: "7", strategy: "MERGE_WHEN_CHECKS_PASS", squash: true)
		))
	}

	@Test("GitLab: a merge train, no strategy and no permission")
	func gitLabStates() throws {
		let train = try #require(gitLab(
			#""state": "opened", "autoMergeEnabled": true, "autoMergeStrategy": "merge_train", "userPermissions": {"canMerge": true}"#
		)?.autoMerge(projectPath: "g/p"))
		#expect(train.isOn)
		#expect(train.method == .mergeTrain)
		#expect(train.unavailableReason == nil)

		let ready = #""state": "opened", "autoMergeEnabled": false, "availableAutoMergeStrategies": [], "userPermissions": "#
		#expect(try gitLab(ready + #"{"canMerge": true}"#)?.autoMerge(projectPath: "g/p")?.unavailableReason?.contains("ready") == true)
		#expect(try gitLab(ready + #"{"canMerge": false}"#)?.autoMerge(projectPath: "g/p")?.unavailableReason?.contains("account") == true)
	}

	// MARK: - Requests

	private func variables(_ request: OpenPullRequestsRequest) throws -> NSDictionary? {
		let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any]
		return json?["variables"] as? NSDictionary
	}

	@Test("turning it on names the commit it was fetched at")
	func requestsNameTheCommit() throws {
		let gitHub = GitHubService.autoMergeRequest(true, pullRequestId: "PR_1", method: .squash, headCommit: "aaa")
		#expect(gitHub.query.contains("enablePullRequestAutoMerge"))
		#expect(try variables(gitHub) == ["id": "PR_1", "method": "SQUASH", "head": "aaa"])

		let off = GitHubService.autoMergeRequest(false, pullRequestId: "PR_1", method: .squash, headCommit: "aaa")
		#expect(off.query.contains("disablePullRequestAutoMerge"))
		#expect(try variables(off) == ["id": "PR_1"])

		let gitLab = GitLabService.autoMergeRequest(
			projectPath: "g/p", iid: "7", strategy: "MERGE_WHEN_CHECKS_PASS", squash: true, headCommit: "aaa"
		)
		#expect(try variables(gitLab) == [
			"path": "g/p", "iid": "7", "sha": "aaa", "strategy": "MERGE_WHEN_CHECKS_PASS", "squash": true,
		])
	}

	@Test("the project stays one component of the REST address, also with more appended")
	func mergeRequestURL() {
		let url = GitLabService.mergeRequestURL(projectPath: "g/sub group/p?x", iid: "7")
		#expect(
			url?.appending(component: "cancel_auto_merge").absoluteString
				== "https://gitlab.com/api/v4/projects/g%2Fsub%20group%2Fp%3Fx/merge_requests/7/cancel_auto_merge"
		)
	}

	// MARK: - Answers

	@Test("only an answer without errors counts as done")
	func answers() throws {
		func check(_ json: String) throws { try AutoMergeMutationResponse.check(Data(json.utf8)) }

		try check(#"{"data": {"change": {"clientMutationId": null}}}"#)
		try check(#"{"data": {"change": {"errors": []}}}"#)
		for refused in [
			#"{"data": {"change": null}, "errors": [{"type": "UNPROCESSABLE", "message": "Pull request is in clean status"}]}"#,
			#"{"data": {"change": {"errors": ["Pull request is in clean status"]}}}"#,
		] {
			let error = #expect(throws: GitHostingError.self) { try check(refused) }
			guard case let .refused(reason) = error else {
				Issue.record("expected a refusal, got \(String(describing: error))")
				continue
			}
			#expect(reason == "Pull request is in clean status")
			#expect(GitHostingError.autoMergeFailureMessage(for: GitHostingError.refused(reason: reason), provider: .github).contains(reason))
		}
		#expect(throws: GitHostingError.self) { try check(#"{"data": {"change": null}}"#) }
		#expect(throws: (any Error).self) { try check("<html>") }
	}
}
