import Foundation
import GitCore

/// An unresolved review thread (GitHub) or discussion (GitLab) of a PR/MR.
public nonisolated struct ReviewDiscussion: Identifiable, Equatable, Sendable {
	public struct Comment: Identifiable, Equatable, Sendable {
		public let id: String
		/// The login. GitHub reports none for a deleted account.
		public let author: String?
		/// Markdown, as written.
		public let body: String
		public let createdAt: Date?

		public init(id: String, author: String?, body: String, createdAt: Date?) {
			self.id = id
			self.author = author
			self.body = body
			self.createdAt = createdAt
		}
	}

	/// The part of the PR's/MR's diff it is about.
	public struct Position: Equatable, Sendable {
		public enum Subject: Equatable, Sendable {
			case lines(GitLinePosition)
			case wholeFile
			/// An older version of the file, and the host no longer says which lines.
			case outdated
		}

		/// The file's name as the PR/MR leaves it.
		public let path: String
		public let subject: Subject

		public init(path: String, subject: Subject) {
			self.path = path
			self.subject = subject
		}
	}

	public let id: String
	/// The first comment's web address.
	public let url: URL
	/// Nil for one about the whole MR.
	public let position: Position?
	/// Oldest first, and never empty.
	public let comments: [Comment]
	/// Whether the host has more replies than `comments` holds.
	public let hasMoreComments: Bool

	public init(id: String, url: URL, position: Position?, comments: [Comment], hasMoreComments: Bool = false) {
		self.id = id
		self.url = url
		self.position = position
		self.comments = comments
		self.hasMoreComments = hasMoreComments
	}
}

/// What a PR's/MR's web address names.
nonisolated enum PullRequestReference: Equatable {
	case gitHub(owner: String, repo: String, number: Int)
	case gitLab(projectPath: String, iid: String)

	/// Nil for anything but a PR on github.com or an MR on gitlab.com.
	init?(url: String) {
		guard let components = URLComponents(string: url), components.scheme == "https" else {
			return nil
		}

		switch components.host?.lowercased() {
		case "github.com":
			guard
				let match = components.path.wholeMatch(of: /\/([^\/]+)\/([^\/]+)\/pull\/(\d{1,9})\/?/),
				let number = Int(match.output.3)
			else {
				return nil
			}
			self = .gitHub(owner: String(match.output.1), repo: String(match.output.2), number: number)

		case "gitlab.com":
			guard let match = components.path.wholeMatch(of: /\/(.+?)\/-\/merge_requests\/(\d{1,9})\/?/) else {
				return nil
			}
			self = .gitLab(projectPath: String(match.output.1), iid: String(match.output.2))

		default:
			return nil
		}
	}
}

/// One page of discussions, the resolved ones already left out.
nonisolated struct ReviewDiscussionPage: Equatable {
	let discussions: [ReviewDiscussion]
	/// Nil on the last page.
	let nextCursor: String?

	/// Every page's discussions. `fetch` is given the cursor to go on from.
	static func all(_ fetch: (_ cursor: String?) async throws -> ReviewDiscussionPage) async throws -> [ReviewDiscussion] {
		var discussions: [ReviewDiscussion] = []
		var cursor: String?
		repeat {
			let page = try await fetch(cursor)
			discussions += page.discussions
			// A cursor that stands still would never end.
			cursor = page.nextCursor == cursor ? nil : page.nextCursor
		} while cursor != nil
		return discussions
	}
}

private nonisolated struct PageInfo: Decodable {
	let hasNextPage: Bool
	let endCursor: String?

	var nextCursor: String? {
		hasNextPage ? endCursor : nil
	}
}

private nonisolated func date(_ text: String?) -> Date? {
	text.flatMap { try? Date($0, strategy: .iso8601) }
}

private nonisolated func webAddress(_ text: String) -> URL? {
	URL(string: text).flatMap { $0.scheme == "https" ? $0 : nil }
}

// MARK: - GitHub

