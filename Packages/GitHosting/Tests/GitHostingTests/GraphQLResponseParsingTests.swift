import Foundation
import Testing
@testable import GitHosting

@Suite("GitLab MR GraphQL response")
struct GitLabMergeRequestResponseTests {
	private func decode(_ json: String) throws -> GitLabMergeRequestResponse {
		try JSONDecoder().decode(GitLabMergeRequestResponse.self, from: Data(json.utf8))
	}

	private func node(_ fields: String) -> String {
		#"{"data": {"project": {"mergeRequests": {"nodes": [{"webUrl": "https://gitlab.com/g/p/-/merge_requests/7", \#(fields)}]}}}}"#
	}

	@Test("parses a full merge request")
	func fullMergeRequest() throws {
		let json = node("""
		"state": "opened",
		"draft": false,
		"resolvableDiscussionsCount": 5,
		"resolvedDiscussionsCount": 3,
		"headPipeline": {"status": "SUCCESS", "path": "/g/p/-/pipelines/42"}
		""")
		let mergeRequest = try #require(decode(json).mergeRequest)
		#expect(mergeRequest.webUrl == "https://gitlab.com/g/p/-/merge_requests/7")
		#expect(mergeRequest.mappedState == .ready)
		#expect(mergeRequest.unresolvedCount == 2)
		#expect(mergeRequest.pipelineStatus == PipelineStatus(
			state: .success,
			url: "https://gitlab.com/g/p/-/pipelines/42"
		))
	}

	@Test("maps MR states, treating locked as open")
	func stateMapping() throws {
		#expect(try decode(node(#""state": "merged""#)).mergeRequest?.mappedState == .merged)
		#expect(try decode(node(#""state": "closed""#)).mergeRequest?.mappedState == .closed)
		#expect(try decode(node(#""state": "locked""#)).mergeRequest?.mappedState == .ready)
		#expect(try decode(node(#""state": "opened", "draft": true"#)).mergeRequest?.mappedState == .draft)
	}

	@Test("carries the MR's own last commit, not the one it was merged as")
	func headCommit() throws {
		let json = node(#""state": "merged", "diffHeadSha": "aaa", "mergeCommitSha": "bbb""#)
		#expect(try decode(json).mergeRequest?.diffHeadSha == "aaa")
		#expect(try decode(node(#""state": "merged""#)).mergeRequest?.diffHeadSha == nil)
	}

	@Test("carries the branch the MR targets")
	func targetBranch() throws {
		#expect(try decode(node(#""state": "opened", "targetBranch": "develop""#)).mergeRequest?.targetBranch == "develop")
		#expect(try decode(node(#""state": "opened""#)).mergeRequest?.targetBranch == nil)
	}

	@Test("clamps resolved exceeding resolvable to zero")
	func clampsNegativeCount() throws {
		let json = node(#""state": "opened", "resolvableDiscussionsCount": 1, "resolvedDiscussionsCount": 2"#)
		#expect(try decode(json).mergeRequest?.unresolvedCount == 0)
	}

	@Test("missing counts report unknown")
	func missingCounts() throws {
		#expect(try decode(node(#""state": "opened""#)).mergeRequest?.unresolvedCount == nil)
	}

	@Test("maps uppercase multi-word pipeline status")
	func pipelineStatusMapping() throws {
		let json = node(
			#""state": "opened", "headPipeline": {"status": "WAITING_FOR_RESOURCE", "path": "/g/p/-/pipelines/1"}"#
		)
		#expect(try decode(json).mergeRequest?.pipelineStatus?.state == .waitingForResource)
	}

	@Test("missing, unknown-status, or pathless pipeline reports none")
	func missingPipeline() throws {
		#expect(try decode(node(#""state": "opened""#)).mergeRequest?.pipelineStatus == nil)
		#expect(
			try decode(node(#""state": "opened", "headPipeline": {"status": "BOGUS", "path": "/p"}"#))
				.mergeRequest?.pipelineStatus == nil
		)
		#expect(
			try decode(node(#""state": "opened", "headPipeline": {"status": "SUCCESS"}"#))
				.mergeRequest?.pipelineStatus == nil
		)
	}

	@Test("marks a merge train pipeline, and only that one")
	func mergeTrainPipeline() throws {
		func isMergeTrain(_ eventType: String) throws -> Bool? {
			try decode(node(
				#""state": "opened", "headPipeline": {"status": "RUNNING", "path": "/p", "mergeRequestEventType": "\#(eventType)"}"#
			)).mergeRequest?.pipelineStatus?.isMergeTrain
		}
		#expect(try isMergeTrain("MERGE_TRAIN") == true)
		#expect(try isMergeTrain("MERGED_RESULT") == false)
		#expect(try isMergeTrain("DETACHED") == false)
		#expect(
			try decode(node(#""state": "opened", "headPipeline": {"status": "RUNNING", "path": "/p"}"#))
				.mergeRequest?.pipelineStatus?.isMergeTrain == false
		)
	}

	@Test("reads the merge train state from the auto-merge strategy")
	func mergeTrainStatus() throws {
		func status(_ fields: String) throws -> MergeTrainStatus? {
			try decode(node(fields)).mergeRequest?.mergeTrainStatus
		}
		#expect(
			try status(#""state": "opened", "autoMergeEnabled": true, "autoMergeStrategy": "MERGE_TRAIN""#)
				== .onTrain(position: nil)
		)
		#expect(
			try status(
				#""state": "opened", "autoMergeEnabled": true, "autoMergeStrategy": "ADD_TO_MERGE_TRAIN_WHEN_CHECKS_PASS""#
			) == .waitingToJoin
		)
		#expect(
			try status(#""state": "opened", "autoMergeEnabled": true, "autoMergeStrategy": "MERGE_WHEN_CHECKS_PASS""#)
				== nil
		)
		#expect(try status(#""state": "opened", "autoMergeEnabled": false, "autoMergeStrategy": null"#) == nil)
		#expect(try status(#""state": "opened", "autoMergeEnabled": false, "autoMergeStrategy": "MERGE_TRAIN""#) == nil)
		#expect(try status(#""state": "merged", "autoMergeEnabled": true, "autoMergeStrategy": "MERGE_TRAIN""#) == nil)
	}

	@Test("detects conflicts from the flag or the detailed merge status")
	func conflicts() throws {
		#expect(try decode(node(#""state": "opened", "conflicts": true"#)).mergeRequest?.hasConflicts == true)
		#expect(
			try decode(node(#""state": "opened", "detailedMergeStatus": "CONFLICT""#)).mergeRequest?.hasConflicts == true
		)
		#expect(
			try decode(node(#""state": "opened", "conflicts": false, "detailedMergeStatus": "MERGEABLE""#))
				.mergeRequest?.hasConflicts == false
		)
		let unreported = try #require(decode(node(#""state": "opened""#)).mergeRequest)
		#expect(unreported.hasConflicts == nil)
	}

	@Test("while GitLab works the conflicts out, they are unknown rather than gone", arguments: [
		"UNCHECKED", "CHECKING", "PREPARING",
	])
	func conflictsUnknown(status: String) throws {
		let mergeRequest = try #require(
			decode(node(#""state": "opened", "conflicts": false, "detailedMergeStatus": "\#(status)""#)).mergeRequest
		)
		#expect(mergeRequest.hasConflicts == nil)
		#expect(mergeRequest.needsConflictCheck == (status == "UNCHECKED"))
	}

	@Test("missing MR or project reports none")
	func missingMergeRequest() throws {
		#expect(try decode(#"{"data": {"project": {"mergeRequests": {"nodes": []}}}}"#).mergeRequest == nil)
		#expect(try decode(#"{"data": {"project": null}}"#).mergeRequest == nil)
		#expect(try decode(#"{"data": null}"#).mergeRequest == nil)
	}

	// MARK: - Approvals

	@Test("a satisfied MR reports approved with its approvers")
	func approved() throws {
		let json = node("""
		"state": "opened",
		"approved": true,
		"approvalsRequired": 2,
		"approvedBy": {"nodes": [
			{"username": "aberg", "name": "Astrid Berg", "avatarUrl": "/uploads/-/system/user/avatar/1/a.png"},
			{"username": "cdupont", "name": "Camille Dupont", "avatarUrl": "https://secure.gravatar.com/avatar/c"}
		]}
		""")
		let approvals = try #require(decode(json).mergeRequest?.approvalStatus)
		#expect(approvals.decision == .approved)
		#expect(approvals.approvalsRequired == 2)
		#expect(approvals.approvedBy.map(\.username) == ["aberg", "cdupont"])
		#expect(approvals.approvedBy[0].displayName == "Astrid Berg")
		// Instance-relative avatars are made absolute, Gravatar URLs are left alone.
		#expect(approvals.approvedBy[0].avatarURL == "https://gitlab.com/uploads/-/system/user/avatar/1/a.png")
		#expect(approvals.approvedBy[1].avatarURL == "https://secure.gravatar.com/avatar/c")
	}

	@Test("a blocking reviewer outranks a satisfied approval rule")
	func changesRequestedOutranksApproved() throws {
		let json = node("""
		"state": "opened",
		"approved": true,
		"approvedBy": {"nodes": [{"username": "aberg", "name": "Astrid Berg", "avatarUrl": null}]},
		"reviewers": {"nodes": [
			{"username": "rmehta", "name": "Rohan Mehta", "avatarUrl": null,
			 "mergeRequestInteraction": {"reviewState": "REQUESTED_CHANGES"}}
		]}
		""")
		let approvals = try #require(decode(json).mergeRequest?.approvalStatus)
		#expect(approvals.decision == .changesRequested)
		#expect(approvals.changesRequestedBy.map(\.username) == ["rmehta"])
		// The approval is still reported, it just does not drive the decision.
		#expect(approvals.approvedBy.map(\.username) == ["aberg"])
	}

	@Test("detailedMergeStatus reports requested changes when no reviewer is listed")
	func changesRequestedWithoutReviewers() throws {
		// Taken from a real blocked MR: GitLab keeps the blocking review after the
		// reviewer is unassigned, so `reviewers` comes back empty while the merge
		// status still says REQUESTED_CHANGES. Scanning reviewers alone read this
		// as merely awaiting review.
		let json = node("""
		"state": "opened",
		"draft": false,
		"approved": false,
		"approvalsRequired": 2,
		"approvalsLeft": 2,
		"groupedApprovalsRequired": 2,
		"groupedApprovalsLeft": 2,
		"detailedMergeStatus": "REQUESTED_CHANGES",
		"approvedBy": {"nodes": []},
		"reviewers": {"nodes": []}
		""")
		let approvals = try #require(decode(json).mergeRequest?.approvalStatus)
		#expect(approvals.decision == .changesRequested)
		// Nobody can be named, which is fine — the verdict does not depend on it.
		#expect(approvals.changesRequestedBy.isEmpty)
	}

	@Test("a requested change outranks a merge status that reports another blocker")
	func reviewerChangesRequestedSurvivesOtherMergeStatus() throws {
		// detailedMergeStatus reports one reason by precedence, so a conflict can
		// mask the requested change; the reviewer scan is what catches it.
		let json = node("""
		"state": "opened",
		"approved": false,
		"detailedMergeStatus": "CONFLICT",
		"reviewers": {"nodes": [
			{"username": "rmehta", "name": "Rohan Mehta", "avatarUrl": null,
			 "mergeRequestInteraction": {"reviewState": "REQUESTED_CHANGES"}}
		]}
		""")
		let approvals = try #require(decode(json).mergeRequest?.approvalStatus)
		#expect(approvals.decision == .changesRequested)
		#expect(approvals.changesRequestedBy.map(\.username) == ["rmehta"])
	}

	@Test("an unblocked merge status leaves the verdict to the approvals")
	func mergeableStatusDoesNotBlock() throws {
		let json = node("""
		"state": "opened",
		"approved": true,
		"detailedMergeStatus": "MERGEABLE",
		"approvedBy": {"nodes": [{"username": "aberg", "name": "Astrid Berg", "avatarUrl": null}]}
		""")
		#expect(try decode(json).mergeRequest?.approvalStatus.decision == .approved)
	}

	@Test("an unapproved MR awaits review")
	func reviewRequired() throws {
		let json = node("""
		"state": "opened",
		"approved": false,
		"reviewers": {"nodes": [
			{"username": "rmehta", "name": "Rohan Mehta", "avatarUrl": null,
			 "mergeRequestInteraction": {"reviewState": "UNREVIEWED"}}
		]}
		""")
		let approvals = try #require(decode(json).mergeRequest?.approvalStatus)
		#expect(approvals.decision == .reviewRequired)
		#expect(approvals.approvedBy.isEmpty)
		#expect(approvals.changesRequestedBy.isEmpty)
	}

	@Test("a project with no approval rule reports zero required, not an unknown count")
	func noApprovalRules() throws {
		// The zero has to survive parsing: it is what tells the row there is no
		// sign-off to wait for, so it can hide the approval slot entirely.
		let status = try #require(
			decode(node(#""state": "opened", "approvalsRequired": 0, "approvalsLeft": 0"#)).mergeRequest?.approvalStatus
		)
		#expect(status.approvalsRequired == 0)
		#expect(status.requiresNoApprovals)
		// No denominator to draw from a 0 of 0.
		#expect(status.approvalsSatisfied == nil)
	}

	@Test("an omitted required count stays unknown")
	func missingApprovalCount() throws {
		let status = try #require(decode(node(#""state": "opened""#)).mergeRequest?.approvalStatus)
		#expect(status.approvalsRequired == nil)
		#expect(!status.requiresNoApprovals)
	}

	@Test("prefers the grouped counts, so one reviewer covering several rules counts once")
	func prefersGroupedCounts() throws {
		// The ungrouped pair counts every rule separately, so an MR that two people
		// have fully covered still reads as "2 of 8". The grouped pair collapses
		// rules sharing a section and approvers, which is what the UI should show.
		let json = node("""
		"state": "opened",
		"approved": true,
		"approvalsRequired": 8,
		"approvalsLeft": 6,
		"groupedApprovalsRequired": 2,
		"groupedApprovalsLeft": 0,
		"approvedBy": {"nodes": [
			{"username": "aberg", "name": "Astrid Berg", "avatarUrl": null},
			{"username": "cdupont", "name": "Camille Dupont", "avatarUrl": null}
		]}
		""")
		let approvals = try #require(decode(json).mergeRequest?.approvalStatus)
		#expect(approvals.decision == .approved)
		#expect(approvals.approvalsRequired == 2)
		#expect(approvals.approvalsLeft == 0)
		#expect(approvals.approvalsSatisfied == 2)
	}

	@Test("falls back to the ungrouped counts when grouped ones are absent")
	func fallsBackToUngroupedCounts() throws {
		let json = node("""
		"state": "opened",
		"approved": false,
		"approvalsRequired": 3,
		"approvalsLeft": 1
		""")
		let approvals = try #require(decode(json).mergeRequest?.approvalStatus)
		#expect(approvals.approvalsRequired == 3)
		#expect(approvals.approvalsSatisfied == 2)
	}

	@Test("a user without a name falls back to the username")
	func missingDisplayName() throws {
		let json = node("""
		"state": "opened",
		"approved": true,
		"approvedBy": {"nodes": [{"username": "aberg", "name": null, "avatarUrl": null}]}
		""")
		#expect(try #require(decode(json).mergeRequest?.approvalStatus).approvedBy[0].displayName == "aberg")
	}
}

@Suite("GitLab merge train car GraphQL response")
struct GitLabMergeTrainCarResponseTests {
	private func decode(_ json: String) throws -> GitLabMergeTrainCarResponse {
		try JSONDecoder().decode(GitLabMergeTrainCarResponse.self, from: Data(json.utf8))
	}

	@Test("reports the position from 1 and the car's pipeline")
	func car() throws {
		let car = try #require(decode(#"""
		{"data": {"project": {"mergeRequest": {"mergeTrainCar": {"index": 1, "pipeline": {
			"status": "RUNNING", "path": "/g/p/-/pipelines/9", "mergeRequestEventType": "MERGE_TRAIN"
		}}}}}}
		"""#).car)
		#expect(car.position == 2)
		#expect(car.pipelineStatus == PipelineStatus(
			state: .running,
			url: "https://gitlab.com/g/p/-/pipelines/9",
			isMergeTrain: true
		))
	}

	@Test("an inactive car has no position; a missing car or MR reports none")
	func missingCar() throws {
		let inactive = try #require(
			decode(#"{"data": {"project": {"mergeRequest": {"mergeTrainCar": {"index": null, "pipeline": null}}}}}"#).car
		)
		#expect(inactive.position == nil)
		#expect(inactive.pipelineStatus == nil)
		#expect(try decode(#"{"data": {"project": {"mergeRequest": {"mergeTrainCar": null}}}}"#).car == nil)
		#expect(try decode(#"{"data": {"project": {"mergeRequest": null}}}"#).car == nil)
		#expect(try decode(#"{"errors": [{"message": "Field 'mergeTrainCar' doesn't exist"}]}"#).car == nil)
	}
}

@Suite("GitHub PR GraphQL response")
struct GitHubPullRequestResponseTests {
	private func decode(_ json: String) throws -> GitHubPullRequestResponse {
		try JSONDecoder().decode(GitHubPullRequestResponse.self, from: Data(json.utf8))
	}

	private func node(_ fields: String) -> String {
		#"{"data": {"repository": {"pullRequests": {"nodes": [{"url": "https://github.com/o/r/pull/7", \#(fields)}]}}}}"#
	}

	@Test("carries the PR's own last commit")
	func headCommit() throws {
		#expect(try decode(node(#""state": "MERGED", "headRefOid": "aaa""#)).pullRequest?.headRefOid == "aaa")
		#expect(try decode(node(#""state": "MERGED""#)).pullRequest?.headRefOid == nil)
	}

	@Test("carries the branch the PR targets, which the query asks for with any token", arguments: [true, false])
	func targetBranch(withMergeState: Bool) throws {
		#expect(try decode(node(#""state": "OPEN", "baseRefName": "develop""#)).pullRequest?.baseRefName == "develop")
		#expect(try decode(node(#""state": "OPEN""#)).pullRequest?.baseRefName == nil)
		let request = GitHubService.pullRequestRequest(owner: "o", repo: "r", branch: "b", withMergeState: withMergeState)
		#expect(request.query.contains("baseRefName"))
	}

	@Test("parses a full pull request")
	func fullPullRequest() throws {
		let json = node("""
		"state": "OPEN",
		"isDraft": false,
		"reviewThreads": {"nodes": [
			{"isResolved": false},
			{"isResolved": true},
			{"isResolved": false}
		]}
		""")
		let pullRequest = try #require(decode(json).pullRequest)
		#expect(pullRequest.url == "https://github.com/o/r/pull/7")
		#expect(pullRequest.mappedState == .ready)
		#expect(pullRequest.unresolvedCount == 2)
	}

	@Test("maps PR states")
	func stateMapping() throws {
		#expect(try decode(node(#""state": "MERGED""#)).pullRequest?.mappedState == .merged)
		#expect(try decode(node(#""state": "CLOSED""#)).pullRequest?.mappedState == .closed)
		#expect(try decode(node(#""state": "OPEN", "isDraft": true"#)).pullRequest?.mappedState == .draft)
	}

	@Test("PR without threads reports zero, missing threads report unknown")
	func threadCounts() throws {
		#expect(try decode(node(#""state": "OPEN", "reviewThreads": {"nodes": []}"#)).pullRequest?.unresolvedCount == 0)
		#expect(try decode(node(#""state": "OPEN""#)).pullRequest?.unresolvedCount == nil)
	}

	@Test("missing PR or repository reports none")
	func missingPullRequest() throws {
		#expect(try decode(#"{"data": {"repository": {"pullRequests": {"nodes": []}}}}"#).pullRequest == nil)
		#expect(try decode(#"{"data": {"repository": null}}"#).pullRequest == nil)
		#expect(try decode(#"{"data": null}"#).pullRequest == nil)
	}

	// MARK: - Approvals

	@Test("reviewDecision drives the decision when present")
	func reviewDecisionIsAuthoritative() throws {
		let json = node("""
		"state": "OPEN",
		"reviewDecision": "APPROVED",
		"latestOpinionatedReviews": {"nodes": [
			{"state": "APPROVED", "author": {"login": "aberg", "name": "Astrid Berg",
			 "avatarUrl": "https://avatars.githubusercontent.com/u/1"}}
		]}
		""")
		let approvals = try #require(decode(json).pullRequest?.approvalStatus)
		#expect(approvals.decision == .approved)
		#expect(approvals.approvedBy.map(\.username) == ["aberg"])
		#expect(approvals.approvedBy[0].displayName == "Astrid Berg")
		#expect(approvals.approvedBy[0].avatarURL == "https://avatars.githubusercontent.com/u/1")
		// GitHub never exposes the required-review count on the PR itself.
		#expect(approvals.approvalsRequired == nil)
	}

	@Test("maps every reviewDecision value")
	func reviewDecisionMapping() throws {
		#expect(try decode(node(#""state": "OPEN", "reviewDecision": "CHANGES_REQUESTED""#))
			.pullRequest?.approvalStatus.decision == .changesRequested)
		#expect(try decode(node(#""state": "OPEN", "reviewDecision": "REVIEW_REQUIRED""#))
			.pullRequest?.approvalStatus.decision == .reviewRequired)
	}

	@Test("falls back to the reviews when reviewDecision is null")
	func nullReviewDecisionFallsBackToReviews() throws {
		// GitHub returns null here whenever the repository has no required-reviews
		// branch protection rule, which is the common case for small repos.
		let approvedOnly = node("""
		"state": "OPEN",
		"reviewDecision": null,
		"latestOpinionatedReviews": {"nodes": [
			{"state": "APPROVED", "author": {"login": "aberg", "name": "Astrid Berg", "avatarUrl": null}}
		]}
		""")
		#expect(try decode(approvedOnly).pullRequest?.approvalStatus.decision == .approved)

		let blocked = node("""
		"state": "OPEN",
		"reviewDecision": null,
		"latestOpinionatedReviews": {"nodes": [
			{"state": "APPROVED", "author": {"login": "aberg", "name": "Astrid Berg", "avatarUrl": null}},
			{"state": "CHANGES_REQUESTED", "author": {"login": "rmehta", "name": "Rohan Mehta", "avatarUrl": null}}
		]}
		""")
		let approvals = try #require(decode(blocked).pullRequest?.approvalStatus)
		#expect(approvals.decision == .changesRequested)
		#expect(approvals.changesRequestedBy.map(\.username) == ["rmehta"])
		#expect(approvals.approvedBy.map(\.username) == ["aberg"])
	}

	@Test("a PR with no rule, no reviews and no requests requires no approvals")
	func noReviewsAtAll() throws {
		// A null reviewDecision means no rule on the base branch asks for a review, so
		// with nobody having reviewed and nobody asked to, nothing requires a sign-off
		// and the row drops its approval slot. Reporting the count as unknown here left
		// an orange "Awaiting review" on every PR in an unprotected repository.
		let bare = try #require(decode(node(#""state": "OPEN""#)).pullRequest?.approvalStatus)
		#expect(bare.requiresNoApprovals)
		#expect(bare.approvalsRequired == 0)

		let empty = try #require(
			decode(node("""
			"state": "OPEN",
			"reviewDecision": null,
			"reviewRequests": {"totalCount": 0},
			"latestOpinionatedReviews": {"nodes": []}
			""")).pullRequest?.approvalStatus
		)
		#expect(empty.requiresNoApprovals)
	}

	@Test("a rule that requires a review keeps the count unknown rather than zero")
	func requiredReviewKeepsCountUnknown() throws {
		// GitHub reports a decision only when a rule requires a review, but never says
		// how many approvals it takes — so the count is unknown, not none.
		for decision in ["REVIEW_REQUIRED", "APPROVED", "CHANGES_REQUESTED"] {
			let approvals = try #require(
				decode(node(#""state": "OPEN", "reviewDecision": "\#(decision)""#))
					.pullRequest?.approvalStatus
			)
			#expect(approvals.approvalsRequired == nil)
			#expect(!approvals.requiresNoApprovals)
		}
	}

	@Test("a review left without any rule keeps the slot")
	func reviewWithoutRuleKeepsCountUnknown() throws {
		// Branch protection does not care, but a person actually weighed in, so this is
		// a real verdict worth showing — the count stays unknown rather than zero.
		let json = node("""
		"state": "OPEN",
		"reviewDecision": null,
		"latestOpinionatedReviews": {"nodes": [
			{"state": "APPROVED", "author": {"login": "aberg", "name": "Astrid Berg", "avatarUrl": null}}
		]}
		""")
		let approvals = try #require(decode(json).pullRequest?.approvalStatus)
		#expect(approvals.decision == .approved)
		#expect(!approvals.requiresNoApprovals)
	}

	@Test("a pending review request keeps the slot without any rule")
	func pendingRequestKeepsCountUnknown() throws {
		// Somebody has been asked to look and has not answered, so the PR is genuinely
		// awaiting review even though no rule requires one.
		let json = node("""
		"state": "OPEN",
		"reviewDecision": null,
		"reviewRequests": {"totalCount": 2},
		"latestOpinionatedReviews": {"nodes": []}
		""")
		let approvals = try #require(decode(json).pullRequest?.approvalStatus)
		#expect(approvals.decision == .reviewRequired)
		#expect(!approvals.requiresNoApprovals)
	}

	@Test("an author without a name falls back to the login")
	func missingDisplayName() throws {
		let json = node("""
		"state": "OPEN",
		"reviewDecision": "APPROVED",
		"latestOpinionatedReviews": {"nodes": [
			{"state": "APPROVED", "author": {"login": "aberg", "avatarUrl": null}}
		]}
		""")
		#expect(try #require(decode(json).pullRequest?.approvalStatus).approvedBy[0].displayName == "aberg")
	}
}
