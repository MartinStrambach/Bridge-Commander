import Foundation
import ProcessExecution
import Testing

@testable import GitCore

@Suite("GitBranchReviewHelper — a whole branch against its base")
struct GitBranchReviewHelperTests {

	/// A repository on `feature`, one commit ahead of `main`, whose base commit holds `kept.txt`,
	/// `edited.txt`, `gone.txt` and `old-name.txt`.
	private struct Fixture {
		let root: String
		var origin: String { root + "/origin.git" }
		var repo: String { root + "/repo" }

		init(withRemote: Bool = true) async throws {
			root = NSTemporaryDirectory() + "GitBranchReviewHelperTests-" + UUID().uuidString
			try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
			try await git(at: root, "init", "--initial-branch=main", "repo")
			try await git("config", "user.email", "test@example.com")
			try await git("config", "user.name", "Test")
			try await git("config", "commit.gpgsign", "false")
			try write("kept\n", to: "kept.txt")
			try write("one\ntwo\nthree\n", to: "edited.txt")
			try write("gone\n", to: "gone.txt")
			try write((1...20).map { "line \($0)\n" }.joined(), to: "old-name.txt")
			try write("ignored.txt\n", to: ".gitignore")
			try await commitAll("base")
			if withRemote {
				try await git(at: root, "init", "--bare", "--initial-branch=main", "origin.git")
				try await git("remote", "add", "origin", origin)
				try await git("push", "-u", "origin", "main")
			}
			try await git("checkout", "--no-track", "-b", "feature")
			try write("one\nTWO\nthree\n", to: "edited.txt")
			try await commitAll("feature")
		}

		func write(_ text: String, to file: String) throws {
			try text.write(toFile: repo + "/" + file, atomically: true, encoding: .utf8)
		}

		func commitAll(_ message: String) async throws {
			try await git("add", "-A")
			try await git("commit", "--allow-empty", "-m", message)
		}

		@discardableResult
		func git(_ arguments: String...) async throws -> String {
			try await run(arguments, at: repo)
		}

		@discardableResult
		func git(at path: String, _ arguments: String...) async throws -> String {
			try await run(arguments, at: path)
		}

		private func run(_ arguments: [String], at path: String) async throws -> String {
			let result = await ProcessRunner.runGit(arguments: arguments, at: path)
			guard result.success else {
				throw GitError.logFailed("git \(arguments.joined(separator: " ")): \(result.errorString)")
			}
			return result.trimmedOutput
		}

		func review(_ target: BranchReviewTarget = BranchReviewTarget()) async -> Result<GitBranchReview, GitBranchReviewProblem> {
			await GitBranchReviewHelper.fetchReview(at: repo, target: target)
		}

		func diffResult(_ file: FileChange, in review: GitBranchReview) async -> Result<FileDiff?, GitFileDiffFailure> {
			await GitBranchReviewHelper.fetchFileDiff(at: repo, file: file, mergeBase: review.base.mergeBase)
		}

		func diff(_ file: FileChange, in review: GitBranchReview) async throws -> FileDiff? {
			try await diffResult(file, in: review).get()
		}

		/// Every listed file's changed lines, by path.
		func changedLinesByPath(in review: GitBranchReview) async throws -> [String: [String]] {
			var lines: [String: [String]] = [:]
			for file in review.files {
				let diff = try await diff(file, in: review)
				lines[file.path] = (diff?.hunks ?? []).flatMap(\.lines).filter { $0.type != .context }.map(\.rawLine)
				let ids = (diff?.hunks ?? []).map(\.id)
				#expect(Set(ids).count == ids.count, "hunk ids are unique")
			}
			return lines
		}

		/// Runs git with `input`, for names that no Swift string can hold.
		func git(_ arguments: [String], input: Data) async throws {
			let result = await ProcessRunner.run(
				executableURL: URL(filePath: "/usr/bin/git"),
				arguments: arguments,
				currentDirectory: URL(filePath: repo),
				standardInput: input
			)
			try #require(result.success, "\(result.errorString)")
		}

		func remove() {
			try? FileManager.default.removeItem(atPath: root)
		}
	}