public nonisolated extension GitHubService {
	/// The PR's review threads that are not resolved, in the order GitHub lists them.
	static func fetchUnresolvedThreads(
		owner: String,
		repo: String,
		number: Int,
		token: String
	) async throws -> [ReviewDiscussion] {
		try await ReviewDiscussionPage.all { cursor in
			var variables: [String: GraphQLVariable] = [
				"owner": .string(owner),
				"name": .string(repo),
				"number": .int(number),
			]
			variables["after"] = cursor.map { .string($0) }
			let data = try await postGraphQL(
				url: "https://api.github.com/graphql",
				token: token,
				body: OpenPullRequestsRequest(query: reviewThreadsQuery, variables: variables)
			)
			guard let page = try JSONDecoder().decode(GitHubReviewThreadsResponse.self, from: data).page else {
				throw try await inaccessibleRepository(owner: owner, token: token, response: data)
			}
			return page
		}
	}

	internal static let reviewThreadsQuery = """
	query($owner: String!, $name: String!, $number: Int!, $after: String) {
		repository(owner: $owner, name: $name) {
			pullRequest(number: $number) {
				headRefOid
				baseRefOid
				reviewThreads(first: 100, after: $after) {
					pageInfo { hasNextPage endCursor }
					nodes {
						id
						isResolved
						path
						subjectType
						diffSide
						line
						startLine
						startDiffSide
						originalLine
						originalStartLine
						comments(first: 50) {
							pageInfo { hasNextPage endCursor }
							nodes {
								id
								url
								body
								createdAt
								author { login }
								originalCommit { oid }
							}
						}
					}
				}
			}
		}
	}
	"""
}

/// Internal (not private) so the response mapping is unit-testable from fixture JSON.
nonisolated struct GitHubReviewThreadsResponse: Decodable {
	struct DataContainer: Decodable {
		let repository: Repository?
	}

	struct Repository: Decodable {
		let pullRequest: PullRequest?
	}

	struct PullRequest: Decodable {
		let headRefOid: String
		let baseRefOid: String
		let reviewThreads: Threads
	}

	struct Threads: Decodable {
		fileprivate let pageInfo: PageInfo
		let nodes: [Thread?]
	}

	struct Thread: Decodable {
		let id: String
		let isResolved: Bool
		let path: String
		let subjectType: String?
		let diffSide: String?
		let line: Int?
		let startLine: Int?
		let startDiffSide: String?
		let originalLine: Int?
		let originalStartLine: Int?
		let comments: Comments

		/// `line` is the PR's last commit's. GitHub drops it once the lines changed, and
		/// `originalLine` is then still that of the commit commented on; of old threads neither is
		/// left.
		func subject(head: String, base: String) -> ReviewDiscussion.Position.Subject {
			guard subjectType != "FILE" else {
				return .wholeFile
			}

			let found: (line: Int, start: Int?, commit: String)? =
				if let line {
					(line, startLine, head)
				}
				else if let originalLine, let commit = comments.nodes.first??.originalCommit?.oid {
					(originalLine, originalStartLine, commit)
				}
				else {
					nil
				}
			guard let found else {
				return .outdated
			}

			let isOld = diffSide == "LEFT"
			// From one side of the diff to the other, the two numbers do not make a range.
			let start = startDiffSide == nil || startDiffSide == diffSide ? found.start ?? found.line : found.line
			return .lines(GitLinePosition(
				path: path,
				lines: min(start, found.line) ... found.line,
				revision: isOld ? .mergeBase(found.commit, base) : .commit(found.commit),
				side: isOld ? .old : .new
			))
		}
	}

	struct Comments: Decodable {
		fileprivate let pageInfo: PageInfo
		let nodes: [Comment?]
	}

	struct Comment: Decodable {
		let id: String
		let url: String
		let body: String
		let createdAt: String?
		let author: Author?
		let originalCommit: Commit?
	}

	struct Author: Decodable {
		let login: String
	}

	struct Commit: Decodable {
		let oid: String
	}

	let data: DataContainer?

	/// Nil when the token does not see the PR.
	var page: ReviewDiscussionPage? {
		guard let pullRequest = data?.repository?.pullRequest else {
			return nil
		}

		let threads = pullRequest.reviewThreads
		return ReviewDiscussionPage(
			discussions: threads.nodes.compactMap { thread in
				guard
					let thread,
					!thread.isResolved,
					case let comments = thread.comments.nodes.compactMap(\.self),
					let url = comments.first.flatMap({ webAddress($0.url) })
				else {
					return nil
				}

				return ReviewDiscussion(
					id: thread.id,
					url: url,
					position: .init(
						path: thread.path,
						subject: thread.subject(head: pullRequest.headRefOid, base: pullRequest.baseRefOid)
					),
					comments: comments.map {
						.init(id: $0.id, author: $0.author?.login, body: $0.body, createdAt: date($0.createdAt))
					},
					hasMoreComments: thread.comments.pageInfo.hasNextPage
				)
			},
			nextCursor: threads.pageInfo.nextCursor
		)
	}
}

// MARK: - GitLab

