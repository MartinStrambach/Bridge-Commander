import Foundation
import ProcessExecution
import Synchronization

public nonisolated enum GitCloneHelper {
	/// The folder `git clone` would make for `url`: its last path component without `.git`. Nil
	/// when there is none, as in a URL still being typed.
	public static func folderName(for url: String) -> String? {
		var rest = url.trimmingCharacters(in: .whitespacesAndNewlines)[...]
		if let scheme = rest.range(of: "://") {
			// Without a path there is only a host, which is no name for the folder.
			guard let path = rest[scheme.upperBound...].firstIndex(of: "/") else {
				return nil
			}

			rest = rest[path...]
		}
		while rest.hasSuffix("/") {
			rest.removeLast()
		}
		if rest.hasSuffix(".git") {
			rest.removeLast(".git".count)
		}
		while rest.hasSuffix("/") {
			rest.removeLast()
		}

		// The colon is the one of `git@host:repo.git`.
		let name = String(rest[(rest.lastIndex { $0 == "/" || $0 == ":" }.map(rest.index(after:)) ?? rest.startIndex)...])
		return isValidFolderName(name) ? name : nil
	}

	/// Whether `name` names a folder directly inside another one.
	public static func isValidFolderName(_ name: String) -> Bool {
		!name.isEmpty && name != "." && name != ".." && !name.contains("/")
	}

	public static func folderExists(at path: String) -> Bool {
		var isDirectory: ObjCBool = false
		return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
	}

	/// Clones `url` into a new folder at `destination`, whose parent has to exist. Git removes what
	/// it made when it fails or is cancelled.
	public static func clone(
		_ url: String,
		to destination: String,
		onProgress: @escaping @Sendable (GitCloneProgress) -> Void = { _ in }
	) async throws {
		let parent = URL(fileURLWithPath: destination).deletingLastPathComponent().path
		guard folderExists(at: parent) else {
			throw GitError.cloneFailed("The folder \(parent) does not exist.")
		}

		// `ProcessRunner` stops only a process already running, so a clone cancelled by now would run on.
		try Task.checkCancellation()
		let reader = Mutex(GitCloneProgressReader())
		let result = await ProcessRunner.runGit(
			// `--progress`, because git shows none when its error stream is not a terminal. `--`, so
			// a URL starting with a dash is not read as an option.
			arguments: ["clone", "--progress", "--", url, destination],
			at: parent,
			onErrorOutput: { chunk in
				reader.withLock { reader in
					if let progress = reader.read(chunk) {
						onProgress(progress)
					}
				}
			}
		)
		try Task.checkCancellation()

		guard result.success else {
			let message = failureReason(in: result.trimmedErrorWithoutProgress).redactingURLCredentials
			throw GitError.cloneFailed(message.isEmpty ? "git exited with code \(result.exitCode)." : message)
		}
	}

	/// What git printed without the `Cloning into '…'...` it starts with, which is no reason.
	private static func failureReason(in output: String) -> String {
		output.hasPrefix("Cloning into ")
			? output.split(separator: "\n").dropFirst().joined(separator: "\n")
			: output
	}
}
