import ActivityLog
import Foundation

/// "Merge when ready" on an open PR/MR: the host merges it by itself once everything it requires
/// (checks, reviews) has passed.
public nonisolated struct AutoMerge: Equatable, Sendable {
	/// What the host does once the PR/MR is ready.
	public enum Method: Equatable, Sendable {
		case mergeCommit
		case squash
		case rebase
		case mergeQueue
		case mergeTrain
	}

	/// What a change is addressed to, with what turning it on has to repeat.
	public enum Target: Equatable, Sendable {
		/// `owner` picks the token.
		case gitHub(owner: String, pullRequestId: String)
		/// `strategy` is GitLab's `MergeStrategyEnum`, nil when it offers none now.
		case gitLab(projectPath: String, iid: String, strategy: String?, squash: Bool)
	}

	public var isOn: Bool
	/// Why it cannot be switched from its present state, for the user; nil when it can.
	public let unavailableReason: String?
	public let method: Method
	/// The commit the PR/MR ends in as it was fetched. Turning auto-merge on names it, so the host
	/// refuses when somebody has pushed since.
	public let headCommit: String?
	public let target: Target

	public init(
		isOn: Bool,
		unavailableReason: String? = nil,
		method: Method,
		headCommit: String?,
		target: Target
	) {
		self.isOn = isOn
		self.unavailableReason = unavailableReason
		self.method = method
		self.headCommit = headCommit
		self.target = target
	}

	public var provider: PullRequestProvider {
		switch target {
		case .gitHub: .github
		case .gitLab: .gitlab
		}
	}
}

// MARK: - GitHub

extension GitHubService {
	private static let graphQLURL = "https://api.github.com/graphql"

	static func setAutoMerge(
		_ isOn: Bool,
		pullRequestId: String,
		method: AutoMerge.Method,
		headCommit: String?,
		token: String
	) async throws {
		let data = try await postGraphQL(
			url: graphQLURL,
			token: token,
			body: autoMergeRequest(isOn, pullRequestId: pullRequestId, method: method, headCommit: headCommit)
		)
		try AutoMergeMutationResponse.check(data)
	}

	static func autoMergeRequest(
		_ isOn: Bool,
		pullRequestId: String,
		method: AutoMerge.Method,
		headCommit: String?
	) -> OpenPullRequestsRequest {
		guard isOn else {
			return OpenPullRequestsRequest(
				query: """
				mutation($id: ID!) {
					change: disablePullRequestAutoMerge(input: {pullRequestId: $id}) { clientMutationId }
				}
				""",
				variables: ["id": .string(pullRequestId)]
			)
		}

		var variables: [String: GraphQLVariable] = [
			"id": .string(pullRequestId),
			"method": .string(method.gitHubName),
		]
		if let headCommit {
			variables["head"] = .string(headCommit)
		}
		return OpenPullRequestsRequest(
			query: """
			mutation($id: ID!, $method: PullRequestMergeMethod!, $head: GitObjectID) {
				change: enablePullRequestAutoMerge(
					input: {pullRequestId: $id, mergeMethod: $method, expectedHeadOid: $head}
				) { clientMutationId }
			}
			""",
			variables: variables
		)
	}
}

extension AutoMerge.Method {
	/// GitHub's `PullRequestMergeMethod`. A merge queue ignores it.
	var gitHubName: String {
		switch self {
		case .mergeCommit, .mergeQueue, .mergeTrain: "MERGE"
		case .squash: "SQUASH"
		case .rebase: "REBASE"
		}
	}

	init(gitHubName: String?) {
		self = switch gitHubName?.uppercased() {
		case "SQUASH": .squash
		case "REBASE": .rebase
		default: .mergeCommit
		}
	}
}

// MARK: - GitLab

extension GitLabService {
	static func setAutoMerge(
		_ isOn: Bool,
		projectPath: String,
		iid: String,
		strategy: String?,
		squash: Bool,
		headCommit: String?,
		token: String
	) async throws {
		guard isOn else {
			return try await cancelAutoMerge(projectPath: projectPath, iid: iid, token: token)
		}
		guard let strategy, let headCommit else {
			throw GitHostingError.refused(reason: "GitLab offers no way to merge it later.")
		}

		let data = try await postGraphQL(
			url: "https://gitlab.com/api/graphql",
			token: token,
			body: autoMergeRequest(
				projectPath: projectPath,
				iid: iid,
				strategy: strategy,
				squash: squash,
				headCommit: headCommit
			)
		)
		try AutoMergeMutationResponse.check(data)
	}

