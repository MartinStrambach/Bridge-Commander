import Foundation
import GitCore
import Testing
@testable import GitHosting

@Suite("Unresolved review discussions")
struct ReviewDiscussionsTests {

	// MARK: - Address

	@Test("a PR's or MR's web address names what to ask for", arguments: [
		("https://github.com/acme/app/pull/12", .gitHub(owner: "acme", repo: "app", number: 12)),
		(
			"https://gitlab.com/acme/mobile/app/-/merge_requests/7",
			.gitLab(projectPath: "acme/mobile/app", iid: "7")
		),
		("https://github.com/acme/app/issues/12", nil),
		("https://gitlab.example/acme/app/-/merge_requests/7", nil),
		("http://github.com/acme/app/pull/12", nil),
	] as [(String, PullRequestReference?)])
	func reference(url: String, expected: PullRequestReference?) {
		#expect(PullRequestReference(url: url) == expected)
	}

	// MARK: - GitHub

	private func gitHubPage(_ thread: String, hasNextPage: Bool = false) throws -> ReviewDiscussionPage? {
		let json = """
		{"data": {"repository": {"pullRequest": {"headRefOid": "aaaa", "baseRefOid": "bbbb", "reviewThreads": {
			"pageInfo": {"hasNextPage": \(hasNextPage), "endCursor": "c1"}, "nodes": [\(thread)]
		}}}}}
		"""
		return try JSONDecoder().decode(GitHubReviewThreadsResponse.self, from: Data(json.utf8)).page
	}

	private func thread(_ fields: String, isResolved: Bool = false, originalCommit: String = #"{"oid": "cccc"}"#) -> String {
		"""
		{"id": "T1", "isResolved": \(isResolved), "path": "App.swift", \(fields), "comments": {
			"pageInfo": {"hasNextPage": true, "endCursor": null}, "nodes": [
				{"id": "C1", "url": "https://github.com/acme/app/pull/1#discussion_r1", "body": "Why?",
				 "createdAt": "2026-12-14T23:31:35Z", "author": {"login": "sam"}, "originalCommit": \(originalCommit)},
				{"id": "C2", "url": "https://github.com/acme/app/pull/1#discussion_r2", "body": "Because",
				 "createdAt": "2026-12-15T08:00:00Z", "author": null, "originalCommit": null}
			]}}
		"""
	}

	private func gitHubSubject(_ fields: String, originalCommit: String = #"{"oid": "cccc"}"#) throws -> ReviewDiscussion.Position.Subject? {
		try gitHubPage(thread(fields, originalCommit: originalCommit))?.discussions.first?.position?.subject
	}

