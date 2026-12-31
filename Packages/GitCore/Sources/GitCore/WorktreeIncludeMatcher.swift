import Foundation
import ProcessExecution

/// Finds the files a list of `.worktreeinclude` patterns selects: those that match a pattern
/// (`.gitignore` syntax) and that git ignores.
///
/// Git does the matching. This only decides which patterns it tries on which ignored paths, because
/// trying all of them everywhere would walk every `node_modules` and build folder in the
/// repository, and `.env` would copy the ones inside packages.
nonisolated enum WorktreeIncludeMatcher {

	struct Match: Equatable {
		/// Paths relative to the repository, sorted. Files, and clones nested in an ignored folder,
		/// which git lists as the folder alone, ending in "/".
		let files: [String]
		/// Settings patterns that select nothing on their own. The file's are left out: it is shared
		/// by the team, and names files not everyone has.
		let unmatchedPatterns: [String]
	}

	/// The longest list of paths given to one git command, well under the system's 1 MB for
	/// arguments and environment together.
	private static let maximumPathspecBytes = 200_000

	/// What the settings' patterns select, and what the lines of the repository's `.worktreeinclude`
	/// do. The two are separate lists, so a `!` in one takes nothing out of the other.
	static func match(
		settings: [String],
		includeFile: [String],
		at repositoryPath: String
	) async throws -> Match {
		let patterns = settings.compactMap(pattern(fromLine:))
		let filePatterns = includeFile.compactMap(pattern(fromLine:))
		let selecting = patterns.filter { !$0.hasPrefix("!") }
		guard !selecting.isEmpty || filePatterns.contains(where: { !$0.hasPrefix("!") }) else {
			return Match(files: [], unmatchedPatterns: [])
		}

		let ignored = try await listFiles(
			["--exclude-standard", "--directory"],
			at: repositoryPath
		)
		let settingsFiles = try await files(matching: patterns, among: ignored, at: repositoryPath)
		let files = try await settingsFiles
			.union(files(matching: filePatterns, among: ignored, at: repositoryPath))
			.sorted()

		// With one pattern, a file found is that pattern's.
		if selecting.count == 1, !settingsFiles.isEmpty {
			return Match(files: files, unmatchedPatterns: [])
		}

		var unmatched: [String] = []
		for pattern in selecting
			where try await self.files(matching: [pattern], among: ignored, at: repositoryPath).isEmpty
		{
			unmatched.append(pattern)
		}
		return Match(files: files, unmatchedPatterns: unmatched)
	}

	/// The pattern on a line, or nil for a blank line or a comment. As in a `.gitignore`, trailing
	/// spaces are dropped unless escaped; leading ones are too, being a slip in a settings field.
	static func pattern(fromLine line: String) -> String? {
		let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else {
			return nil
		}

		let trailingBackslashes = trimmed.reversed().prefix { $0 == "\\" }.count
		let endsWithEscapedSpace = !trailingBackslashes.isMultiple(of: 2) && line.contains(trimmed + " ")
		return endsWithEscapedSpace ? trimmed + " " : trimmed
	}

	/// Whether git is to try `pattern` on `path`: an ignored file, or a folder holding nothing but
	/// ignored files, and so everything in it.
	///
	/// The rule is Claude Code's for `.worktreeinclude`: a pattern that names its place
	/// (`vendor/**/config.json`) reaches the folders on the way there; one that matches at any
	/// depth (`.env`, `**/.claude/skills/*.md`) only those whose path holds its first name.
	/// Git has the last word on what matches, letter case included, so case is ignored here.
	static func reaches(_ pattern: String, into path: String) -> Bool {
		guard !pattern.hasPrefix("!") else {
			return false
		}

		let names = pattern.split(separator: "/").map(String.init)
		let pathNames = path.split(separator: "/").map(String.init)
		let isAnchored = pattern.hasPrefix("/") || names.count > 1
		if isAnchored, names.first != "**" {
			for (name, pathName) in zip(names, pathNames) {
				if name == "**" {
					return true
				}
				if !matches(name, pathName) {
					return false
				}
			}
			return true
		}

		guard let first = names.first(where: { $0 != "**" }) else {
			return true
		}
		return pathNames.contains { matches(first, $0) }
	}

	private static func matches(_ namePattern: String, _ name: String) -> Bool {
		fnmatch(namePattern, name, FNM_CASEFOLD) == 0
	}

	/// - Parameter ignored: What git ignores. A folder ignored as a whole is one path ending in "/";
	///   one that only holds nothing but ignored files is listed along with those files.
	private static func files(
		matching patterns: [String],
		among ignored: [String],
		at repositoryPath: String
	) async throws -> Set<String> {
		// Each path is tried only on the patterns that reach it. Given all of them, a folder one
		// pattern opens would be open to the rest: `node_modules/.cache/` would let `.env` in.
		// A `!` pattern only takes files out, so it always applies, in its place in the order.
		let pathsByPatterns = Dictionary(grouping: ignored) { path in
			patterns.filter { $0.hasPrefix("!") || reaches($0, into: path) }
		}
		// A set, because a file and its folder can both be listed, each with patterns of its own.
		var files: Set<String> = []
		for (patterns, paths) in pathsByPatterns where patterns.contains(where: { !$0.hasPrefix("!") }) {
			// No batch is ever empty: without a path, git would search the whole repository.
			for batch in batches(of: paths.map { ":(literal)\($0)" }) {
				try await files.formUnion(
					listFiles(patterns.map { "--exclude=\($0)" } + ["--"] + batch, at: repositoryPath)
				)
			}
		}
		return files.filter { !$0.hasSuffix("/") || isClone($0, in: repositoryPath) }
	}

	/// Whether a nested repository holds its own git directory. A linked worktree has a `.git` file
	/// instead: those under `.claude/worktrees/` are this repository's own and are never copied.
	private static func isClone(_ folder: String, in repositoryPath: String) -> Bool {
		var isDirectory: ObjCBool = false
		return FileManager.default.fileExists(atPath: "\(repositoryPath)/\(folder).git", isDirectory: &isDirectory)
			&& isDirectory.boolValue
	}

	private static func batches(of pathspecs: [String]) -> [[String]] {
		var batches: [[String]] = []
		var size = 0
		for pathspec in pathspecs {
			let length = pathspec.utf8.count + 1
			if batches.isEmpty || size + length > maximumPathspecBytes {
				batches.append([])
				size = 0
			}
			batches[batches.count - 1].append(pathspec)
			size += length
		}
		return batches
	}

	private static func listFiles(_ arguments: [String], at repositoryPath: String) async throws -> [String] {
		let result = await ProcessRunner.runGit(
			arguments: ["ls-files", "-z", "--others", "--ignored"] + arguments,
			at: repositoryPath
		)
		guard result.success else {
			throw ListingError(message: result.trimmedError)
		}
		return result.outputString.split(separator: "\0").map(String.init)
	}

	struct ListingError: LocalizedError {
		let message: String
		var errorDescription: String? { message }
	}
}
