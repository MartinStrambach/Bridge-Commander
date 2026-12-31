import Dependencies
import DependenciesMacros
import GitCore
import ToolsIntegration

/// Finishes deleting what removed worktrees left. A removal only moves build output and DerivedData
/// aside, and quitting the app stops the deleting that follows.
@DependencyClient
public struct RemovedWorktreeLeftoversClient: Sendable {
	/// Returns at once; the deleting goes on in the background.
	public var delete: @Sendable (_ repositoryPaths: [String]) async -> Void
}

extension RemovedWorktreeLeftoversClient: DependencyKey {
	public static let liveValue = Self(
		delete: { repositoryPaths in
			for path in repositoryPaths {
				GitWorktreeRemover.deleteLeftovers(ofRepositoryAt: path)
			}
			XcodeDerivedDataHelper.deleteLeftovers()
		}
	)

	/// Does nothing rather than being unimplemented: every full scan calls it, and most tests that
	/// scan are about something else.
	public static let testValue = Self(delete: { _ in })
}