	@Test("a thread comes with its comments, and says when there are more")
	func gitHubThread() throws {
		let page = try #require(try gitHubPage(
			thread(#""subjectType": "LINE", "diffSide": "RIGHT", "line": 12, "startLine": 10, "startDiffSide": "RIGHT""#),
			hasNextPage: true
		))
		let discussion = try #require(page.discussions.first)
		#expect(page.nextCursor == "c1")
		#expect(discussion.url.absoluteString == "https://github.com/acme/app/pull/1#discussion_r1")
		#expect(discussion.comments.map(\.author) == ["sam", nil])
		#expect(discussion.comments.first?.createdAt == Date(timeIntervalSince1970: 1_797_291_095))
		#expect(discussion.hasMoreComments)
		#expect(discussion.position == .init(
			path: "App.swift",
			subject: .lines(GitLinePosition(path: "App.swift", lines: 10...12, revision: .commit("aaaa"), side: .new))
		))
	}

	@Test("lines GitHub lost track of are those of the commit commented on")
	func gitHubOutdated() throws {
		let original = try gitHubSubject(
			#""subjectType": "LINE", "diffSide": "RIGHT", "line": null, "originalLine": 30, "originalStartLine": 28"#
		)
		#expect(original == .lines(GitLinePosition(path: "App.swift", lines: 28...30, revision: .commit("cccc"), side: .new)))
		// Seen on threads of 2023: neither the line nor the commit is left.
		#expect(try gitHubSubject(#""subjectType": "LINE", "line": null, "originalLine": null"#, originalCommit: "null") == .outdated)
		#expect(try gitHubSubject(#""subjectType": "FILE", "diffSide": "RIGHT", "line": null"#) == .wholeFile)
	}

	@Test("a removed line is numbered as where the PR left its base")
	func gitHubRemovedLine() throws {
		let subject = try gitHubSubject(
			#""subjectType": "LINE", "diffSide": "LEFT", "line": 5, "startLine": 90, "startDiffSide": "RIGHT""#
		)
		#expect(subject == .lines(GitLinePosition(
			path: "App.swift",
			lines: 5...5,
			revision: .mergeBase("aaaa", "bbbb"),
			side: .old
		)))
	}

	@Test("resolved threads are left out, and an unreadable PR is not one without discussions")
	func gitHubResolvedAndMissing() throws {
		#expect(try gitHubPage(thread(#""line": 1"#, isResolved: true))?.discussions == [])
		let missing = Data(#"{"data": {"repository": {"pullRequest": null}}}"#.utf8)
		#expect(try JSONDecoder().decode(GitHubReviewThreadsResponse.self, from: missing).page == nil)
	}

	@Test("an answer without its list is an error, or every discussion would pass for resolved")
	func missingList() {
		let gitHub = Data("""
		{"data": {"repository": {"pullRequest": {"headRefOid": "a", "baseRefOid": "b", "reviewThreads": {
			"pageInfo": {"hasNextPage": false, "endCursor": null}, "nodes": null}}}}}
		""".utf8)
		#expect(throws: DecodingError.self) {
			try JSONDecoder().decode(GitHubReviewThreadsResponse.self, from: gitHub)
		}
		#expect(throws: DecodingError.self) {
			let gitLab = Data("""
			{"data": {"project": {"mergeRequest": {"discussions": {
				"pageInfo": {"hasNextPage": false, "endCursor": null}, "nodes": null}}}}}
			""".utf8)
			return try JSONDecoder().decode(GitLabDiscussionsResponse.self, from: gitLab)
		}
	}

	// MARK: - GitLab

	private func gitLabPage(_ discussions: String) throws -> ReviewDiscussionPage? {
		let json = """
		{"data": {"project": {"mergeRequest": {"discussions": {
			"pageInfo": {"hasNextPage": false, "endCursor": "Mzk"}, "nodes": [\(discussions)]
		}}}}}
		"""
		return try JSONDecoder().decode(GitLabDiscussionsResponse.self, from: Data(json.utf8)).page
	}

	private func discussion(_ id: String, resolvable: Bool = true, resolved: Bool = false, position: String = "null") -> String {
		"""
		{"id": "\(id)", "resolvable": \(resolvable), "resolved": \(resolved), "notes": {
			"pageInfo": {"hasNextPage": false, "endCursor": null}, "nodes": [
				{"id": "N1", "url": "https://gitlab.com/acme/app/-/merge_requests/7#note_1", "body": "Why?", "system": false,
				 "createdAt": "2026-12-14T23:31:35Z", "author": {"username": "sam"}, "position": \(position)},
				{"id": "N2", "url": null, "body": "changed this line", "system": true, "createdAt": null,
				 "author": null, "position": null}
			]}}
		"""
	}

	private func position(old: String, new: String, type: String = "text") -> String {
		"""
		{"oldPath": "Old.swift", "newPath": "New.swift", "oldLine": \(old), "newLine": \(new),
		 "positionType": "\(type)", "diffRefs": {"baseSha": "bbbb", "headSha": "aaaa"}}
		"""
	}

	@Test("only what can be resolved and is not is listed, without GitLab's own notes")
	func gitLabFilters() throws {
		let page = try #require(try gitLabPage([
			discussion("open"),
			discussion("resolved", resolved: true),
			discussion("system", resolvable: false),
		].joined(separator: ",")))
		#expect(page.discussions.map(\.id) == ["open"])
		#expect(page.discussions[0].position == nil)
		#expect(page.discussions[0].comments.map(\.id) == ["N1"])
		#expect(page.nextCursor == nil)
	}

	@Test("a line kept or added is the new file's, one removed the old file's", arguments: [
		("null", "3", "text", .lines(GitLinePosition(path: "New.swift", lines: 3...3, revision: .commit("aaaa"), side: .new))),
		("2", "3", "text", .lines(GitLinePosition(path: "New.swift", lines: 3...3, revision: .commit("aaaa"), side: .new))),
		("2", "null", "text", .lines(GitLinePosition(path: "Old.swift", lines: 2...2, revision: .commit("bbbb"), side: .old))),
		("null", "null", "text", .outdated),
		("null", "null", "file", .wholeFile),
	] as [(String, String, String, ReviewDiscussion.Position.Subject)])
	func gitLabPositions(old: String, new: String, type: String, subject: ReviewDiscussion.Position.Subject) throws {
		let page = try gitLabPage(discussion("open", position: position(old: old, new: new, type: type)))
		#expect(page?.discussions.first?.position == .init(path: "New.swift", subject: subject))
	}

	// MARK: - Pages

	@Test("every page is read, and a cursor that stands still ends it")
	func pages() async throws {
		var asked: [String?] = []
		let discussions = try await ReviewDiscussionPage.all { cursor in
			asked.append(cursor)
			return ReviewDiscussionPage(discussions: [], nextCursor: cursor == nil ? "1" : "2")
		}
		#expect(discussions.isEmpty)
		#expect(asked == [nil, "1", "2"])
	}
}
