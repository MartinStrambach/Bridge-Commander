import Dependencies
import DependenciesMacros
import Foundation

// MARK: - Git Branch Review Client

/// Read-only access to what a whole branch changed, uncommitted edits included.
@DependencyClient
public struct GitBranchReviewClient: Sendable {
	public var fetchReview: @Sendable (
		_ at: String,
		_ target: BranchReviewTarget
	) async -> Result<GitBranchReview, GitBranchReviewProblem> = { _, _ in .failure(.noCommits) }

	/// Nil when the file has no changes (any more).
	public var fetchFileDiff: @Sendable (
		_ at: String,
		_ file: FileChange,
		_ mergeBase: String
	) async -> Result<FileDiff?, GitFileDiffFailure> = { _, _, _ in .success(nil) }
}

// MARK: - Live Implementation

extension GitBranchReviewClient: DependencyKey {
	public static var liveValue: GitBranchReviewClient {
		GitBranchReviewClient(
			fetchReview: { at, target in
				await GitBranchReviewHelper.fetchReview(at: at, target: target)
			},
			fetchFileDiff: { at, file, mergeBase in
				await GitBranchReviewHelper.fetchFileDiff(at: at, file: file, mergeBase: mergeBase)
			}
		)
	}
}

extension GitBranchReviewClient: TestDependencyKey {
	public static var testValue: GitBranchReviewClient { GitBranchReviewClient() }
}
