import Foundation
import ProcessExecution
import Testing
@testable import GitCore

@Suite("WorktreeFileCopier")
final class WorktreeFileCopierTests {
	private let fm = FileManager.default
	private let root: URL
	private let sourceRepo: URL
	private let worktree: URL

	init() async throws {
		root = fm.temporaryDirectory
			.appendingPathComponent("WorktreeFileCopierTests-\(UUID().uuidString)")
		sourceRepo = root.appendingPathComponent("repo")
		worktree = root.appendingPathComponent("worktree")
		try fm.createDirectory(at: sourceRepo, withIntermediateDirectories: true)
		try fm.createDirectory(at: worktree, withIntermediateDirectories: true)
		try await git("init", "--initial-branch=main")
	}

	deinit {
		try? FileManager.default.removeItem(at: root)
	}

	private func git(_ arguments: String...) async throws {
		let result = await ProcessRunner.runGit(arguments: arguments, at: sourceRepo.path)
		try #require(result.success, "\(result.errorString)")
	}

	private func ignore(_ patterns: String...) throws {
		try write(".gitignore", contents: patterns.joined(separator: "\n"))
	}

	private func write(_ paths: String..., contents: String = "content") throws {
		for path in paths {
			let url = sourceRepo.appendingPathComponent(path)
			try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
			try contents.write(to: url, atomically: true, encoding: .utf8)
		}
	}

	/// Copies with `patterns` in the settings.
	private func copy(_ patterns: String...) async -> WorktreeFileCopier.Result {
		await WorktreeFileCopier.copy(patterns: patterns, from: sourceRepo, to: worktree)
	}

	private func worktreeContents(of relativePath: String) throws -> String {
		try String(contentsOf: worktree.appendingPathComponent(relativePath), encoding: .utf8)
	}

	// MARK: - Patterns

	@Test("copies a file with its contents, creating its folders")
	func copiesFile() async throws {
		try ignore(".env")
		try write("Tuist/.env", contents: "TOKEN=x")

		let result = await copy("Tuist/.env")

		#expect(result == .init(copied: ["Tuist/.env"], unmatched: [], failed: []))
		#expect(try worktreeContents(of: "Tuist/.env") == "TOKEN=x")
	}

	@Test("copies what a folder holds", arguments: ["config/local", "config/local/", "/config/local"])
	func copiesFolder(pattern: String) async throws {
		try ignore("config/")
		try write("config/local/a.txt", "config/local/sub/b.txt", "config/other.txt")

		let result = await copy(pattern)

		#expect(result.copied == ["config/local/a.txt", "config/local/sub/b.txt"])
		#expect(!result.hasWarnings)
	}

	@Test("wildcards match, and a later ! takes files back out")
	func wildcardsAndNegation() async throws {
		try ignore(".env*")
		try write(".env", ".env.local", ".env.production", "app/.env")

		let result = await copy(".env*", "!.env.production")

		#expect(result == .init(copied: [".env", ".env.local", "app/.env"], unmatched: [], failed: []))
	}

	@Test("a pattern after the ! puts a file back")
	func laterPatternWins() async throws {
		try ignore(".env*")
		try write(".env", ".env.local")

		#expect(await copy(".env*", "!.env*", ".env.local").copied == [".env.local"])
	}

	@Test("a file several patterns match is copied once")
	func overlappingPatterns() async throws {
		try ignore("config/")
		try write("config/a.txt")

		let result = await copy("config/", "config/a.txt", "config/a.txt")

		#expect(result == .init(copied: ["config/a.txt"], unmatched: [], failed: []))
	}

	@Test("a file listed along with its folder is copied once", arguments: ["app/.env", "app/"])
	func overlappingPatternsInUnignoredFolder(pattern: String) async throws {
		try ignore(".env")
		try write(".env", "app/.env")

		let result = await copy(".env", pattern)

		#expect(result == .init(copied: [".env", "app/.env"], unmatched: [], failed: []))
	}

	@Test("special characters in names are taken literally")
	func specialCharacters() async throws {
		try ignore("local/", "*.secret")
		try write("local/$(touch x) [a]*.txt", "ž \"q\".secret")

		let result = await copy("local/", "*.secret")

		#expect(Set(result.copied) == ["local/$(touch x) [a]*.txt", "ž \"q\".secret"])
	}

	@Test("blank lines and comments are skipped without a warning")
	func skipsBlankLinesAndComments() async {
		#expect(await copy("", "   ", "# .env") == .init(copied: [], unmatched: [], failed: []))
	}

	// MARK: - .worktreeinclude

	@Test("the repository's .worktreeinclude selects files without any settings", arguments: ["\n", "\r\n"])
	func includeFile(newline: String) async throws {
		try ignore(".env*", "config/")
		try write(".env", ".env.local", "config/a", "config/b")
		try write(".worktreeinclude", contents: ["# Local setup", "", ".env*", "!.env.local", "config/a"]
			.joined(separator: newline))

		#expect(await copy() == .init(copied: [".env", "config/a"]))
	}

	@Test("settings add to the .worktreeinclude, each file copied once")
	func settingsAndIncludeFile() async throws {
		try ignore(".env", "config/")
		try write(".env", "config/a", "config/b")
		try write(".worktreeinclude", contents: ".env\nconfig/a")

		#expect(await copy("config/").copied == [".env", "config/a", "config/b"])
	}

	@Test("a ! takes nothing out of the other list")
	func negationStaysInItsList() async throws {
		try ignore(".env*")
		try write(".env", ".env.local")
		try write(".worktreeinclude", contents: ".env*\n!.env")

		#expect(await copy(".env", "!.env.local").copied == [".env", ".env.local"])
	}

