import Foundation
import ProcessExecution

public nonisolated enum GitAbortHelper {
	/// Aborts the operation under way, putting the branch back to where it was before it.
	/// Git refuses when that operation is not the one in progress any more.
	///
	/// Runs to its end even when the calling task is cancelled: closing the panel it was started
	/// from would otherwise terminate git with the files half restored.
	/// - Parameters:
	///   - operation: The operation to abort
	///   - path: The path to the Git repository
	/// - Throws: GitError if the abort fails
	public static func abort(_ operation: GitOngoingOperation, at path: String) async throws {
		let result = await Task {
			await ProcessRunner.runGit(
				arguments: [operation.rawValue, "--abort"],
				at: path
			)
		}.value

		guard result.success else {
			let errorMessage = result.trimmedError
			throw GitError.abortFailed(operation, errorMessage.isEmpty ? "Unknown error" : errorMessage)
		}
	}
}