	/// `squash` is always sent: left out it is false, which would undo the MR's own choice.
	static func autoMergeRequest(
		projectPath: String,
		iid: String,
		strategy: String,
		squash: Bool,
		headCommit: String
	) -> OpenPullRequestsRequest {
		OpenPullRequestsRequest(
			query: """
			mutation($path: ID!, $iid: String!, $sha: String!, $strategy: MergeStrategyEnum!, $squash: Boolean!) {
				change: mergeRequestAccept(
					input: {projectPath: $path, iid: $iid, sha: $sha, strategy: $strategy, squash: $squash}
				) { errors }
			}
			""",
			variables: [
				"path": .string(projectPath),
				"iid": .string(iid),
				"sha": .string(headCommit),
				"strategy": .string(strategy),
				"squash": .bool(squash),
			]
		)
	}

	/// Over REST: GitLab's GraphQL has no mutation for it.
	private static func cancelAutoMerge(projectPath: String, iid: String, token: String) async throws {
		guard !token.isEmpty else {
			throw GitHostingError.missingToken
		}
		guard
			let url = mergeRequestURL(projectPath: projectPath, iid: iid)?.appending(component: "cancel_auto_merge")
		else {
			throw GitHostingError.invalidURL
		}

		var request = URLRequest(url: url)
		request.httpMethod = "POST"
		request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
		let (_, response) = try await URLSession.shared.loggedData(for: request)
		let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
		guard (200 ..< 300).contains(statusCode) else {
			throw GitHostingError.httpFailure(statusCode: statusCode)
		}
	}

	/// The MR's address in the REST API. The project is one path component, its slashes escaped.
	static func mergeRequestURL(projectPath: String, iid: String) -> URL? {
		let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
		guard
			let project = projectPath.addingPercentEncoding(withAllowedCharacters: allowed),
			let iid = iid.addingPercentEncoding(withAllowedCharacters: allowed)
		else {
			return nil
		}
		return URL(string: "https://gitlab.com/api/v4/projects/\(project)/merge_requests/\(iid)")
	}
}

// MARK: - Answers

/// The answer to either host's mutation, aliased to `change`. Both answer a refusal with a 200.
/// Internal (not private) so the reading is unit-testable from fixture JSON.
nonisolated struct AutoMergeMutationResponse: Decodable {
	struct DataContainer: Decodable {
		let change: Change?
	}

	struct Change: Decodable {
		/// GitLab's own list; GitHub has none.
		let errors: [String]?
	}

	let data: DataContainer?

	/// Throws unless the host made the change.
	static func check(_ data: Data) throws {
		if let reason = GraphQLErrorList.anyReason(in: data) {
			throw GitHostingError.refused(reason: reason)
		}
		guard let change = try JSONDecoder().decode(Self.self, from: data).data?.change else {
			throw GitHostingError.unauthenticated(reason: nil)
		}
		if let errors = change.errors, !errors.isEmpty {
			throw GitHostingError.refused(reason: errors.joined(separator: " "))
		}
	}
}

public nonisolated extension GitHostingError {
	/// Why switching "merge when ready" failed, for an alert.
	static func autoMergeFailureMessage(for error: any Error, provider: PullRequestProvider) -> String {
		let host = provider == .gitlab ? "GitLab" : "GitHub"
		let scope = provider == .gitlab
			? "the api scope"
			: "the repo scope, or, for a fine-grained token, write access to contents and pull requests"
		switch error {
		case Self.missingToken:
			return "There is no \(host) token. Add one in Settings ▸ Accounts."

		case let Self.refused(reason):
			return "\(host) refused: \(reason)\n\nIf the token may only read, it needs \(scope)."

		case Self.httpFailure(statusCode: 401),
		     Self.httpFailure(statusCode: 403):
			return "\(host) did not accept the token for this. Merging needs \(scope)."

		case Self.httpFailure(statusCode: 409):
			return "\(host) says it is not set to merge when ready any more."

		case let Self.httpFailure(statusCode):
			return "\(host) answered with HTTP \(statusCode)."

		case Self.unauthenticated:
			return "\(host) did not say whether it made the change. Check the token's scope in Settings ▸ Accounts."

		default:
			return error.localizedDescription
		}
	}
}
