import Dispatch
import Foundation

public nonisolated enum WorktreeFileCopier {
	private static let includeFileName = ".worktreeinclude"

	public struct Failure: Equatable, Sendable {
		public let path: String
		public let reason: String
	}

	public struct Result: Equatable, Sendable {
		public let copied: [String]
		/// Settings patterns no gitignored file matches.
		public let unmatched: [String]
		public let failed: [Failure]

		public init(copied: [String] = [], unmatched: [String] = [], failed: [Failure] = []) {
			self.copied = copied
			self.unmatched = unmatched
			self.failed = failed
		}

		public var hasWarnings: Bool { !unmatched.isEmpty || !failed.isEmpty }

		/// The failures as an alert lists them. Cut short, as a full disk fails every file of a folder.
		public var failureLines: [String] {
			let listed = failed.prefix(10).map { "• \($0.path) — \($0.reason)" }
			return failed.count > listed.count ? listed + ["…and \(failed.count - listed.count) more"] : listed
		}
	}

	/// Copies gitignored files from the source repository into the new worktree: those `patterns`,
	/// from the settings, select and those the source repository's `.worktreeinclude` does. Both are
	/// in `.gitignore` syntax, where a later `!pattern` takes files back out of its own list. Nothing
	/// here is fatal: a settings pattern that selects nothing and a file that cannot be copied are
	/// reported in the result.
	public static func copy(patterns: [String], from sourceRepo: URL, to worktree: URL) async -> Result {
		var includeFile: [String] = []
		var unreadable: [Failure] = []
		do {
			includeFile = try readIncludeFile(in: sourceRepo)
		}
		catch {
			unreadable = [.init(path: includeFileName, reason: error.localizedDescription)]
		}

		let match: WorktreeIncludeMatcher.Match
		do {
			match = try await WorktreeIncludeMatcher.match(
				settings: patterns,
				includeFile: includeFile,
				at: sourceRepo.path
			)
		}
		catch {
			let sources = patterns + (includeFile.isEmpty ? [] : [includeFileName])
			return Result(
				failed: unreadable + [.init(path: sources.joined(separator: ", "), reason: error.localizedDescription)]
			)
		}

		// Off the cooperative pool: a pattern can select a folder of thousands of files.
		let (copied, failed) = await withCheckedContinuation { continuation in
			DispatchQueue.global(qos: .userInitiated).async {
				continuation.resume(returning: copy(files: match.files, from: sourceRepo, to: worktree))
			}
		}
		return Result(copied: copied, unmatched: match.unmatchedPatterns, failed: unreadable + failed)
	}

	/// The lines of the repository's `.worktreeinclude`, none when it has no such file.
	private static func readIncludeFile(in repository: URL) throws -> [String] {
		do {
			return try String(contentsOf: repository.appendingPathComponent(includeFileName), encoding: .utf8)
				.split(whereSeparator: \.isNewline)
				.map(String.init)
		}
		catch CocoaError.fileReadNoSuchFile {
			return []
		}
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
