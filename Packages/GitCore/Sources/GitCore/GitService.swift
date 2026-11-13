import Dependencies
import DependenciesMacros
import Foundation

// MARK: - Git Service

@DependencyClient
public struct GitClient: Sendable {
	public var getCurrentBranch: @Sendable (_ at: String) async -> GitPorcelainStatus = { _ in
		GitPorcelainStatus(parsing: "")
	}

	public var getOriginRemote: @Sendable (_ at: String) async -> GitRemote? = { _ in nil }

	/// Whether a merge, a rebase or a `git am` is under way (`GitMergeDetector.isGitOperationInProgress`).
	public var isOperationInProgress: @Sendable (_ at: String) async -> Bool = { _ in false }
	/// The commit a local branch points at. Readable from the repository even when the folder of the
	/// worktree that has the branch checked out is gone.
	public var branchCommit: @Sendable (_ at: String, _ branch: String) async -> String? = { _, _ in nil }

	/// The repository's worktrees, the main checkout first, including ones still being checked out.
	public var listWorktrees: @Sendable (_ forRepo: String) async -> [ScannedRepository] = { _ in [] }
	/// The fork PR/MR ref each local branch was made from (`GitWorktreeCreator.pullRequestRefs`).
	public var pullRequestRefs: @Sendable (_ at: String) async -> [String: String] = { _ in [:] }

	public var mergeDefaultBranch: @Sendable (_ at: String, _ baseBranch: String) async throws -> GitMergeHelper.MergeResult
	/// Ends the merge, rebase or `git am` under way and puts the branch back to where it was before it.
	public var abort: @Sendable (_ operation: GitOngoingOperation, _ at: String) async throws -> Void
	/// Returns the branch name that was checked out.
	public var checkoutDefaultBranch: @Sendable (_ at: String, _ baseBranch: String) async throws -> String
	public var pull: @Sendable (_ at: String) async throws -> GitPullHelper.PullResult
	public var fetch: @Sendable (_ at: String) async throws -> GitFetchHelper.FetchResult
	public var push: @Sendable (_ at: String, _ mode: GitPushHelper.Mode) async throws -> GitPushHelper.PushResult
	/// Commits a merge whose conflicts are resolved, with the message git prepared.
	public var finishMerge: @Sendable (_ at: String) async throws -> Void
}

extension GitClient: DependencyKey {
	public static var liveValue: GitClient {
		GitClient(
			getCurrentBranch: { at in
				await GitStatusDetector.getStatus(at: at)
			},
			getOriginRemote: { at in
				await GitRemoteHelper.getOriginRemote(at: at)
			},
			isOperationInProgress: { at in
				GitMergeDetector.isGitOperationInProgress(at: at)
			},
			branchCommit: { at, branch in
				await GitLocalBranchDeleter.commit(ofBranch: branch, at: at)
			},
			listWorktrees: { repositoryPath in
				await GitWorktreeScanner.listWorktrees(forRepo: repositoryPath, includingBeingCreated: true)
			},
			pullRequestRefs: { at in
				await GitWorktreeCreator.pullRequestRefs(at: at)
			},
			mergeDefaultBranch: { at, baseBranch in
				try await GitMergeHelper.mergeDefaultBranch(at: at, baseBranch: baseBranch)
			},
			abort: { operation, at in
				try await GitAbortHelper.abort(operation, at: at)
			},
			checkoutDefaultBranch: { at, baseBranch in
				try await GitCheckoutHelper.checkoutDefaultBranch(at: at, baseBranch: baseBranch)
			},
			pull: { at in
				try await GitPullHelper.pull(at: at)
			},
			fetch: { at in
				try await GitFetchHelper.fetch(at: at)
			},
			push: { at, mode in
				try await GitPushHelper.push(at: at, mode: mode)
			},
			finishMerge: { at in
				try await GitMergeHelper.finishMerge(at: at)
			}
		)
	}
}

extension GitClient: TestDependencyKey {
	public static var testValue: GitClient { GitClient() }
}
