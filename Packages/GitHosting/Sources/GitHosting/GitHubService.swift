import ActivityLog
import Foundation
import Sharing

public nonisolated enum GitHubService {
	private static let graphQLURL = "https://api.github.com/graphql"

	/// Fetches the branch's most recently created PR — state, draft flag, checks, conflicts,
	/// auto-merge and unresolved review-thread count — in a single GraphQL request. REST would need
	/// two (it does not expose thread resolution at all). A token refused the checks or auto-merge
	/// fields costs a second request, without them, when the refusal took the PR with it.
	///
	/// Returns `nil` only when the API confirmed no PR exists for the branch; any failure
	/// to get an answer (missing token, network, HTTP, decoding) throws instead, so
	/// callers can keep last-known state rather than treating the branch as PR-less.
	public static func fetchPullRequest(
		owner: String,
		repo: String,
		branch: String,
		token: String
	) async throws -> PullRequestDetails? {
		guard !token.isEmpty else {
			print("GitHubService: No token configured, skipping PR fetch")
			throw GitHostingError.missingToken
		}

		print("GitHubService: Fetching PR for \(owner)/\(repo) on branch \(branch)")
		func answer(withMergeState: Bool) async throws -> Data {
			try await postGraphQL(
				url: graphQLURL,
				token: token,
				body: pullRequestRequest(owner: owner, repo: repo, branch: branch, withMergeState: withMergeState)
			)
		}
		var data = try await answer(withMergeState: true)
		if GitHubPullRequestResponse.isLostToRefusal(data) {
			data = try await answer(withMergeState: false)
		}

		let decoded = try JSONDecoder().decode(GitHubPullRequestResponse.self, from: data)
		// A 200 with a null repository means the token cannot see the repository —
		// not that the branch has no PR. Only a visible repository with no nodes
		// means that.
		guard decoded.data?.repository != nil else {
			print("GitHubService: Token cannot access \(owner)/\(repo)")
			throw try await inaccessibleRepository(owner: owner, token: token, response: data)
		}
		guard let pullRequest = decoded.pullRequest else {
			print("GitHubService: No PR found for \(owner)/\(repo) on branch \(branch)")
			return nil
		}

		return PullRequestDetails(
			url: pullRequest.url,
			state: pullRequest.mappedState,
			provider: .github,
			pipeline: pullRequest.pipelineStatus,
			unresolvedDiscussionsCount: pullRequest.unresolvedCount,
			approvals: pullRequest.approvalStatus,
			hasConflicts: pullRequest.hasConflicts,
			headCommit: pullRequest.headRefOid,
			targetBranch: pullRequest.baseRefName,
			autoMerge: decoded.autoMerge(owner: owner)
		)
	}

	/// `withMergeState` asks for what may take more of a token than reading PRs does: the checks,
	/// the conflicts and auto-merge.
	///
	/// First 100 review threads only — enough in practice; the count is best-effort anyway.
	static func pullRequestRequest(
		owner: String,
		repo: String,
		branch: String,
		withMergeState: Bool
	) -> OpenPullRequestsRequest {
		OpenPullRequestsRequest(
			query: """
			query($owner: String!, $name: String!, $branch: String!, $mergeState: Boolean!) {
				repository(owner: $owner, name: $name) {
					... @include(if: $mergeState) {
						autoMergeAllowed
						viewerDefaultMergeMethod
					}
					pullRequests(headRefName: $branch, first: 1, orderBy: {field: CREATED_AT, direction: DESC}) {
						nodes {
							url
							state
							isDraft
							headRefOid
							baseRefName
							... @include(if: $mergeState) {
								id
								mergeable
								statusCheckRollup { state }
								isMergeQueueEnabled
								isInMergeQueue
								autoMergeRequest { mergeMethod }
								viewerCanEnableAutoMerge
								viewerCanDisableAutoMerge
							}
							reviewDecision
							reviewRequests(first: 1) {
								totalCount
							}
							latestOpinionatedReviews(first: 20) {
								nodes {
									state
									author {
										login
										avatarUrl
										... on User { name }
									}
								}
							}
							reviewThreads(first: 100) {
								nodes { isResolved }
							}
						}
					}
				}
			}
			""",
			variables: [
				"owner": .string(owner),
				"name": .string(repo),
				"branch": .string(branch),
				"mergeState": .bool(withMergeState),
			]
		)
	}

	/// Verifies the token against the same GraphQL endpoint the PR fetch uses,
	/// returning the login it authenticates as.
	public static func verifyToken(_ token: String) async throws -> String {
		guard !token.isEmpty else {
			throw GitHostingError.missingToken
		}
		guard let url = URL(string: graphQLURL) else {
			throw GitHostingError.invalidURL
		}

		var request = URLRequest(url: url)
		request.httpMethod = "POST"
		request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
		request.setValue("application/json", forHTTPHeaderField: "Content-Type")
		request.setValue("application/json", forHTTPHeaderField: "Accept")
		request.httpBody = try JSONEncoder().encode(
			BareGraphQLRequest(query: "{ viewer { login } }")
		)

		let (data, response) = try await URLSession.shared.loggedData(for: request)
		guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
			throw GitHostingError.httpFailure(statusCode: (response as? HTTPURLResponse)?.statusCode ?? -1)
		}

		let decoded = try JSONDecoder().decode(GitHubViewerResponse.self, from: data)
		guard let login = decoded.login else {
			throw GitHostingError.unauthenticated(reason: GraphQLErrorList.explanation(in: data))
		}
		return login
	}

	/// Checks a token listed for an owner in Settings: who it belongs to, that the owner exists
	/// under that name, and that the owner, when an organization, does not refuse the token.
	///
	/// The organization is asked about in a second request, as on the fetch path, and only its
	/// `FORBIDDEN` is taken: a classic token without `read:org` gets `INSUFFICIENT_SCOPES` there,
	/// which in the same query could cost the whole answer for a scope the app never needs.
	public static func verifyOwnerToken(_ token: String, owner: String) async throws -> GitHubOwnerTokenVerification {
		let body = OpenPullRequestsRequest(
			query: """
			query($owner: String!) {
				viewer { login }
				owner: repositoryOwner(login: $owner) { login __typename }
			}
			""",
			variables: ["owner": .string(owner)]
		)
		let data = try await postGraphQL(url: graphQLURL, token: token, body: body)
		let found = try GitHubOwnerTokenResponse.found(in: data)
		// A null owner may be an organization hiding behind its refusal rather than a typo.
		guard found.owner?.isOrganization != false else {
			return try GitHubOwnerTokenVerification(found: found, owner: owner)
		}
		let refusal = await organizationRefusal(owner: owner, token: token)
		try Task.checkCancellation()
		if let refusal {
			throw GitHostingError.unauthenticated(reason: refusal)
		}
		return try GitHubOwnerTokenVerification(found: found, owner: owner)
	}

	/// The error for a 200 that answered null for the repository, with the reason when one can
	/// be found. Throws only when cancelled.
	///
	/// GitHub answers `NOT_FOUND` for every repository a token cannot see, so `response` rarely
	/// explains anything. An organization that refuses the token says why only when asked for
	/// itself, as a `FORBIDDEN` error, which costs a second request on this failing path only.
	/// Seen for a fine-grained token living longer than the organization allows (api.github.com,
	/// 2026-11-17); its other refusals (a forbidden token type, SAML single sign-on) are expected
	/// to arrive the same way but were not checked.
	static func inaccessibleRepository(owner: String, token: String, response: Data) async throws -> GitHostingError {
		if let reason = GraphQLErrorList.explanation(in: response) {
			return .unauthenticated(reason: reason)
		}
		let refusal = await organizationRefusal(owner: owner, token: token)
		// A superseded fetch must end as a cancellation, not as an error without its reason.
		try Task.checkCancellation()
		@Shared(.githubOwnerTokens)
		var ownerTokens = GitHubOwnerTokens()
		let isOwnersOwnToken = !(ownerTokens.token(forOwner: owner) ?? "").isEmpty
		return .unauthenticated(
			reason: refusal ?? fineGrainedTokenHint(token: token, owner: owner, isOwnersOwnToken: isOwnersOwnToken)
		)
	}

	/// Why the organization refuses the token, in GitHub's words. Nil when it does not, when the
	/// owner is a user (`NOT_FOUND`), when a classic token lacks `read:org`
	/// (`INSUFFICIENT_SCOPES`, which says nothing about the repository) and when the question
	/// could not be asked.
	private static func organizationRefusal(owner: String, token: String) async -> String? {
		let body = OpenPullRequestsRequest(
			query: "query($login: String!) { organization(login: $login) { login } }",
			variables: ["login": .string(owner)]
		)
		guard let data = try? await postGraphQL(url: graphQLURL, token: token, body: body) else {
			return nil
		}
		return GraphQLErrorList.refusal(in: data)
	}

	/// What a fine-grained token (`github_pat_…`) is most likely missing when GitHub gives no
	/// reason: unlike a classic one it belongs to a single owner and to the repositories picked
	/// for it. `isOwnersOwnToken`: the token is the one Settings has for this owner, so it already
	/// belongs to the right owner and only the repository selection can be missing. Nil for any
	/// other token.
	static func fineGrainedTokenHint(token: String, owner: String, isOwnersOwnToken: Bool) -> String? {
		guard token.hasPrefix("github_pat_") else {
			return nil
		}
		if isOwnersOwnToken {
			return "Fine-grained tokens only reach the repositories selected for them: check that this repository "
				+ "is selected for the token \(owner) has in Settings ▸ Accounts, with read access to pull requests."
		}
		return "Fine-grained tokens only reach the repositories selected for them, under the one owner they were "
			+ "created for: add a token created for \(owner) in Settings ▸ Accounts, or use a classic token with "
			+ "the repo scope."
	}
}

