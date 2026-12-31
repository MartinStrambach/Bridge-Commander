import ClaudeCode
import ComposableArchitecture
import Foundation
import GitHosting
import Testing
@testable import PullRequestMenu

@Suite("Fix with Claude")
@MainActor
struct FixWithClaudeTests {
	private let mergeRequest = "https://gitlab.example/group/app/-/merge_requests/7"
	private let pipeline = "https://gitlab.example/group/app/-/pipelines/42"

	// MARK: - Problems

	@Test("an open PR offers its conflicts, failed pipeline and discussions")
	func offersEveryProblem() {
		#expect(menu(details(hasConflicts: true, discussions: 3)).problems == [
			.conflicts,
			.failedPipeline(url: prUrl + "/checks"),
			.unresolvedDiscussions(3),
		])
	}

	@Test("nothing is offered without a problem")
	func healthyPullRequest() {
		#expect(menu(details(pipeline: .running, hasConflicts: false, discussions: 0)).problems.isEmpty)
		#expect(menu(details(pipeline: nil)).problems.isEmpty)
	}

	@Test("a merged PR, one of the branch the folder just left, and a missing folder offer nothing")
	func offersNothing() {
		#expect(menu(details(state: .merged)).problems.isEmpty)

		var switched = menu()
		switched.checkout.branch = "other"
		#expect(switched.problems.isEmpty)
		#expect(!switched.isAvailable)

		var missing = menu()
		missing.checkout.isFolderMissing = true
		#expect(missing.problems.isEmpty)
		#expect(!missing.isAvailable)
	}

	@Test("choosing a problem asks for a Claude on that one; one that is gone by then asks for none")
	func requestsClaude() async {
		let store = TestStore(initialState: menu(details(discussions: 3))) {
			PullRequestMenuReducer()
		}
		await store.send(.fixWithClaudeTapped([.unresolvedDiscussions]))
		await store.receive { action in
			guard case let .delegate(.claudeRequested(command)) = action else {
				return false
			}
			return command.hasPrefix("claude 'The pull request \(prUrl) ")
				&& command.contains("review discussions") && !command.contains("pipeline")
		}
		await store.send(.fixWithClaudeTapped([.conflicts]))
	}

	// MARK: - Prompt

	@Test("the prompt names the MR, only the problems asked about, and the host's tool")
	func promptNamesWhatWasAsked() throws {
		let gitLab = try #require(
			[PullRequestProblem.failedPipeline(url: pipeline)].claudePrompt(url: mergeRequest, provider: .gitlab)
		)
		#expect(gitLab.contains("merge request \(mergeRequest) "))
		#expect(gitLab.contains("pipeline \(pipeline) failed"))
		#expect(gitLab.contains("glab"))
		#expect(!gitLab.contains("conflicts"))
		#expect(!gitLab.contains("review discussions"))

		let gitHub = try #require(
			[PullRequestProblem.unresolvedDiscussions(1)]
				.claudePrompt(url: "https://github.com/owner/app/pull/7", provider: .github)
		)
		#expect(gitHub.contains("pull request https://github.com/owner/app/pull/7 "))
		#expect(gitHub.contains("Use gh "))
		#expect(gitHub.contains("Do not push"))
	}

	@Test("asking for everything, with long links, still fits the line the tty keeps")
	func promptFitsTheTerminalLine() throws {
		let project = "https://gitlab.example.com/" + String(repeating: "group/", count: 12) + "application"
		let prompt = try #require(
			[
				PullRequestProblem.conflicts,
				.failedPipeline(url: project + "/-/pipelines/1234567890"),
				.unresolvedDiscussions(120),
			].claudePrompt(url: project + "/-/merge_requests/12345", provider: .gitlab)
		)
		#expect(ClaudeCommand.make(prompt: prompt).utf8.count < 1024)
	}

	@Test("a link cannot press keys, run a command or be anything but a web link")
	func hostileLinks() throws {
		let link = "https://gitlab.example/a'$(touch x)`id`&\u{3}\n\u{1B}[A"
		let prompt = try #require([PullRequestProblem.conflicts].claudePrompt(url: link, provider: .gitlab))
		#expect(!prompt.unicodeScalars.contains { $0.properties.generalCategory == .control })

		// Read back by a real shell, the command is still `claude` with one argument.
		let shell = Process()
		let output = Pipe()
		shell.executableURL = URL(filePath: "/bin/zsh")
		shell.arguments = ["-fc", "claude() { print -rn -- \"$#|$1\" }; " + ClaudeCommand.make(prompt: prompt)]
		shell.standardOutput = output
		try shell.run()
		let read = output.fileHandleForReading.readDataToEndOfFile()
		shell.waitUntilExit()
		#expect(String(decoding: read, as: UTF8.self) == "1|" + prompt)

		#expect([PullRequestProblem.conflicts].claudePrompt(url: "file:///etc/hosts", provider: nil) == nil)
		#expect([PullRequestProblem]().claudePrompt(url: mergeRequest, provider: .gitlab) == nil)
	}
}
