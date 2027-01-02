import Foundation
import ProcessExecution

/// Compares the working tree with the commit the branch left its base branch at, so committed and
/// uncommitted work show together and the new side's line numbers are those of the files on disk.
public nonisolated enum GitBranchReviewHelper {

	// MARK: - Fetch Review

	/// The files the branch changed. Their diffs are not read here: see `fetchFileDiff`.
	public static func fetchReview(
		at path: String,
		target: BranchReviewTarget
	) async -> Result<GitBranchReview, GitBranchReviewProblem> {
		let status = await GitStatusDetector.getStatus(at: path)
		guard status.didSucceed else {
			return .failure(.gitFailed("git could not read the status of this repository."))
		}
		guard let head = status.headOid else {
			return .failure(.noCommits)
		}

		switch await resolveBase(at: path, head: head, target: target) {
		case let .failure(problem):
			return .failure(problem)

		case let .success(base):
			return await fetchFiles(at: path, mergeBase: base.mergeBase).map { files in
				GitBranchReview(
					base: base,
					files: files,
					branch: status.branch,
					isRebaseInProgress: GitMergeDetector.ongoingOperation(at: path) == .rebase,
					isMergeInProgress: GitMergeDetector.isMergeInProgress(at: path),
					unpushedCount: status.unpushedCount
				)
			}
		}
	}

	// MARK: - Fetch Diff

	/// The diff of one file between `mergeBase` and the working tree, or nil when there is none.
	public static func fetchFileDiff(
		at path: String,
		file: FileChange,
		mergeBase: String
	) async -> Result<FileDiff?, GitFileDiffFailure> {
		// Without an old path the list knows of no rename, and git must not find one among only
		// these paths. With one, git recognises it only when both are in the pathspec.
		let result = await runDiff(
			file.oldPath == nil ? ["--no-renames"] : [],
			mergeBase: mergeBase,
			paths: [file.oldPath, file.path].compactMap(\.self),
			at: path
		)
		guard result.success else {
			return .failure(GitFileDiffFailure(message: result.lossyError))
		}

		let sections = GitDiffSections(result.output)
		let parts = file.oldPath.flatMap { sections.parts(from: $0, to: file.path) }
			// A file edited further may no longer count as renamed.
			?? sections.parts(from: file.path, to: file.path)
		guard let parts else {
			guard !file.path.contains("\u{FFFD}"), file.oldPath?.contains("\u{FFFD}") != true else {
				return .failure(GitFileDiffFailure(message: "The file's name is not valid UTF-8."))
			}

			// git prints nothing for a file it does not track, which the list shows as added.
			return file.status == .added ? await untrackedFileDiff(at: path, file: file) : .success(nil)
		}

		if parts.contains(where: GitBinaryDiffDetector.isBinaryDiff) {
			let imageDiff = await GitImageDiffLoader.load(at: path, file: file, mergeBase: mergeBase)
			return .success(FileDiff(fileChange: file, hunks: [], isBinary: true, imageDiff: imageDiff))
		}
		return .success(FileDiff(fileChange: file, hunks: parts.flatMap(GitDiffHunkParser.parse), isBinary: false))
	}

	private static func untrackedFileDiff(
		at path: String,
		file: FileChange
	) async -> Result<FileDiff?, GitFileDiffFailure> {
		if let linkDiff = untrackedLinkDiff(at: path, file: file) {
			return .success(linkDiff)
		}

		let fullPath = (path as NSString).appendingPathComponent(file.path)
		guard !FileManager.default.fileExists(atPath: fullPath) || FileManager.default.isReadableFile(atPath: fullPath) else {
			return .failure(GitFileDiffFailure(message: "There is no permission to read this file."))
		}
		return await .success(GitStagingHelper.createUntrackedFileDiff(at: path, file: file, isStaged: false))
	}

	/// The diff of an untracked symbolic link, nil for anything else. git stores a link as a file
	/// holding its destination. Followed instead, a link to a folder or to nothing has no diff, and
	/// one to a file shows that file's content as the link's.
	private static func untrackedLinkDiff(at path: String, file: FileChange) -> FileDiff? {
		let fullPath = (path as NSString).appendingPathComponent(file.path)
		return (try? FileManager.default.destinationOfSymbolicLink(atPath: fullPath)).map {
			GitStagingHelper.addedFileDiff(file: file, content: $0)
		}
	}

	private static func untrackedLineStats(at path: String, file: FileChange) -> GitLineStats? {
		if let linkDiff = untrackedLinkDiff(at: path, file: file) {
			return GitLineStats(added: linkDiff.hunks.reduce(0) { $0 + $1.lines.count }, removed: 0)
		}
		return GitStagingHelper.untrackedLineStats(at: path, file: file)
	}

	// MARK: - Locate Lines

	/// Where lines of other commits are in the branch's diff: on disk, or in `mergeBase`. Every
	/// position gets an answer, unless the task is cancelled.
	public static func locateLines(
		at path: String,
		positions: [GitLinePosition],
		mergeBase: String
	) async -> [GitLinePosition: GitLinePlace] {
		struct Comparison: Hashable {
			let revision: GitLinePosition.Revision
			let side: GitLinePosition.Side
		}

		var places: [GitLinePosition: GitLinePlace] = [:]
		// One after another: there are as many as commits that were commented on, which is few.
		for (comparison, positions) in Dictionary(
			grouping: Set(positions),
			by: { Comparison(revision: $0.revision, side: $0.side) }
		) {
			// A cancelled task stops only the git that is running, not the ones after it.
			guard !Task.isCancelled else {
				break
			}

			let maps = await lineMaps(
				from: comparison.revision,
				to: comparison.side == .old ? mergeBase : nil,
				paths: Set(positions.map(\.path)),
				at: path
			)
			for position in positions {
				places[position] = maps[position.path]?.place(of: position.lines) ?? .unknown
			}
		}
		return places
	}

	/// How the lines of `paths` moved between two commits, or since one when `commit` is nil. A file
	/// git cannot tell it for is left out.
	private static func lineMaps(
		from revision: GitLinePosition.Revision,
		to commit: String?,
		paths: Set<String>,
		at path: String
	) async -> [String: GitLineMap] {
		guard let origin = await resolve(revision, at: path) else {
			return [:]
		}

		let names = Task.isCancelled ? [:] : await names(of: paths, in: origin, revision: revision, at: path)
		guard !names.isEmpty, !Task.isCancelled, let sections = await sections(
			from: origin,
			to: commit,
			paths: Set(names.values).sorted(),
			at: path
		) else {
			return [:]
		}
		return names.mapValues { GitLineMap(parts: sections.parts(from: $0, to: $0) ?? []) }
	}

	/// What each of `paths` is called in `origin`. Without this, a file that is not there has no diff
	/// either and would pass for an unchanged one. A merge base's file may have been renamed by the
	/// first of the two commits, whose name for it is then the one given.
	private static func names(
		of paths: Set<String>,
		in origin: String,
		revision: GitLinePosition.Revision,
		at path: String
	) async -> [String: String] {
		let tree = await ProcessRunner.runGit(
			arguments: ["--literal-pathspecs", "ls-tree", "-r", "-z", "--name-only", "--full-tree", origin, "--"]
				+ paths.sorted(),
			at: path
		)
		guard tree.success else {
			return [:]
		}

		let present = Set(tree.lossyOutput.split(separator: "\0").map(String.init)).intersection(paths)
		var names = Dictionary(uniqueKeysWithValues: present.map { ($0, $0) })
		if present.count < paths.count, case let .mergeBase(head, _) = revision {
			// Of the whole tree: with paths, git does not see where a file came from.
			let renames = await runDiff(["--name-status", "-z"], mergeBase: origin, to: head, at: path)
			for file in GitCommitDiffHelper.parseNameStatus(renames.success ? renames.lossyOutput : "")
				where file.status == .renamed && names[file.path] == nil && paths.contains(file.path) {
				names[file.path] = file.oldPath
			}
		}
		return names
	}

	/// What changed in `paths` between two commits, or since one when `commit` is nil. Nil when git
	/// cannot tell.
	private static func sections(
		from origin: String,
		to commit: String?,
		paths: [String],
		at path: String
	) async -> GitDiffSections? {
		let result = await runDiff(
			// Without context the headers alone say which lines changed; the configuration could
			// otherwise join hunks that are near each other.
			["--no-renames", "--unified=0", "--inter-hunk-context=0"],
			mergeBase: origin,
			to: commit,
			paths: paths,
			at: path
		)
		return result.success ? GitDiffSections(result.output) : nil
	}

	private static func resolve(_ revision: GitLinePosition.Revision, at path: String) async -> String? {
		let names: [String]
		let arguments: [String]
		switch revision {
		case let .commit(name):
			names = [name]
			arguments = ["rev-parse", "--verify", "--quiet", "\(name)^{commit}"]
		case let .mergeBase(one, other):
			names = [one, other]
			arguments = ["merge-base", one, other]
		}
		// They come from the host, and must not pass for an option or another revision.
		guard names.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isHexDigit) }) else {
			return nil
		}

		let result = await ProcessRunner.runGit(arguments: arguments, at: path)
		return result.success && !result.trimmedOutput.isEmpty ? result.trimmedOutput : nil
	}

	// MARK: - Base

	private static func resolveBase(
		at path: String,
		head: String,
		target: BranchReviewTarget
	) async -> Result<GitBranchReview.Base, GitBranchReviewProblem> {
		let pullRequestTarget = target.pullRequestTarget?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
		let isPullRequestTarget = !pullRequestTarget.isEmpty
		let branch = isPullRequestTarget
			? pullRequestTarget
			: await GitDefaultBranchDetector.detectDefaultBranch(at: path, configured: target.configuredDefaultBranch)

		// The remote branch first: a local one that was not pulled for a while would make
		// everything merged since look like this branch's work.
		let candidates = [
			(ref: "refs/remotes/origin/\(branch)", name: "origin/\(branch)"),
			(ref: "refs/heads/\(branch)", name: branch),
		]
		for candidate in candidates {
			let commit = await ProcessRunner.runGit(
				arguments: ["rev-parse", "--verify", "--quiet", "\(candidate.ref)^{commit}"],
				at: path
			)
			guard commit.success, !commit.trimmedOutput.isEmpty else {
				continue
			}

			let mergeBase = await ProcessRunner.runGit(
				arguments: ["merge-base", head, commit.trimmedOutput],
				at: path
			)
			guard mergeBase.success, !mergeBase.trimmedOutput.isEmpty else {
				// git says nothing when the two simply have no commit in common.
				let error = mergeBase.trimmedError
				return .failure(error.isEmpty ? .noCommonHistory(baseName: candidate.name) : .gitFailed(error))
			}

			return .success(GitBranchReview.Base(
				branch: branch,
				name: candidate.name,
				mergeBase: mergeBase.trimmedOutput,
				isPullRequestTarget: isPullRequestTarget
			))
		}
		return .failure(.baseNotFound(branch: branch, isPullRequestTarget: isPullRequestTarget))
	}

	// MARK: - Files

	private static func fetchFiles(
		at path: String,
		mergeBase: String
	) async -> Result<[FileChange], GitBranchReviewProblem> {
		async let nameStatusTask = runDiff(["--name-status", "-z"], mergeBase: mergeBase, at: path)
		async let numstatTask = runDiff(["--numstat", "-z"], mergeBase: mergeBase, at: path)
		// `git diff` leaves out what git does not track. Read with `-z`, as `git status` quotes
		// unusual names.
		async let untrackedTask = ProcessRunner.runGit(
			arguments: ["ls-files", "--others", "--exclude-standard", "-z"],
			at: path
		)
		let (nameStatus, numstat, untracked) = await (nameStatusTask, numstatTask, untrackedTask)
		for result in [nameStatus, untracked] where !result.success {
			return .failure(.gitFailed(result.lossyError))
		}

		let stats = numstat.success ? GitNumstatParser.parse(numstat.lossyOutput) : [:]
		var files: [String: FileChange] = [:]
		for file in GitCommitDiffHelper.parseNameStatus(nameStatus.lossyOutput) {
			// An unmerged file can be listed a second time, as `U`.
			files[file.path] = files[file.path] ?? file.withLineStats(stats[file.path])
		}
		// A repository inside this one is listed as a folder, which has no diff. A file removed from
		// the index only is in both lists, and deleted is what committing would make it.
		for untrackedPath in untracked.lossyOutput.split(separator: "\0").map(String.init)
			where !untrackedPath.hasSuffix("/") && files[untrackedPath] == nil {
			let file = FileChange(path: untrackedPath, status: .added)
			files[untrackedPath] = file.withLineStats(untrackedLineStats(at: path, file: file))
		}
		return .success(files.values.sorted { $0.path < $1.path })
	}

	private static func runDiff(
		_ options: [String],
		mergeBase: String,
		to commit: String? = nil,
		paths: [String] = [],
		at path: String
	) async -> ProcessResult {
		await ProcessRunner.runGit(
			// Literal, or a file named `[id].tsx` would bring `i.tsx` along. The rest keeps the user's
			// configuration out of what is parsed here: a textconv or external diff numbers the lines
			// of its own output, and `GitDiffSections` needs plain headers.
			arguments: ["--literal-pathspecs", "-c", "core.quotePath=false", "diff", "--no-ext-diff", "--no-textconv"]
				+ ["--no-color", "--src-prefix=a/", "--dst-prefix=b/", "--submodule=short", "-M"]
				+ options + [mergeBase, commit].compactMap(\.self) + ["--"] + paths,
			at: path
		)
	}
}

private nonisolated extension ProcessResult {
	/// Lossy, because one file name that is not UTF-8 makes `outputString` empty, and with it the
	/// whole list.
	var lossyOutput: String {
		String(decoding: output, as: UTF8.self)
	}

	var lossyError: String {
		String(decoding: error, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
	}
}