	private func changedLines(_ diff: FileDiff?) -> [String] {
		(diff?.hunks ?? []).flatMap(\.lines).filter { $0.type != .context }.map(\.rawLine)
	}

	// MARK: - Files

	@Test("commits, staged, unstaged and untracked work show together, ignored files do not")
	func committedAndUncommittedTogether() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		try fixture.write("one\nTWO\nTHREE\n", to: "edited.txt")
		try await fixture.git("rm", "gone.txt")
		try await fixture.git("mv", "old-name.txt", "new-name.txt")
		try fixture.write("a\nb\n", to: "new file ž.txt")
		try fixture.write("secret\n", to: "ignored.txt")

		let review = try await fixture.review().get()

		#expect(review.files == [
			FileChange(path: "edited.txt", status: .modified, addedLines: 2, removedLines: 2),
			FileChange(path: "gone.txt", status: .deleted, addedLines: 0, removedLines: 1),
			FileChange(path: "new file ž.txt", status: .added, addedLines: 2, removedLines: 0),
			FileChange(path: "new-name.txt", status: .renamed, oldPath: "old-name.txt", addedLines: 0, removedLines: 0),
		])
		#expect(review.branch == "feature")
		#expect(review.base.name == "origin/main")
		#expect(!review.base.isPullRequestTarget)
		#expect(!review.isOnBaseBranch)
	}

	@Test("a file's diff spans the commit and the edit on top of it, numbered as on disk")
	func diffSpansCommitAndEdit() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		try fixture.write("zero\none\nTWO\nthree\n", to: "edited.txt")
		let review = try await fixture.review().get()

		let diff = try await fixture.diff(#require(review.files.first), in: review)

		#expect(changedLines(diff) == ["+zero", "-two", "+TWO"])
		#expect(diff?.hunks.flatMap(\.lines).first { $0.rawLine == "+TWO" }?.newLineNumber == 3)
	}

	@Test("an untracked file shows its content as added, a renamed one only what changed in it")
	func untrackedAndRenamedDiffs() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		try fixture.write("a\nb\n", to: "untracked.txt")
		try await fixture.git("mv", "old-name.txt", "new-name.txt")
		try fixture.write((1...20).map { $0 == 5 ? "five\n" : "line \($0)\n" }.joined(), to: "new-name.txt")
		let review = try await fixture.review().get()
		let files = Dictionary(uniqueKeysWithValues: review.files.map { ($0.path, $0) })

		let untracked = try await fixture.diff(#require(files["untracked.txt"]), in: review)
		#expect(changedLines(untracked) == ["+a", "+b"])
		let renamed = try await fixture.diff(#require(files["new-name.txt"]), in: review)
		#expect(changedLines(renamed) == ["-line 5", "+five"])
	}

	@Test("a name with pathspec characters brings no other file's diff along")
	func literalPathspec() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		try fixture.write("route\n", to: "[id].tsx")
		try fixture.write("other\n", to: "i.tsx")
		try await fixture.commitAll("routes")
		let review = try await fixture.review().get()

		let diff = try await fixture.diff(#require(review.files.first { $0.path == "[id].tsx" }), in: review)

		#expect(changedLines(diff) == ["+route"])
	}

	@Test("a file put back as it was has no diff")
	func revertedFileHasNoDiff() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		let review = try await fixture.review().get()
		try fixture.write("one\ntwo\nthree\n", to: "edited.txt")

		#expect(try await fixture.diff(#require(review.files.first), in: review) == nil)
		#expect(try await fixture.review().get().files.isEmpty)
	}

	// MARK: - A file and a folder of the same name

	@Test("a file turned into a folder keeps to its own lines", arguments: [false, true])
	func fileTurnedFolder(isStaged: Bool) async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		try await fixture.git("rm", "gone.txt")
		try FileManager.default.createDirectory(atPath: fixture.repo + "/gone.txt", withIntermediateDirectories: true)
		try fixture.write("a\n", to: "gone.txt/a")
		try fixture.write("b\n", to: "gone.txt/b")
		if isStaged {
			try await fixture.git("add", "-A")
		}
		let review = try await fixture.review().get()

		let lines = try await fixture.changedLinesByPath(in: review)
		#expect(lines == [
			"edited.txt": ["-two", "+TWO"], "gone.txt": ["-gone"], "gone.txt/a": ["+a"], "gone.txt/b": ["+b"],
		])
	}

	@Test("a folder turned into a file keeps to its own lines", arguments: [false, true])
	func folderTurnedFile(isStaged: Bool) async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		try FileManager.default.createDirectory(atPath: fixture.repo + "/folder", withIntermediateDirectories: true)
		try fixture.write("a\n", to: "folder/a")
		try fixture.write("b\n", to: "folder/b")
		try await fixture.commitAll("folder")
		try await fixture.git("branch", "develop")
		try await fixture.git("rm", "-r", "folder")
		try fixture.write("now a file\n", to: "folder")
		if isStaged {
			try await fixture.git("add", "-A")
		}
		let review = try await fixture.review(BranchReviewTarget(pullRequestTarget: "develop")).get()

		let lines = try await fixture.changedLinesByPath(in: review)
		#expect(lines == ["folder": ["+now a file"], "folder/a": ["-a"], "folder/b": ["-b"]])
	}

	@Test("a submodule replaced by plain files keeps to its own lines")
	func submoduleTurnedFolder() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		let commit = String(repeating: "1", count: 40)
		try await fixture.git("update-index", "--add", "--cacheinfo", "160000,\(commit),vendor")
		try await fixture.git("commit", "-m", "submodule")
		try await fixture.git("branch", "develop")
		try await fixture.git("rm", "--cached", "vendor")
		try FileManager.default.createDirectory(atPath: fixture.repo + "/vendor", withIntermediateDirectories: true)
		try fixture.write("a\n", to: "vendor/a")
		try fixture.write("b\n", to: "vendor/b")
		try await fixture.commitAll("vendored")
		// Replaces the headers by a log, in the user's configuration.
		try await fixture.git("config", "diff.submodule", "log")
		let review = try await fixture.review(BranchReviewTarget(pullRequestTarget: "develop")).get()

		let lines = try await fixture.changedLinesByPath(in: review)
		#expect(lines == ["vendor": ["-Subproject commit \(commit)"], "vendor/a": ["+a"], "vendor/b": ["+b"]])
	}

	@Test("a file moved into a folder of its own name is still one rename")
	func renamedBelowItself() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		try await fixture.git("mv", "old-name.txt", "moving")
		try FileManager.default.createDirectory(atPath: fixture.repo + "/old-name.txt", withIntermediateDirectories: true)
		try await fixture.git("mv", "moving", "old-name.txt/inner.txt")
		try fixture.write((1...20).map { $0 == 5 ? "five\n" : "line \($0)\n" }.joined(), to: "old-name.txt/inner.txt")
		let review = try await fixture.review().get()

		#expect(review.files.last?.oldPath == "old-name.txt")
		#expect(try await fixture.changedLinesByPath(in: review)["old-name.txt/inner.txt"] == ["-line 5", "+five"])
	}

	@Test("names git prints in quotes, and a configuration that changes the headers", arguments: [
		"quo\"te\\x.txt", "tab\there.txt", "žluť b.txt", "bell\u{07}\u{01}.txt",
	])
	func quotedNames(name: String) async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		try fixture.write("new\r\n", to: name)
		try await fixture.commitAll("name")
		try await fixture.git("config", "diff.noprefix", "true")
		try await fixture.git("config", "color.ui", "always")
		let review = try await fixture.review().get()
		let file = try #require(review.files.first { $0.path == name })

		#expect(try await fixture.diff(file, in: review)?.hunks.first?.lines.count == 1)
	}

	@Test("a file turned into a symbolic link shows both")
	func typeChange() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		try FileManager.default.removeItem(atPath: fixture.repo + "/gone.txt")
		try FileManager.default.createSymbolicLink(atPath: fixture.repo + "/gone.txt", withDestinationPath: "kept.txt")
		let review = try await fixture.review().get()

		#expect(try await fixture.changedLinesByPath(in: review)["gone.txt"] == ["-gone", "+kept.txt"])
	}

	@Test("an untracked symbolic link shows its destination, exactly as git does once it is tracked", arguments: [
		"kept.txt", "folder", "nowhere", "a folder/with spaces.txt",
	])
	func untrackedLink(destination: String) async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		try fixture.write("one\ntwo\n", to: "kept.txt")
		try FileManager.default.createDirectory(atPath: fixture.repo + "/folder", withIntermediateDirectories: true)
		try fixture.write("inside\n", to: "folder/inside.txt")
		try FileManager.default.createSymbolicLink(
			atPath: fixture.repo + "/link",
			withDestinationPath: destination
		)

		var shown: [[DiffLine]] = []
		for isTracked in [false, true] {
			if isTracked {
				try await fixture.git("add", "link")
			}
			let review = try await fixture.review().get()
			let file = try #require(review.files.first { $0.path == "link" })
			#expect(file == FileChange(path: "link", status: .added, addedLines: 1, removedLines: 0))
			let diff = try #require(try await fixture.diff(file, in: review))
			#expect(!diff.isBinary)
			shown.append(diff.hunks.flatMap(\.lines))
		}

		for lines in shown {
			#expect(lines.map(\.rawLine) == ["+" + destination])
			#expect(lines.map(\.newLineNumber) == [1])
			#expect(lines.map(\.hasNoNewlineAtEndOfFile) == [true])
		}
	}

	// MARK: - Diffs that cannot be read

	@Test("a diff git cannot read is a failure with its message, not a file without changes")
	func unreadableDiff() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		let review = try await fixture.review().get()
		let blob = try await fixture.git("rev-parse", "main:edited.txt")
		try FileManager.default.removeItem(atPath: fixture.repo + "/.git/objects/\(blob.prefix(2))/\(blob.dropFirst(2))")

		guard case let .failure(failure) = try await fixture.diffResult(#require(review.files.first), in: review) else {
			Issue.record("expected a failure")
			return
		}
		#expect(failure.message.contains(blob))
	}

	@Test("an untracked file without read permission is a failure")
	func unreadableUntrackedFile() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		try fixture.write("secret\n", to: "locked.txt")
		try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: fixture.repo + "/locked.txt")
		let review = try await fixture.review().get()
		let file = try #require(review.files.first { $0.path == "locked.txt" })

		guard case .failure = await fixture.diffResult(file, in: review) else {
			Issue.record("expected a failure")
			return
		}
	}

	@Test("a text conversion is not applied, so the numbers are the file's own")
	func noTextconv() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		try fixture.write("*.txt diff=upper\n", to: ".gitattributes")
		try await fixture.git("config", "diff.upper.textconv", "echo converted; echo; cat")
		let review = try await fixture.review().get()
		let file = try #require(review.files.first { $0.path == "edited.txt" })

		let line = try await fixture.diff(file, in: review)?.hunks.flatMap(\.lines).first { $0.type == .addition }
		#expect(line?.rawLine == "+TWO")
		#expect(line?.newLineNumber == 2)
	}

	@Test("a name that is not UTF-8 does not hide the other files, and says it cannot be shown", arguments: [false, true])
	func nameNotUTF8(quotesPaths: Bool) async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		let blob = try await fixture.git("rev-parse", "main:kept.txt")
		try await fixture.git(
			["update-index", "-z", "--index-info"],
			input: Data("100644 \(blob)\tcaf".utf8) + Data([0xE9]) + Data(".txt\0".utf8)
		)
		try await fixture.git("commit", "-m", "odd name")
		try await fixture.git("branch", "develop")
		try await fixture.git("config", "core.quotePath", "\(quotesPaths)")
		// The odd file is not on disk (APFS refuses its name), so it counts as deleted.
		try fixture.write("changed\n", to: "kept.txt")

		let review = try await fixture.review(BranchReviewTarget(pullRequestTarget: "develop")).get()

		#expect(review.files.map(\.path) == ["caf\u{FFFD}.txt", "kept.txt"])
		#expect(try await changedLines(fixture.diff(review.files[1], in: review)) == ["-kept", "+changed"])
		guard case .failure = await fixture.diffResult(review.files[0], in: review) else {
			Issue.record("expected a failure")
			return
		}
	}

	// MARK: - Base

	@Test("what the base got since is not the branch's, also when the local base is behind")
	func baseMovedOn() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		// origin/main gets a commit that local main does not, and feature merges it.
		try await fixture.git("checkout", "-b", "elsewhere", "main")
		try fixture.write("theirs\n", to: "theirs.txt")
		try await fixture.commitAll("theirs")
		try await fixture.git("push", "origin", "elsewhere:main")
		try await fixture.git("checkout", "feature")
		#expect(try await fixture.review().get().files.map(\.path) == ["edited.txt"])

		try await fixture.git("merge", "origin/main")
		#expect(try await fixture.review().get().files.map(\.path) == ["edited.txt"])
	}

	@Test("the PR's target wins over the default branch")
	func pullRequestTarget() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		try await fixture.git("branch", "develop", "feature")

		let review = try await fixture.review(BranchReviewTarget(
			pullRequestTarget: "develop",
			configuredDefaultBranch: "main"
		)).get()

		#expect(review.base.name == "develop", "there is no origin/develop")
		#expect(review.base.isPullRequestTarget)
		#expect(review.files.isEmpty)
	}

	@Test("a base that is not here is named rather than replaced", arguments: [
		BranchReviewTarget(pullRequestTarget: "develop"),
		BranchReviewTarget(configuredDefaultBranch: "develop"),
		BranchReviewTarget(pullRequestTarget: "--all"),
	])
	func missingBase(target: BranchReviewTarget) async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }

		#expect(await fixture.review(target) == .failure(.baseNotFound(
			branch: target.pullRequestTarget ?? "develop",
			isPullRequestTarget: target.pullRequestTarget != nil
		)))
	}

	// MARK: - Awkward repositories

	@Test("without a remote the local default branch is the base")
	func noRemote() async throws {
		let fixture = try await Fixture(withRemote: false)
		defer { fixture.remove() }

		let review = try await fixture.review().get()
		#expect(review.base.name == "main")
		#expect(review.files.map(\.path) == ["edited.txt"])
	}

	@Test("a detached HEAD is compared like a branch, and has no branch name")
	func detachedHead() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		try await fixture.git("checkout", "--detach")

		let review = try await fixture.review().get()
		#expect(review.branch == nil)
		#expect(!review.isOnBaseBranch)
		#expect(review.files.map(\.path) == ["edited.txt"])
	}

	@Test("on the base branch itself only what its remote does not have shows")
	func onBaseBranch() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		try await fixture.git("checkout", "main")
		#expect(try await fixture.review().get().files.isEmpty)

		try fixture.write("unpushed\n", to: "kept.txt")
		try await fixture.commitAll("unpushed")
		let review = try await fixture.review().get()
		#expect(review.isOnBaseBranch)
		#expect(review.files.map(\.path) == ["kept.txt"])
		#expect(review.unpushedCount == 1)
	}

	@Test("a stopped rebase keeps the branch's name and is reported")
	func rebaseInProgress() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		try await fixture.git("checkout", "main")
		try fixture.write("one\nzwei\nthree\n", to: "edited.txt")
		try await fixture.commitAll("conflicting")
		try await fixture.git("push", "origin", "main")
		try await fixture.git("checkout", "feature")
		_ = try? await fixture.git("rebase", "main")

		let review = try await fixture.review().get()
		#expect(review.isRebaseInProgress)
		#expect(!review.isMergeInProgress)
		#expect(review.branch == "feature")
		#expect(review.files.map(\.path) == ["edited.txt"], "the conflicted file is listed once")
	}

	@Test("a stopped merge is reported")
	func mergeInProgress() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		try await fixture.git("checkout", "main")
		try fixture.write("one\nzwei\nthree\n", to: "edited.txt")
		try await fixture.commitAll("conflicting")
		try await fixture.git("checkout", "feature")
		_ = try? await fixture.git("merge", "main")

		let review = try await fixture.review().get()
		#expect(review.isMergeInProgress)
		#expect(!review.isRebaseInProgress)
		#expect(review.files.map(\.path) == ["edited.txt"])
	}

	@Test("a branch that shares no commit with the base says so")
	func noCommonHistory() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		try await fixture.git("checkout", "--orphan", "fresh")
		#expect(await fixture.review() == .failure(.noCommits))

		try await fixture.commitAll("unrelated")
		#expect(await fixture.review() == .failure(.noCommonHistory(baseName: "origin/main")))
	}

	@Test("a folder git cannot read is a failure, not an empty branch")
	func notARepository() async throws {
		let folder = NSTemporaryDirectory() + "GitBranchReviewHelperTests-" + UUID().uuidString
		try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(atPath: folder) }

		let result = await GitBranchReviewHelper.fetchReview(at: folder, target: BranchReviewTarget())
		guard case .failure(.gitFailed) = result else {
			Issue.record("expected a git failure, got \(result)")
			return
		}
	}

	// MARK: - Lines of Other Commits

	private func position(
		_ path: String,
		_ lines: ClosedRange<Int>,
		_ revision: GitLinePosition.Revision,
		_ side: GitLinePosition.Side = .new
	) -> GitLinePosition {
		GitLinePosition(path: path, lines: lines, revision: revision, side: side)
	}

	@Test("lines of a commit are found on disk, past later commits and uncommitted edits")
	func locatesLinesOnDisk() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		let text = (1...20).map { "line \($0)" }
		try fixture.write(text.joined(separator: "\n") + "\n", to: "a b.txt")
		try await fixture.commitAll("commented on")
		let commit = try await fixture.git("rev-parse", "HEAD")
		// Would join the two changes below into one hunk.
		try await fixture.git("config", "diff.interHunkContext", "50")
		try await fixture.git("config", "diff.noprefix", "true")
		try fixture.write((["new 1", "new 2"] + text).joined(separator: "\n") + "\n", to: "a b.txt")
		try await fixture.commitAll("two lines on top")
		var edited = ["new 1", "new 2"] + text
		edited[11] = "edited" // line 10 of the commit
		try fixture.write(edited.joined(separator: "\n") + "\n", to: "a b.txt")

		let positions = [
			position("a b.txt", 3...5, .commit(commit)),
			position("a b.txt", 10...10, .commit(commit)),
			position("a b.txt", 9...11, .commit(commit)),
			position("edited.txt", 2...2, .commit(commit)),
		]
		let mergeBase = try await fixture.review().get().base.mergeBase
		let places = await GitBranchReviewHelper.locateLines(at: fixture.repo, positions: positions, mergeBase: mergeBase)

		#expect(positions.map { places[$0] } == [
			.unchanged(5...7),
			.changed(near: 12),
			.changed(near: 13),
			.unchanged(2...2),
		])
	}

	@Test("removed lines are found in the commit the branch left its base at")
	func locatesRemovedLines() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		let head = try await fixture.git("rev-parse", "HEAD")
		let oldBase = try await fixture.git("rev-parse", "main")
		// The base moves on and the branch takes it in, which the host does not know yet.
		try await fixture.git("checkout", "main")
		try fixture.write("zero\none\ntwo\nthree\n", to: "edited.txt")
		try await fixture.commitAll("a line on top")
		try await fixture.git("push", "origin", "main")
		try await fixture.git("checkout", "feature")
		try await fixture.git("merge", "main")

		let positions = [
			position("edited.txt", 2...2, .mergeBase(head, oldBase), .old),
			position("edited.txt", 2...2, .commit(oldBase), .old),
		]
		let mergeBase = try await fixture.review().get().base.mergeBase
		let places = await GitBranchReviewHelper.locateLines(at: fixture.repo, positions: positions, mergeBase: mergeBase)
		#expect(mergeBase != oldBase)
		#expect(positions.map { places[$0] } == [.unchanged(3...3), .unchanged(3...3)])
	}

	@Test("a commit that is not here, or is no commit's name, leaves its lines unknown", arguments: [
		"0123456789012345678901234567890123456789", "--output=x", "HEAD", "",
	])
	func unknownCommit(name: String) async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		let lines = position("edited.txt", 1...1, .commit(name))
		let places = await GitBranchReviewHelper.locateLines(at: fixture.repo, positions: [lines], mergeBase: "main")
		#expect(places == [lines: .unknown])
	}

	@Test("a removed line of a renamed file is found under the file's old name")
	func locatesRemovedLineOfRenamedFile() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		let oldBase = try await fixture.git("rev-parse", "main")
		try await fixture.git("mv", "old-name.txt", "new name.txt")
		try await fixture.commitAll("rename")
		let head = try await fixture.git("rev-parse", "HEAD")
		try await fixture.git("checkout", "main")
		try fixture.write((["zero"] + (1...20).map { "line \($0)" }).joined(separator: "\n") + "\n", to: "old-name.txt")
		try await fixture.commitAll("a line on top")
		try await fixture.git("push", "origin", "main")
		try await fixture.git("checkout", "feature")
		try await fixture.git("merge", "main")

		// The host may name the file either way.
		let positions = ["new name.txt", "old-name.txt"].map { position($0, 4...5, .mergeBase(head, oldBase), .old) }
		let mergeBase = try await fixture.review().get().base.mergeBase
		let places = await GitBranchReviewHelper.locateLines(at: fixture.repo, positions: positions, mergeBase: mergeBase)
		#expect(positions.map { places[$0] } == [.unchanged(5...6), .unchanged(5...6)])
	}

	@Test("a cancelled search starts no more git")
	func cancelledSearch() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		let lines = try await position("kept.txt", 1...1, .commit(fixture.git("rev-parse", "HEAD")))
		let places = await Task {
			withUnsafeCurrentTask { $0?.cancel() }
			return await GitBranchReviewHelper.locateLines(at: fixture.repo, positions: [lines], mergeBase: "main")
		}.value
		#expect(places.isEmpty)
	}

	@Test("lines of a file the commit does not have are unknown, not unchanged")
	func locatesLineOfMissingFile() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		let commit = try await fixture.git("rev-parse", "HEAD")
		try fixture.write("one\ntwo\n", to: "later.txt")
		try await fixture.commitAll("later")
		let positions = [
			position("later.txt", 1...1, .commit(commit)),
			position("never.txt", 1...1, .commit(commit)),
			position("never.txt", 1...1, .mergeBase(commit, commit), .old),
			position("kept.txt", 1...1, .commit(commit)),
		]
		let places = await GitBranchReviewHelper.locateLines(at: fixture.repo, positions: positions, mergeBase: commit)
		#expect(positions.map { places[$0] } == [.unknown, .unknown, .unknown, .unchanged(1...1)])
	}

	@Test("a line of a file that is gone is near its beginning")
	func locatesLineOfRemovedFile() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		let commit = try await fixture.git("rev-parse", "HEAD")
		try await fixture.git("rm", "old-name.txt")
		let lines = position("old-name.txt", 7...7, .commit(commit))
		let places = await GitBranchReviewHelper.locateLines(at: fixture.repo, positions: [lines], mergeBase: "main")
		#expect(places == [lines: .changed(near: 1)])
	}
}

@Suite("Line numbers across a diff")
struct GitLineMapTests {
	/// Line 3 replaced by three, two lines put in after line 5, lines 8 and 9 removed.
	private let map = GitLineMap(parts: [
		"index 1..2\n@@ -3 +3,3 @@ func f() {\n-old\n+a\n+b\n+c\n@@ -5,0 +8,2 @@\n+d\n+e\n@@ -8,2 +11,0 @@\n-g\n-h\n",
	])

	@Test("every line has a place", arguments: [
		(1...2, .unchanged(1...2)),
		(3...3, .changed(near: 3)),
		(4...5, .unchanged(6...7)),
		// The same lines, but something is between them now.
		(5...6, .changed(near: 10)),
		(6...7, .unchanged(10...11)),
		(8...9, .changed(near: 11)),
		(10...10, .unchanged(12...12)),
		(7...10, .changed(near: 12)),
	] as [(ClosedRange<Int>, GitLinePlace)])
	func places(lines: ClosedRange<Int>, place: GitLinePlace) {
		#expect(map.place(of: lines) == place)
	}

	@Test("without changes every line stays")
	func noChanges() {
		#expect(GitLineMap(parts: []).place(of: 4...9) == .unchanged(4...9))
	}
}