	@Test("only a settings pattern that matches nothing is reported")
	func unmatchedPatternsOfBothLists() async throws {
		try ignore(".env")
		try write(".env")
		try write(".worktreeinclude", contents: ".env\nnot-everyone-has-this")

		#expect(await copy("gone.txt") == .init(copied: [".env"], unmatched: ["gone.txt"]))
	}

	@Test("a .worktreeinclude that cannot be read is reported, and the settings still apply")
	func unreadableIncludeFile() async throws {
		try ignore(".env")
		try write(".env")
		try fm.createDirectory(
			at: sourceRepo.appendingPathComponent(".worktreeinclude"),
			withIntermediateDirectories: true
		)

		let result = await copy(".env")

		#expect(result.copied == [".env"])
		#expect(result.failed.map(\.path) == [".worktreeinclude"])
	}

	// MARK: - What is left behind

	@Test("a tracked or merely untracked file is not copied, and its pattern is reported")
	func onlyIgnoredFiles() async throws {
		try ignore(".env")
		try write(".env", "tracked.txt", "untracked.txt")
		try await git("add", "tracked.txt")

		let result = await copy(".env", "tracked.txt", "untracked.txt", "gone.txt", "../outside.txt")

		#expect(result.copied == [".env"])
		#expect(result.unmatched == ["tracked.txt", "untracked.txt", "gone.txt", "../outside.txt"])
		#expect(result.failed.isEmpty)
		#expect(result.hasWarnings)
	}

	@Test("an ignored folder is searched only by a pattern that leads there")
	func ignoredFolders() async throws {
		try ignore("node_modules/", "vendor/", ".env")
		try write(".env", "node_modules/pkg/.env", "vendor/a/config.json", "vendor/a/index.js")

		#expect(await copy(".env").copied == [".env"])
		#expect(await copy("vendor/**/config.json").copied == ["vendor/a/config.json"])
	}

	@Test("a pattern that opens an ignored folder does not open it to the others")
	func patternsReachSeparately() async throws {
		try ignore("node_modules/")
		try write("node_modules/.cache/a", "node_modules/.cache/b", "node_modules/pkg/.env")

		let result = await copy(".env", "node_modules/.cache/*", "!b")

		#expect(result == .init(copied: ["node_modules/.cache/a"], unmatched: [".env"], failed: []))
	}

	@Test("a file cannot be left out of a folder matched whole, only out of its contents")
	func negationBelowMatchedFolder() async throws {
		try ignore("config/")
		try write("config/a", "config/b")

		#expect(await copy("config/*", "!config/a").copied == ["config/b"])
		try fm.removeItem(at: worktree.appendingPathComponent("config"))
		#expect(await copy("config/", "!config/a").copied == ["config/a", "config/b"])
	}

	@Test("this repository's worktrees in a copied folder stay behind")
	func nestedWorktree() async throws {
		try ignore(".claude/")
		try write(".claude/settings.local.json")
		try await git("-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false",
		              "commit", "--allow-empty", "-m", "base")
		try await git("worktree", "add", "-b", "feature", ".claude/worktrees/feature")

		#expect(await copy(".claude").copied == [".claude/settings.local.json"])
	}

	@Test("a clone in a copied folder is copied whole")
	func nestedClone() async throws {
		try ignore("vendor/")
		try write("vendor/notes", "vendor/lib/file.txt")
		try await git("init", "vendor/lib")

		#expect(await copy("vendor/").copied == ["vendor/lib/", "vendor/notes"])
		#expect(try worktreeContents(of: "vendor/lib/file.txt") == "content")
		#expect(fm.fileExists(atPath: worktree.appendingPathComponent("vendor/lib/.git").path))
	}

	// MARK: - Copying

	@Test("does not overwrite a file the worktree has, and copies the rest")
	func doesNotOverwriteExistingDestination() async throws {
		try ignore(".env*")
		try write(".env", ".env.local", contents: "new")
		try "original".write(to: worktree.appendingPathComponent(".env"), atomically: true, encoding: .utf8)

		let result = await copy(".env*")

		#expect(result.copied == [".env.local"])
		#expect(result.failed == [.init(path: ".env", reason: "destination already exists")])
		#expect(try worktreeContents(of: ".env") == "original")
	}

	@Test("copies a symbolic link as a link, even a broken one")
	func copiesSymbolicLink() async throws {
		try ignore("link")
		let link = sourceRepo.appendingPathComponent("link").path
		try fm.createSymbolicLink(atPath: link, withDestinationPath: "/nowhere")

		#expect(await copy("link").copied == ["link"])
		let copied = worktree.appendingPathComponent("link").path
		#expect(try fm.destinationOfSymbolicLink(atPath: copied) == "/nowhere")
	}

	@Test("a long list of failures is cut short")
	func failureLines() {
		let failed = (1 ... 12).map { WorktreeFileCopier.Failure(path: "\($0)", reason: "disk full") }

		let lines = WorktreeFileCopier.Result(copied: [], unmatched: [], failed: failed).failureLines

		#expect(lines.count == 11)
		#expect(lines.first == "• 1 — disk full")
		#expect(lines.last == "…and 2 more")
	}

	@Test("a listing git refuses is reported")
	func reportsGitFailure() async {
		let result = await WorktreeFileCopier.copy(patterns: [".env"], from: root, to: worktree)

		#expect(result.copied.isEmpty)
		#expect(result.failed.map(\.path) == [".env"])
	}
}
