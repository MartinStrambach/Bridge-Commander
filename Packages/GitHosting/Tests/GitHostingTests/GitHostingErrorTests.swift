import Foundation
import Testing

@testable import GitHosting

@Suite("Wording of a failed PR/MR fetch")
struct GitHostingErrorTests {
	@Test("names what the host answered, and points at the token when it is the token", arguments: [
		(GitHostingError.missingToken, "no token — add one in Settings"),
		(.httpFailure(statusCode: 401), "HTTP 401 — check your token in Settings"),
		(.httpFailure(statusCode: 500), "HTTP 500"),
		(.unauthenticated(reason: "SSO required"), "the token can't access this project — SSO required"),
		(
			.unauthenticated(reason: nil),
			"the token can't access this project — check its type and scope in Settings"
		),
	])
	func hostingErrors(error: GitHostingError, expected: String) {
		#expect(
			GitHostingError.fetchFailureMessage(for: error, host: "github.com") == "GitHub PR fetch failed: \(expected)"
		)
	}

	@Test("any other error keeps its own description")
	func otherError() {
		let error = URLError(.timedOut)
		#expect(
			GitHostingError.fetchFailureMessage(for: error, host: "github.com")
				== "GitHub PR fetch failed: \(error.localizedDescription)"
		)
	}

	@Test("speaks of an MR on GitLab, however the host is written", arguments: ["gitlab.com", "GitLab.com"])
	func gitLab(host: String) {
		#expect(
			GitHostingError.fetchFailureMessage(for: GitHostingError.httpFailure(statusCode: 500), host: host)
				== "GitLab MR fetch failed: HTTP 500"
		)
	}
}