public nonisolated extension GitLabService {
	/// The MR's discussions that can be resolved and are not, in the order GitLab lists them.
	static func fetchUnresolvedDiscussions(
		projectPath: String,
		iid: String,
		token: String
	) async throws -> [ReviewDiscussion] {
		try await ReviewDiscussionPage.all { cursor in
			var variables: [String: GraphQLVariable] = ["fullPath": .string(projectPath), "iid": .string(iid)]
			variables["after"] = cursor.map { .string($0) }
			let data = try await postGraphQL(
				url: "https://gitlab.com/api/graphql",
				token: token,
				body: OpenPullRequestsRequest(query: discussionsQuery, variables: variables)
			)
			guard let page = try JSONDecoder().decode(GitLabDiscussionsResponse.self, from: data).page else {
				throw GitHostingError.unauthenticated(reason: GraphQLErrorList.explanation(in: data))
			}
			return page
		}
	}

	/// The discussions include GitLab's own notes ("added 2 commits"), which cannot be resolved.
	internal static let discussionsQuery = """
	query($fullPath: ID!, $iid: String!, $after: String) {
		project(fullPath: $fullPath) {
			mergeRequest(iid: $iid) {
				discussions(first: 100, after: $after) {
					pageInfo { hasNextPage endCursor }
					nodes {
						id
						resolvable
						resolved
						notes(first: 50) {
							pageInfo { hasNextPage endCursor }
							nodes {
								id
								url
								body
								system
								createdAt
								author { username }
								position {
									oldPath
									newPath
									oldLine
									newLine
									positionType
									diffRefs { baseSha headSha }
								}
							}
						}
					}
				}
			}
		}
	}
	"""
}

/// Internal (not private) so the response mapping is unit-testable from fixture JSON.
nonisolated struct GitLabDiscussionsResponse: Decodable {
	struct DataContainer: Decodable {
		let project: Project?
	}

	struct Project: Decodable {
		let mergeRequest: MergeRequest?
	}

	struct MergeRequest: Decodable {
		let discussions: Discussions
	}

	struct Discussions: Decodable {
		fileprivate let pageInfo: PageInfo
		let nodes: [Discussion?]
	}

	struct Discussion: Decodable {
		let id: String
		let resolvable: Bool
		let resolved: Bool
		let notes: Notes
	}

	struct Notes: Decodable {
		fileprivate let pageInfo: PageInfo
		let nodes: [Note?]
	}

	struct Note: Decodable {
		let id: String
		let url: String?
		let body: String
		let system: Bool?
		let createdAt: String?
		let author: Author?
		let position: Position?
	}

	struct Author: Decodable {
		let username: String
	}

	struct Position: Decodable {
		struct DiffRefs: Decodable {
			let baseSha: String?
			let headSha: String?
		}

		let oldPath: String?
		let newPath: String?
		let oldLine: Int?
		let newLine: Int?
		let positionType: String?
		let diffRefs: DiffRefs?

		/// An unchanged line has both numbers, a removed one only the old.
		var mapped: ReviewDiscussion.Position? {
			guard let path = newPath ?? oldPath else {
				return nil
			}

			let subject: ReviewDiscussion.Position.Subject =
				if let newLine, let head = diffRefs?.headSha {
					.lines(GitLinePosition(path: path, lines: newLine ... newLine, revision: .commit(head), side: .new))
				}
				else if let oldLine, let base = diffRefs?.baseSha {
					.lines(GitLinePosition(
						path: oldPath ?? path,
						lines: oldLine ... oldLine,
						revision: .commit(base),
						side: .old
					))
				}
				else if positionType == "text" {
					.outdated
				}
				else {
					.wholeFile
				}
			return .init(path: path, subject: subject)
		}
	}

	let data: DataContainer?

	/// Nil when the token does not see the MR.
	var page: ReviewDiscussionPage? {
		guard let discussions = data?.project?.mergeRequest?.discussions else {
			return nil
		}

		return ReviewDiscussionPage(
			discussions: discussions.nodes.compactMap { discussion in
				guard
					let discussion,
					discussion.resolvable,
					!discussion.resolved,
					case let notes = discussion.notes.nodes.compactMap(\.self).filter({ $0.system != true }),
					let first = notes.first,
					let url = first.url.flatMap(webAddress)
				else {
					return nil
				}

				return ReviewDiscussion(
					id: discussion.id,
					url: url,
					position: first.position?.mapped,
					comments: notes.map {
						.init(id: $0.id, author: $0.author?.username, body: $0.body, createdAt: date($0.createdAt))
					},
					hasMoreComments: discussion.notes.pageInfo.hasNextPage
				)
			},
			nextCursor: discussions.pageInfo.nextCursor
		)
	}
}
