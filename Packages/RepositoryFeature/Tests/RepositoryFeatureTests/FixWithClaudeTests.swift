import AppSettings
import ComposableArchitecture
import Foundation
import GitCore
import GitHosting
import PullRequestMenu
import TerminalFeature
import Testing
import ToolsIntegration
@testable import RepositoryFeature

// "Fix with Claude": the tab Claude is asked in. What it is asked is the PullRequestMenu package's.
@Suite("Fix with Claude")
@MainActor
struct FixWithClaudeTests {
	private let mergeRequest = "https://gitlab.example/group/app/-/merge_requests/7"
	private let pipeline = "https://gitlab.example/group/app/-/pipelines/42"

	// MARK: - Tab

	@Test("choosing a problem opens and shows a new tab beside the ones the worktree has")
	func opensNewTab() async throws {
		let existing = TerminalSession(repositoryPath: "/repos/alpha-fix", startupCommand: "claude", tabIndex: 2)
		let store = makeStore(sessions: [existing])

		await store.send(tapped([.unresolvedDiscussions]))
		await store.skipReceivedActions()

		let sessions = store.state.terminals.sessions
		#expect(sessions.count == 2)
		let tab = try #require(sessions.last)
		#expect(tab.repositoryPath == "/repos/alpha-fix")
		#expect(tab.tabIndex == 3)
		#expect(tab.runsCommandOnce)
		#expect(tab.startupCommand?.hasPrefix("claude 'The merge request \(mergeRequest) ") == true)
		#expect(tab.startupCommand?.contains("review discussions") == true)
		#expect(tab.startupCommand?.contains("pipeline") == false)
		#expect(store.state.terminals.activeSessionId == tab.id)
	}

	@Test("the main checkout's tab opens in it, also when the group was added by a linked worktree's path")
	func headerOpensInItsOwnPath() async {
		var header = RepositoryRowReducer.State(path: "/repos/alpha-main", name: "alpha", branchName: "fix")
		header.showPullRequest(PullRequestDetails(url: mergeRequest, state: .ready, provider: .gitlab, hasConflicts: true))
		let store = makeStore(header: header)

		await store.send(.repositoryGroups(.element(id: "/repos/alpha", action: .header(.pullRequestMenu(.fixWithClaudeTapped([.conflicts]))))))
		await store.skipReceivedActions()

		#expect(store.state.terminals.sessions.map(\.repositoryPath) == ["/repos/alpha-main"])
		#expect(store.state.terminals.sessions.map(\.startingDirectory) == ["/repos/alpha-main"])
	}

	@Test("a problem that is gone by the time it is chosen opens nothing")
	func problemGone() async {
		let store = makeStore(row: row(hasConflicts: false))

		await store.send(tapped([.conflicts]))
		await store.skipReceivedActions(strict: false)

		#expect(store.state.terminals.sessions.isEmpty)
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
		await store.send(.terminals(.retryTab(sessionId: tab.id)))
		await store.receive(\.terminals.sessionBuilt)

		let retried = store.state.terminals.sessions.first
		#expect(retried?.id != tab.id)
		#expect(retried?.startupCommand == "claude 'fix'")
		#expect(retried?.runsCommandOnce == true)
	}

	// MARK: - Helpers

	private func row(hasConflicts: Bool = true) -> RepositoryRowReducer.State {
		var row = RepositoryRowReducer.State(
			path: "/repos/alpha-fix",
			name: "alpha-fix",
			branchName: "fix",
			isWorktree: true
		)
		row.showPullRequest(PullRequestDetails(
			url: mergeRequest,
			state: .ready,
			provider: .gitlab,
			pipeline: PipelineStatus(state: .failed, url: pipeline),
			unresolvedDiscussionsCount: 3,
			hasConflicts: hasConflicts
		))
		return row
	}

	private func tapped(_ kinds: [PullRequestProblem.Kind]) -> RepositoryListReducer.Action {
		.repositoryGroups(.element(
			id: "/repos/alpha",
			action: .worktrees(.element(id: "/repos/alpha-fix", action: .pullRequestMenu(.fixWithClaudeTapped(kinds))))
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
		state.terminals.sessions = sessions
		let store = TestStore(initialState: state) {
			RepositoryListReducer()
		} withDependencies: {
			$0[TerminalNotificationClient.self].post = { content in posted.withValue { $0.append(content.sessionId) } }
			$0[TerminalNotificationClient.self].remove = { _ in }
			$0[TerminalPanesClient.self].kill = { _ in }
			$0.uuid = .incrementing
		}
		store.exhaustivity = .off
		return store
	}
}
