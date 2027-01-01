import Foundation

/// What a branch is to be compared with, as far as the caller knows.
public nonisolated struct BranchReviewTarget: Equatable, Sendable {
	/// The branch the open PR/MR is to be merged into. Nil when there is none, or it is not known.
	public let pullRequestTarget: String?
	/// The repository's configured default branch (`RepoGroupSettings.defaultBranch`); may be empty.
	public let configuredDefaultBranch: String

	public init(pullRequestTarget: String? = nil, configuredDefaultBranch: String = "") {
		self.pullRequestTarget = pullRequestTarget
		self.configuredDefaultBranch = configuredDefaultBranch
	}
}

/// Everything a branch changed since it left its base branch, uncommitted edits included.
public nonisolated struct GitBranchReview: Equatable, Sendable {
	public struct Base: Equatable, Sendable {
		/// The branch's own name, `main`.
		public let branch: String
		/// The ref compared with: `origin/main`, or `main` when there is no such remote branch.
		public let name: String
		/// The commit the branch left the base at, which is what the files are compared with.
		public let mergeBase: String
		/// Whether this is the PR/MR's target rather than the repository's default branch.
		public let isPullRequestTarget: Bool

		public init(branch: String, name: String, mergeBase: String, isPullRequestTarget: Bool) {
			self.branch = branch
			self.name = name
			self.mergeBase = mergeBase
			self.isPullRequestTarget = isPullRequestTarget
		}
	}

	public let base: Base
	/// Sorted by path. Files git does not track yet are `.added`.
	public let files: [FileChange]
	/// The checked-out branch, also while it is being rebased. Nil when HEAD is detached.
	public let branch: String?
	public let isRebaseInProgress: Bool
	public let isMergeInProgress: Bool
	public let unpushedCount: Int

	public var isOnBaseBranch: Bool {
		branch == base.branch
	}

	public init(
		base: Base,
		files: [FileChange],
		branch: String?,
		isRebaseInProgress: Bool = false,
		isMergeInProgress: Bool = false,
		unpushedCount: Int = 0
	) {
		self.base = base
		self.files = files
		self.branch = branch
		self.isRebaseInProgress = isRebaseInProgress
		self.isMergeInProgress = isMergeInProgress
		self.unpushedCount = unpushedCount
	}
}

/// Why a changed file's diff is not shown, which is not the same as the file having no changes.
public nonisolated struct GitFileDiffFailure: Error, Equatable, Sendable {
	/// What git said, where it was git that failed. May be empty.
	public let message: String

	public init(message: String) {
		self.message = message
	}
}

/// Why there is nothing to compare a branch with.
public nonisolated enum GitBranchReviewProblem: Error, Equatable, Sendable {
	/// HEAD is on a branch without a commit.
	case noCommits
	/// Neither `origin/<branch>` nor a local `<branch>` exists.
	case baseNotFound(branch: String, isPullRequestTarget: Bool)
	/// HEAD and the base share no commit, as in a shallow clone or an orphan branch.
	case noCommonHistory(baseName: String)
	case gitFailed(String)
}
