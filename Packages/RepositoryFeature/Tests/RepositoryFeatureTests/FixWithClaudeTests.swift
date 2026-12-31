import ClaudeCode
import ComposableArchitecture
import Foundation
import GitCore
import GitHosting
import Settings
import TerminalFeature
import Testing
import ToolsIntegration
@testable import RepositoryFeature

// "Fix with Claude": which problems of a PR/MR it offers, what Claude is asked, and the tab it
// is asked in.
@Suite("Fix with Claude")
@MainActor
struct FixWithClaudeTests {
	private let mergeRequest = "https://gitlab.example/group/app/-/merge_requests/7"
	private let pipeline = "https://gitlab.example/group/app/-/pipelines/42"

	// MARK: - Problems

	@Test("an open MR offers its conflicts, failed pipeline and discussions")
	func offersEveryProblem() {
		#expect(row().pullRequestProblems == [
			.conflicts,
			.failedPipeline(url: pipeline),
			.unresolvedDiscussions(3),
		])
	}

	@Test("nothing is offered without a problem")
	func healthyPullRequest() {
		var row = row()
		row.prHasConflicts = false
		row.pipelineState = .running
		row.prUnresolvedDiscussions = 0
		#expect(row.pullRequestProblems.isEmpty)

		row.prUnresolvedDiscussions = nil
		#expect(row.pullRequestProblems.isEmpty)
	}

	@Test("a merged MR, one of the branch the row just left, and a missing folder offer nothing")
	func offersNothing() {
		var merged = row()
		merged.prState = .merged
		#expect(merged.pullRequestProblems.isEmpty)

		var switched = row()
		switched.branchName = "other"
		#expect(switched.pullRequestProblems.isEmpty)

		var missing = row()
		missing.isFolderMissing = true
		#expect(missing.pullRequestProblems.isEmpty)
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

	// MARK: - Tab

	@Test("choosing a problem opens and shows a new tab beside the ones the worktree has")
	func opensNewTab() async throws {
		let existing = TerminalSession(repositoryPath: "/repos/alpha-fix", startupCommand: "claude", tabIndex: 2)
		let store = makeStore(sessions: [existing])

		await store.send(tapped([.unresolvedDiscussions]))
		await store.skipReceivedActions()

		let sessions = store.state.terminalSessions
		#expect(sessions.count == 2)
		let tab = try #require(sessions.last)
		#expect(tab.repositoryPath == "/repos/alpha-fix")
		#expect(tab.tabIndex == 3)
		#expect(tab.runsCommandOnce)
		#expect(tab.startupCommand?.hasPrefix("claude 'The merge request \(mergeRequest) ") == true)
		#expect(tab.startupCommand?.contains("review discussions") == true)
		#expect(tab.startupCommand?.contains("pipeline") == false)
		#expect(store.state.terminalLayout?.activeSessionId == tab.id)
	}

	@Test("the main checkout's tab opens in it, also when the group was added by a linked worktree's path")
	func headerOpensInItsOwnPath() async {
		var header = RepositoryRowReducer.State(path: "/repos/alpha-main", name: "alpha", branchName: "fix")
		header.prUrl = mergeRequest
		header.prState = .ready
		header.prProvider = .gitlab
		header.prBranch = "fix"
		header.prHasConflicts = true
		let store = makeStore(header: header)

		await store.send(.repositoryGroups(.element(id: "/repos/alpha", action: .header(.fixWithClaudeTapped([.conflicts])))))
		await store.skipReceivedActions()

		#expect(store.state.terminalSessions.map(\.repositoryPath) == ["/repos/alpha-main"])
		#expect(store.state.terminalSessions.map(\.startingDirectory) == ["/repos/alpha-main"])
	}

	@Test("a problem that is gone by the time it is chosen opens nothing")
	func problemGone() async {
		var row = row()
		row.prHasConflicts = false
		let store = makeStore(row: row)

		await store.send(tapped([.conflicts]))
		await store.skipReceivedActions(strict: false)

		#expect(store.state.terminalSessions.isEmpty)
		#expect(store.state.terminalLayout == nil)
	}

	@Test("Claude's first wait in the tab is news: it is done, or needs a permission")
	func firstWaitNotifies() async {
		var tab = TerminalSession(repositoryPath: "/repos/alpha-fix", startupCommand: "claude 'fix'", runsCommandOnce: true)
		tab.status = .working
		let posted = LockIsolated<[UUID]>([])
		let store = makeStore(sessions: [tab], posted: posted)

		await store.send(.view(.terminalSessionStatusChanged(sessionId: tab.id, status: .waitingForInput)))
		await store.finish()

		#expect(posted.value == [tab.id])
	}

	@Test("retrying the tab runs its own command again, not the group's")
	func retryRunsOwnCommand() async {
		var tab = TerminalSession(repositoryPath: "/repos/alpha-fix", startupCommand: "claude 'fix'", runsCommandOnce: true)
		tab.status = .failed("exited")
		let store = makeStore(sessions: [tab])

		await store.send(tapped([.conflicts]))
		await store.skipReceivedActions()
		await store.send(.terminalLayout(.retryTab(sessionId: tab.id)))

		let retried = store.state.terminalSessions.first
		#expect(retried?.id != tab.id)
		#expect(retried?.startupCommand == "claude 'fix'")
		#expect(retried?.runsCommandOnce == true)
	}

	// MARK: - Helpers

	private func row() -> RepositoryRowReducer.State {
		var row = RepositoryRowReducer.State(
			path: "/repos/alpha-fix",
			name: "alpha-fix",
			branchName: "fix",
			isWorktree: true
		)
		row.prUrl = mergeRequest
		row.prState = .ready
		row.prProvider = .gitlab
		row.prBranch = "fix"
		row.pipelineState = .failed
		row.pipelineUrl = pipeline
		row.prHasConflicts = true
		row.prUnresolvedDiscussions = 3
		return row
	}

	private func tapped(_ kinds: [PullRequestProblem.Kind]) -> RepositoryListReducer.Action {
		.repositoryGroups(.element(
			id: "/repos/alpha",
			action: .worktrees(.element(id: "/repos/alpha-fix", action: .fixWithClaudeTapped(kinds)))
		))
	}

	private func makeStore(
		header: RepositoryRowReducer.State? = nil,
		row: RepositoryRowReducer.State? = nil,
		sessions: IdentifiedArrayOf<TerminalSession> = [],
		posted: LockIsolated<[UUID]> = LockIsolated([])
	) -> TestStoreOf<RepositoryListReducer> {
		var state = RepositoryListReducer.State()
		state.repositoryGroups = [
			RepoGroupReducer.State(
				id: "/repos/alpha",
				isCollapsed: false,
				header: header ?? RepositoryRowReducer.State(path: "/repos/alpha", name: "alpha", branchName: "main"),
				worktrees: [row ?? self.row()],
				settings: RepoGroupSettings()
			),
		]
		state.terminalSessions = sessions
		let store = TestStore(initialState: state) {
			RepositoryListReducer()
		} withDependencies: {
			$0[TerminalNotificationClient.self].post = { content in posted.withValue { $0.append(content.sessionId) } }
			$0[TerminalNotificationClient.self].remove = { _ in }
		}
		store.exhaustivity = .off
		return store
	}
}