/// Internal (not private) so the response mapping is unit-testable from fixture JSON.
nonisolated struct GitHubOwnerTokenResponse: Decodable {
	struct DataContainer: Decodable {
		let viewer: GitHubViewerResponse.Viewer?
		let owner: Owner?
	}

	struct Owner: Decodable {
		let login: String
		let __typename: String?
	}

	let data: DataContainer?

	/// What the first request found: whose token it is, and the owner when GitHub knows it.
	struct Found: Equatable {
		let login: String
		let owner: (login: String, isOrganization: Bool)?

		static func == (lhs: Self, rhs: Self) -> Bool {
			lhs.login == rhs.login && lhs.owner?.login == rhs.owner?.login
				&& lhs.owner?.isOrganization == rhs.owner?.isOrganization
		}
	}

	/// Throws for a refusal anywhere in the answer, and for a token that resolves to no user.
	static func found(in data: Data) throws -> Found {
		if let refusal = GraphQLErrorList.refusal(in: data) {
			throw GitHostingError.unauthenticated(reason: refusal)
		}
		let decoded = try JSONDecoder().decode(Self.self, from: data)
		guard let login = decoded.data?.viewer?.login else {
			throw GitHostingError.unauthenticated(reason: GraphQLErrorList.explanation(in: data))
		}
		return Found(
			login: login,
			owner: decoded.data?.owner.map { ($0.login, $0.__typename == "Organization") }
		)
	}
}

