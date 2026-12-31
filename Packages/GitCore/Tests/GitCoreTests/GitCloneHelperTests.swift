import Foundation
import ProcessExecution
import Synchronization
import Testing

@testable import GitCore

@Suite("GitCloneHelper")
struct GitCloneHelperTests {
	/// A source repository with one commit, in a folder of its own.
	private struct Fixture {
		let root: String
		var source: String { root + "/source" }

		init() async throws {
			root = NSTemporaryDirectory() + "GitCloneHelperTests-" + UUID().uuidString
			try FileManager.default.createDirectory(atPath: source, withIntermediateDirectories: true)
			try await git("init", "--initial-branch=main")
			try "hello".write(toFile: source + "/file.txt", atomically: true, encoding: .utf8)
			try await git("add", ".")
			try await git(
				"-c", "user.email=test@example.com", "-c", "user.name=Test", "-c", "commit.gpgsign=false",
				"commit", "-m", "first"
			)
		}

		private func git(_ arguments: String...) async throws {
			let result = await ProcessRunner.runGit(arguments: arguments, at: source)
			guard result.success else {
				throw GitError.logFailed(result.errorString)
			}
		}

		func remove() {
			try? FileManager.default.removeItem(atPath: root)
		}
	}

	@Test("the folder is named as git names it", arguments: [
		("https://example.com/owner/repo.git", "repo"),
		("https://example.com/owner/repo", "repo"),
		("https://example.com/owner/repo.git/", "repo"),
		("  git@example.com:owner/repo.git\n", "repo"),
		("git@example.com:repo.git", "repo"),
		("ssh://git@example.com:22/group/sub/repo.git", "repo"),
		("/srv/git/repo/.git", "repo"),
		("", nil),
		("https://", nil),
		("https://example.com", nil),
		("https://example.com/", nil),
		("..", nil),
	] as [(String, String?)])
	func folderName(url: String, expected: String?) {
		#expect(GitCloneHelper.folderName(for: url) == expected)
	}

	@Test("a clone lands in the folder asked for, whatever its name, and reports progress")
	func clones() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		let destination = fixture.root + "/$(touch pwned) `x` 'q' & \"r\""
		let steps = Mutex<[GitCloneProgress]>([])

		// `file://`, because git copies a plain path without the transport that has progress.
		try await GitCloneHelper.clone("file://" + fixture.source, to: destination) { step in
			steps.withLock { $0.append(step) }
		}

		#expect(FileManager.default.fileExists(atPath: destination + "/file.txt"))
		#expect(!FileManager.default.fileExists(atPath: fixture.root + "/pwned"))
		#expect(steps.withLock { $0.last?.fraction } == 1)
	}

	@Test("a URL that looks like an option is not one")
	func optionLikeURL() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }

		await #expect(throws: GitError.self) {
			try await GitCloneHelper.clone("--upload-pack=touch pwned", to: fixture.root + "/clone")
		}
		#expect(!FileManager.default.fileExists(atPath: fixture.root + "/pwned"))
	}

	@Test("a folder with something in it is refused and left alone")
	func occupiedDestination() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }

		let error = await #expect(throws: GitError.self) {
			try await GitCloneHelper.clone("file:///nowhere", to: fixture.source)
		}
		#expect(error?.localizedDescription.contains("already exists") == true)
		#expect(FileManager.default.fileExists(atPath: fixture.source + "/file.txt"))
	}

	@Test("a failed clone says why and leaves no folder behind")
	func failureLeavesNothing() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		let destination = fixture.root + "/clone"

		let error = await #expect(throws: GitError.self) {
			try await GitCloneHelper.clone("file://" + fixture.root + "/missing", to: destination)
		}
		#expect(error?.localizedDescription.contains("Cloning into") == false)
		#expect(error?.localizedDescription.contains("fatal:") == true)
		#expect(!FileManager.default.fileExists(atPath: destination))
	}

	@Test("a location that is gone is named")
	func missingParent() async {
		await #expect(throws: GitError.cloneFailed("The folder /nonexistent-parent does not exist.")) {
			try await GitCloneHelper.clone("file:///nowhere", to: "/nonexistent-parent/clone")
		}
	}

	@Test("a clone cancelled before it starts makes nothing")
	func cancelledBeforeStart() async throws {
		let fixture = try await Fixture()
		defer { fixture.remove() }
		let destination = fixture.root + "/clone"
		let clone = Task {
			withUnsafeCurrentTask { $0?.cancel() }
			try await GitCloneHelper.clone("file://" + fixture.source, to: destination)
		}

		await #expect(throws: CancellationError.self) { try await clone.value }
		#expect(!FileManager.default.fileExists(atPath: destination))
	}

	@Test("progress is read from lines cut up by the pipe")
	func progressReader() {
		var reader = GitCloneProgressReader()
		func read(_ text: String) -> GitCloneProgress? { reader.read(Data(text.utf8)) }

		#expect(read("Cloning into 'a'...\nremote: Counting obj") == nil)
		#expect(read("ects:  50% (1/2)\r") == GitCloneProgress(phase: "Counting objects", fraction: 0.5))
		#expect(
			read("Receiving objects:  10% (1/10)\rReceiving objects:  20% (2/10), 1.20 MiB | 2.00 MiB/s\rReceiving objects:  3")
				== GitCloneProgress(phase: "Receiving objects", fraction: 0.2)
		)
		#expect(read("0% (3/10)\r") == GitCloneProgress(phase: "Receiving objects", fraction: 0.3))
		#expect(read("remote: Enumerating objects: 5, done.\n") == nil)
	}
}
