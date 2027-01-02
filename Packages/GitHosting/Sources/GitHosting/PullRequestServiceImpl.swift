import ActivityLog
import Dependencies
import DependenciesMacros
import Foundation
import GitCore
import Sharing

@DependencyClient
public struct PullRequestClient: Sendable {
	/// `nil` means the provider confirmed there is no PR/MR for the branch;
	/// a thrown error means the answer is unknown (network/token/HTTP failure).
	public var fetchDetails: @Sendable (_ remote: GitRemote, _ branch: String) async throws -> PullRequestDetails?
	/// The remote's open PRs/MRs, those from forks included, most recently updated
	/// first. Empty for a host that is neither github.com nor gitlab.com.
	public var listOpen: @Sendable (_ remote: GitRemote) async throws -> [OpenPullRequest]
	/// The remote's open PRs/MRs the query finds on the host, beyond the ones `listOpen` returns:
	/// the one it names by number or link, those from the branch it names, then those whose title
	/// or description matches. Empty for a host that is neither github.com nor gitlab.com.
	public var searchOpen: @Sendable (_ remote: GitRemote, _ query: OpenPullRequestQuery) async throws -> [OpenPullRequest]
	/// Turns "merge when ready" on or off, as `autoMerge` (from `fetchDetails`) says how. Throws
	/// when the host does not make the change.
	public var setAutoMerge: @Sendable (_ isOn: Bool, _ autoMerge: AutoMerge) async throws -> Void
	/// The review discussions of the PR/MR at a web address (`PullRequestDetails.url`) that are not
	/// resolved. Empty for a host that is neither github.com nor gitlab.com.
	public var unresolvedDiscussions: @Sendable (_ pullRequestURL: String) async throws -> [ReviewDiscussion]
}

extension PullRequestClient: DependencyKey {
	public static let liveValue = PullRequestClient(
		fetchDetails: { remote, branch in
			try await ActivityLog.shared.recordingErrors(
				"Pull request of \(remote.host)/\(remote.projectPath) on \(branch)",
				unless: isMissingToken
			) {
				try await fetchDetails(remote: remote, branch: branch)
			}
		},
		listOpen: { remote in
			try await ActivityLog.shared.recordingErrors(
				"Open pull requests of \(remote.host)/\(remote.projectPath)",
				unless: isMissingToken
			) {
				try await listOpen(remote: remote)
			}
		},
		searchOpen: { remote, query in
			try await ActivityLog.shared.recordingErrors(
				"Search for \"\(query.filter)\" in open pull requests of \(remote.host)/\(remote.projectPath)",
				unless: isMissingToken
			) {
				try await searchOpen(remote: remote, query: query)
			}
		},
		setAutoMerge: { isOn, autoMerge in
			try await ActivityLog.shared.recordingErrors(
				"Turning merge when ready \(isOn ? "on" : "off")",
				unless: isMissingToken
			) {
				try await setAutoMerge(isOn, autoMerge)
			}
		},
		unresolvedDiscussions: { url in
			try await ActivityLog.shared.recordingErrors(
				"Unresolved discussions of \(url)",
				unless: isMissingToken
			) {
				try await unresolvedDiscussions(url)
			}
		}
	)

	/// Every refresh asks for every row's PR/MR, so a provider without a token would fill the log.
	private static func isMissingToken(_ error: any Error) -> Bool {
		if case GitHostingError.missingToken = error {
			return true
		}
		return false
	}

	/// The token for a GitHub repository of `owner`: the owner's own when Settings has one, else
	/// the main token.
	private static func gitHubToken(forOwner owner: String) -> String {
		@Shared(.githubToken)
		var token = ""
		@Shared(.githubOwnerTokens)
		var ownerTokens = GitHubOwnerTokens()
		return ownerTokens.token(forRepositoryOf: owner, main: token)
			.trimmingCharacters(in: .whitespacesAndNewlines)
	}

	private static func fetchDetails(remote: GitRemote, branch: String) async throws -> PullRequestDetails? {
		// Tokens saved before Settings started trimming may still carry pasted
		// whitespace; a dirty Bearer header fails every request with a silent 401.
		switch remote.host.lowercased() {
		case "github.com":
			return try await GitHubService.fetchPullRequest(
				owner: remote.owner,
				repo: remote.repo,
				branch: branch,
				token: gitHubToken(forOwner: remote.owner)
			)

		case "gitlab.com":
			@Shared(.gitlabToken)
			var token = ""
			return try await GitLabService.fetchMergeRequest(
				projectPath: remote.projectPath,
				branch: branch,
				token: token.trimmingCharacters(in: .whitespacesAndNewlines)
			)

		default:
			return nil
		}
	}

	private static func setAutoMerge(_ isOn: Bool, _ autoMerge: AutoMerge) async throws {
		switch autoMerge.target {
		case let .gitHub(owner, pullRequestId):
			try await GitHubService.setAutoMerge(
				isOn,
				pullRequestId: pullRequestId,
				method: autoMerge.method,
				headCommit: autoMerge.headCommit,
				token: gitHubToken(forOwner: owner)
			)

		case let .gitLab(projectPath, iid, strategy, squash):
			@Shared(.gitlabToken)
			var token = ""
			try await GitLabService.setAutoMerge(
				isOn,
				projectPath: projectPath,
				iid: iid,
				strategy: strategy,
				squash: squash,
				headCommit: autoMerge.headCommit,
				token: token.trimmingCharacters(in: .whitespacesAndNewlines)
			)
		}
	}

	private static func unresolvedDiscussions(_ url: String) async throws -> [ReviewDiscussion] {
		switch PullRequestReference(url: url) {
		case let .gitHub(owner, repo, number):
			return try await GitHubService.fetchUnresolvedThreads(
				owner: owner,
				repo: repo,
				number: number,
				token: gitHubToken(forOwner: owner)
			)

		case let .gitLab(projectPath, iid):
			@Shared(.gitlabToken)
			var token = ""
			return try await GitLabService.fetchUnresolvedDiscussions(
				projectPath: projectPath,
				iid: iid,
				token: token.trimmingCharacters(in: .whitespacesAndNewlines)
			)

		case nil:
			return []
		}
	}

	private static func listOpen(remote: GitRemote) async throws -> [OpenPullRequest] {
		switch remote.host.lowercased() {
		case "github.com":
			return try await GitHubService.fetchOpenPullRequests(
				owner: remote.owner,
				repo: remote.repo,
				token: gitHubToken(forOwner: remote.owner)
			)

		case "gitlab.com":
			@Shared(.gitlabToken)
			var token = ""
			return try await GitLabService.fetchOpenMergeRequests(
				projectPath: remote.projectPath,
				token: token.trimmingCharacters(in: .whitespacesAndNewlines)
			)

		default:
			return []
		}
	}

	private static func searchOpen(remote: GitRemote, query: OpenPullRequestQuery) async throws -> [OpenPullRequest] {
		switch remote.host.lowercased() {
		case "github.com":
			return try await GitHubService.searchOpenPullRequests(
				owner: remote.owner,
				repo: remote.repo,
				query: query,
				token: gitHubToken(forOwner: remote.owner)
			)

		case "gitlab.com":
			@Shared(.gitlabToken)
			var token = ""
			return try await GitLabService.searchOpenMergeRequests(
				projectPath: remote.projectPath,
				query: query,
				token: token.trimmingCharacters(in: .whitespacesAndNewlines)
			)

		default:
			return []
		}
	}
}

extension PullRequestClient: TestDependencyKey {
	public static let testValue = PullRequestClient()
}
