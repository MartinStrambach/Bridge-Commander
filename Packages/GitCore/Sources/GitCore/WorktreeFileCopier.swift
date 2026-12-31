import Dispatch
import Foundation

public nonisolated enum WorktreeFileCopier {

	public struct Failure: Equatable, Sendable {
		public let path: String
		public let reason: String
	}

	public struct Result: Equatable, Sendable {
		public let copied: [String]
		/// Patterns no gitignored file matches.
		public let unmatched: [String]
		public let failed: [Failure]

		public var hasWarnings: Bool { !unmatched.isEmpty || !failed.isEmpty }

		/// The failures as an alert lists them. Cut short, as a full disk fails every file of a folder.
		public var failureLines: [String] {
			let listed = failed.prefix(10).map { "• \($0.path) — \($0.reason)" }
			return failed.count > listed.count ? listed + ["…and \(failed.count - listed.count) more"] : listed
		}
	}

	/// Copies the gitignored files that `patterns` select from the source repository into the new
	/// worktree. The patterns are the lines of a `.worktreeinclude`: `.gitignore` syntax, where a
	/// later `!pattern` takes files back out. Nothing here is fatal: a pattern that selects nothing
	/// and a file that cannot be copied are reported in the result.
	public static func copy(patterns: [String], from sourceRepo: URL, to worktree: URL) async -> Result {
		let match: WorktreeIncludeMatcher.Match
		do {
			match = try await WorktreeIncludeMatcher.match(patterns, at: sourceRepo.path)
		}
		catch {
			return Result(
				copied: [],
				unmatched: [],
				failed: [.init(path: patterns.joined(separator: ", "), reason: error.localizedDescription)]
			)
		}

		// Off the cooperative pool: a pattern can select a folder of thousands of files.
		let (copied, failed) = await withCheckedContinuation { continuation in
			DispatchQueue.global(qos: .userInitiated).async {
				continuation.resume(returning: copy(files: match.files, from: sourceRepo, to: worktree))
			}
		}
		return Result(copied: copied, unmatched: match.unmatchedPatterns, failed: failed)
	}

	private static func copy(
		files: [String],
		from sourceRepo: URL,
		to worktree: URL
	) -> (copied: [String], failed: [Failure]) {
		var copied: [String] = []
		var failed: [Failure] = []
		let fm = FileManager.default

		for path in files {
			let dest = worktree.appendingPathComponent(path)
			do {
				try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
				try fm.copyItem(at: sourceRepo.appendingPathComponent(path), to: dest)
				copied.append(path)
			}
			catch CocoaError.fileWriteFileExists {
				// The worktree's branch tracks a file the source repository's branch ignores.
				failed.append(.init(path: path, reason: "destination already exists"))
			}
			catch {
				failed.append(.init(path: path, reason: error.localizedDescription))
			}
		}

		return (copied, failed)
	}
}