extension GitHubOwnerTokenVerification {
	/// Throws `ownerNotFound` when GitHub found no owner by the name.
	init(found: GitHubOwnerTokenResponse.Found, owner: String) throws {
		guard let match = found.owner else {
			throw GitHostingError.ownerNotFound(owner: owner)
		}
		self.init(login: found.login, owner: match.login, isOrganization: match.isOrganization)
	}
}

/// Internal (not private) so the response mapping is unit-testable from fixture JSON.
nonisolated struct GitHubViewerResponse: Decodable {
	struct DataContainer: Decodable {
		let viewer: Viewer?
	}

	struct Viewer: Decodable {
		let login: String
	}

	let data: DataContainer?

	var login: String? {
		data?.viewer?.login
	}
}

/// Internal (not private) so the response mapping is unit-testable from fixture JSON.
nonisolated struct GitHubPullRequestResponse: Decodable {
	struct DataContainer: Decodable {
		let repository: Repository?
	}

	struct Repository: Decodable {
		let autoMergeAllowed: Bool?
		let viewerDefaultMergeMethod: String?
		let pullRequests: PullRequests?
	}

	struct PullRequests: Decodable {
		let nodes: [PullRequest]?
	}

	struct PullRequest: Decodable {
		let url: String
		let state: String
		let isDraft: Bool?
		let headRefOid: String?
		let baseRefName: String?
		let id: String?
		let mergeable: String?
		let statusCheckRollup: StatusCheckRollup?
		let isMergeQueueEnabled: Bool?
		let isInMergeQueue: Bool?
		let autoMergeRequest: AutoMergeRequest?
		let viewerCanEnableAutoMerge: Bool?
		let viewerCanDisableAutoMerge: Bool?
		let reviewDecision: String?
		let reviewRequests: ReviewRequests?
		let latestOpinionatedReviews: OpinionatedReviews?
		let reviewThreads: ReviewThreads?

		var mappedState: PullRequestState {
			switch state.uppercased() {
			case "MERGED":
				return .merged
			case "CLOSED":
				return .closed
			default:
				// "OPEN"
				if isDraft == true {
					return .draft
				}
				return .ready
			}
		}

		/// The last commit's checks as one state, linking to the PR's list of them. `nil` without
		/// checks, and for a token that may not read them.
		var pipelineStatus: PipelineStatus? {
			statusCheckRollup.flatMap { PipelineState(gitHubRollup: $0.state) }
				.map { PipelineStatus(state: $0, url: url + "/checks") }
		}

		/// GitHub works this out after each push and says `UNKNOWN` meanwhile, which is `nil` here.
		var hasConflicts: Bool? {
			switch mergeable?.uppercased() {
			case "CONFLICTING": true
			case "MERGEABLE": false
			default: nil
			}
		}

		/// Number of unresolved threads among the fetched page (first 100). `nil` when missing.
		var unresolvedCount: Int? {
			guard let nodes = reviewThreads?.nodes else {
				return nil
			}
			return nodes.count { !$0.isResolved }
		}

		/// The base branch's review requirement, uppercased, or `nil` when GitHub reports
		/// none — which it does whenever no branch protection rule requires a review.
		private var requiredReviewDecision: String? {
			guard let decision = reviewDecision?.uppercased(), !decision.isEmpty else {
				return nil
			}
			return decision
		}

		/// Whether anyone has been asked to review and has not answered yet.
		private var hasPendingReviewRequest: Bool {
			(reviewRequests?.totalCount ?? 0) > 0
		}

		var approvalStatus: ApprovalStatus {
			let reviews = latestOpinionatedReviews?.nodes ?? []
			let approvedBy = reviews.filter { $0.state.uppercased() == "APPROVED" }.map(\.reviewer)
			let changesRequestedBy = reviews
				.filter { $0.state.uppercased() == "CHANGES_REQUESTED" }
				.map(\.reviewer)

			return ApprovalStatus(
				decision: decision(changesRequestedBy: changesRequestedBy, approvedBy: approvedBy),
				approvedBy: approvedBy,
				changesRequestedBy: changesRequestedBy,
				approvalsRequired: requiredApprovalCount(hasReviews: !reviews.isEmpty)
			)
		}

		/// What the PR can say about how many approvals it needs.
		///
		/// GitHub never exposes the branch-protection required-review count itself, so
		/// the only two answers available are "a review is needed, count unknown" (nil)
		/// and "nobody's sign-off is needed" (0) — the latter being what
		/// `ApprovalStatus.requiresNoApprovals` reads to drop the row's approval slot.
		///
		/// A null `reviewDecision` is what says nothing is required: GitHub returns it
		/// whenever no rule on the base branch asks for a review. Reviews that exist
		/// anyway keep the count unknown rather than reporting 0 — somebody has
		/// actually weighed in, or been asked to, and that is worth a slot however
		/// little branch protection cares.
		private func requiredApprovalCount(hasReviews: Bool) -> Int? {
			guard requiredReviewDecision == nil else {
				return nil
			}
			return hasReviews || hasPendingReviewRequest ? nil : 0
		}

		/// `reviewDecision` is authoritative when present, but GitHub returns null for it
		/// whenever the repository has no required-reviews branch protection rule — which
		/// is most repositories. Fall back to the reviews themselves in that case.
		private func decision(
			changesRequestedBy: [Reviewer],
			approvedBy: [Reviewer]
		) -> ApprovalDecision {
			switch requiredReviewDecision {
			case "APPROVED":
				return .approved
			case "CHANGES_REQUESTED":
				return .changesRequested
			case "REVIEW_REQUIRED":
				return .reviewRequired
			default:
				if !changesRequestedBy.isEmpty {
					return .changesRequested
				}
				return approvedBy.isEmpty ? .reviewRequired : .approved
			}
		}
	}

	struct StatusCheckRollup: Decodable {
		let state: String
	}

	struct AutoMergeRequest: Decodable {
		let mergeMethod: String?
	}

	/// Only the count is needed: a requested reviewer has not weighed in yet, so there
	/// is nothing of theirs to draw — it only says the PR is still waiting on someone.
	struct ReviewRequests: Decodable {
		let totalCount: Int?
	}

	struct OpinionatedReviews: Decodable {
		let nodes: [OpinionatedReview]?
	}

	struct OpinionatedReview: Decodable {
		let state: String
		let author: Author?

		var reviewer: Reviewer {
			Reviewer(
				username: author?.login ?? "",
				displayName: author?.name ?? author?.login ?? "",
				avatarURL: author?.avatarUrl
			)
		}
	}

	/// `author` is the `Actor` interface — `login`/`avatarUrl` are on the interface,
	/// `name` only exists on `User` and arrives via an inline fragment.
	struct Author: Decodable {
		let login: String
		let avatarUrl: String?
		let name: String?
	}

	struct ReviewThreads: Decodable {
		let nodes: [ReviewThread]?
	}

	struct ReviewThread: Decodable {
		let isResolved: Bool
	}

	let data: DataContainer?

	/// The branch's most recently created PR, or `nil` when none exists.
	var pullRequest: PullRequest? {
		data?.repository?.pullRequests?.nodes?.first
	}

	/// Whether the token was refused something and the answer holds no PR for it. A refused field
	/// that cannot be null takes the PR, or the whole repository, with it.
	static func isLostToRefusal(_ data: Data) -> Bool {
		GraphQLErrorList.denial(in: data) != nil
			&& (try? JSONDecoder().decode(Self.self, from: data))?.pullRequest == nil
	}

	/// "Merge when ready" of the PR, merged the way the user last merged here, which is what
	/// GitHub's own button starts out with.
	func autoMerge(owner: String) -> AutoMerge? {
		guard let repository = data?.repository, let pullRequest, pullRequest.mappedState.isOpen, let id = pullRequest.id else {
			return nil
		}

		let isQueued = pullRequest.isInMergeQueue == true
		let isOn = pullRequest.autoMergeRequest != nil || isQueued
		let reason: String? =
			if isQueued {
				"It is in the merge queue."
			}
			else if isOn {
				pullRequest.viewerCanDisableAutoMerge == true ? nil : "Your account may not turn it off."
			}
			else if pullRequest.viewerCanEnableAutoMerge == true {
				nil
			}
			else if repository.autoMergeAllowed != true {
				"Auto-merge is turned off in this repository's settings on GitHub."
			}
			else if pullRequest.isDraft == true {
				"It is a draft."
			}
			else {
				"GitHub does not offer it now: it may be ready to merge already, or your account may not merge it."
			}
		return AutoMerge(
			isOn: isOn,
			unavailableReason: reason,
			method: pullRequest.isMergeQueueEnabled == true
				? .mergeQueue
				: .init(gitHubName: pullRequest.autoMergeRequest?.mergeMethod ?? repository.viewerDefaultMergeMethod),
			headCommit: pullRequest.headRefOid,
			target: .gitHub(owner: owner, pullRequestId: id)
		)
	}
}
