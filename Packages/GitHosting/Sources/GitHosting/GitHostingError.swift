import Foundation

/// Thrown when a provider fetch could not complete. Distinct from a completed
/// fetch that found no PR/MR, which callers see as a `nil` result — only the
/// latter means the branch genuinely has nothing to show.
public nonisolated enum GitHostingError: Error {
	case missingToken
	case invalidURL
	case httpFailure(statusCode: Int)
	/// The request succeeded but did not resolve to the requested identity or
	/// resource — the token was accepted at the HTTP layer yet grants no access
	/// (missing scope, no membership, an organization's token policy, or a
	/// fine-grained token's limits). `reason` is what explains it, when anything
	/// does: the host's own message, or what the token's type says. It is shown to
	/// the user and written to the activity log.
	case unauthenticated(reason: String?)
	/// GitHub has no user or organization by this name: an owner typed into Settings that is
	/// misspelled or is not the first part of the repository's address.
	case ownerNotFound(owner: String)
	/// The host understood a change and would not make it; `reason` is its own message.
	case refused(reason: String)
}

public nonisolated extension GitHostingError {
	/// Why a PR/MR fetch from `host` failed, short enough for a tooltip.
	static func fetchFailureMessage(for error: Error, host: String) -> String {
		let subject = host.lowercased() == "gitlab.com" ? "GitLab MR" : "GitHub PR"
		switch error {
		case Self.missingToken:
			return "\(subject) fetch failed: no token — add one in Settings"

		case Self.httpFailure(statusCode: 401):
			return "\(subject) fetch failed: HTTP 401 — check your token in Settings"

		case let Self.httpFailure(statusCode):
			return "\(subject) fetch failed: HTTP \(statusCode)"

		case let Self.unauthenticated(reason?):
			return "\(subject) fetch failed: the token can't access this project — \(reason)"

		case Self.unauthenticated:
			return "\(subject) fetch failed: the token can't access this project — check its type and scope in Settings"

		default:
			return "\(subject) fetch failed: \(error.localizedDescription)"
		}
	}
}
