import Dependencies
import DependenciesMacros
import Foundation

@DependencyClient
public struct GitCloneClient: Sendable {
	/// Clones a URL into a new folder, reporting how far it has come. The stream finishes once the
	/// repository is there, or throws why it is not; dropping it stops git, which then removes what
	/// it made.
	public var clone: @Sendable (_ url: String, _ destination: String) -> AsyncThrowingStream<GitCloneProgress, any Error> = { _, _ in
		AsyncThrowingStream { $0.finish() }
	}

	/// Whether there is a folder at the path to clone into.
	public var folderExists: @Sendable (_ path: String) async -> Bool = { _ in true }
}

extension GitCloneClient: DependencyKey {
	public static var liveValue: GitCloneClient {
		GitCloneClient(
			clone: { url, destination in
				// Only the newest: a reader that falls behind has no use for the steps in between.
				AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
					let task = Task {
						do {
							try await GitCloneHelper.clone(url, to: destination) { continuation.yield($0) }
							continuation.finish()
						}
						catch {
							continuation.finish(throwing: error)
						}
					}
					continuation.onTermination = { _ in task.cancel() }
				}
			},
			// Off the cooperative pool: on a drive that stopped responding the answer can take minutes.
			folderExists: { path in
				await withCheckedContinuation { continuation in
					DispatchQueue.global(qos: .userInitiated).async {
						continuation.resume(returning: GitCloneHelper.folderExists(at: path))
					}
				}
			}
		)
	}
}

extension GitCloneClient: TestDependencyKey {
	public static var testValue: GitCloneClient { GitCloneClient() }
}
