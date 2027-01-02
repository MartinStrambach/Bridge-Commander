import ComposableArchitecture
import Foundation
import GitCore
import StagingFeature
import TerminalFeature
import Testing
import ToolsIntegration
@testable import RepositoryFeature

// Notes written in the staging sheet go to the Claude of the worktree the sheet is about, whether
// the sheet was opened from the terminal panel or from a row, and the tab they landed in comes up.
@Suite("Diff notes to Claude")
@MainActor
struct DiffNotesToClaudeTests {
	private let messages = ["- App.swift:1: fix"]

	@Test("from the terminal panel, the repository's tabs are tried last used first, and the tab taking the notes shows")
	func fromTerminalPanel() async {
		let asked = LockIsolated<[[UUID]]>([])
		let store = makeStore { _, sessionIds in
			asked.withValue { $0.append(sessionIds) }
			return .pasted(sessionId: sessionIds[1])
		}
		await scan(store)
		await store.send(.repositoryGroups(.element(id: "/repos/alpha", action: .header(.openTerminalForRepo))))
		await store.receive(\.repositoryGroups[id: "/repos/alpha"].rowDelegate)
		await store.send(.terminalLayout(.newTabRequested))
		await store.send(.terminalLayout(.selectRepo(repositoryPath: "/repos/alpha-fix")))
		await store.send(.terminalLayout(.selectRepo(repositoryPath: "/repos/alpha")))
		let alpha = store.state.terminalSessions.filter { $0.repositoryPath == "/repos/alpha" }.map(\.id)
		#expect(alpha.count == 2)

		await store.send(.terminalLayout(.stagingButtonTapped(
			repositoryPath: "/repos/alpha",
			iosSubfolderPath: "",
			reviewTarget: BranchReviewTarget()
		)))
		await store.send(.terminalLayout(.stagingDetail(.presented(.delegate(
			.sendNotesToClaude(repositoryPath: "/repos/alpha", messages: messages)
		)))))
		await store.receive(\.diffNotesPasted)
		await store.finish()
		await store.skipReceivedActions(strict: false) // the dismissal, and the row refresh after it

		#expect(asked.value == [[alpha[1], alpha[0]]])
		#expect(store.state.terminalLayout?.activeSessionId == alpha[0])
		#expect(store.state.terminalLayout?.stagingDetail == nil, "the sheet closes over the tab")
	}

	@Test("from a worktree's row, the hidden terminal panel opens on the tab")
	func fromWorktreeRow() async {
		let store = makeStore { _, sessionIds in .pasted(sessionId: sessionIds[0]) }
		await scan(store)
		await store.send(.repositoryGroups(.element(id: "/repos/alpha", action: .header(.openTerminalForRepo))))
		await store.receive(\.repositoryGroups[id: "/repos/alpha"].rowDelegate)
		await store.send(.terminalLayout(.selectRepo(repositoryPath: "/repos/alpha-fix")))
		await store.send(.terminalLayout(.hideTerminalMode))

		await sendFromRow(store)
		await store.receive(\.diffNotesPasted)
		await store.finish()
		await store.skipReceivedActions(strict: false) // the dismissal, and the row refresh after it

		#expect(store.state.terminalLayout?.activeRepositoryPath == "/repos/alpha-fix")
		#expect(store.state.repositoryGroups[id: "/repos/alpha"]?.worktrees[id: "/repos/alpha-fix"]?.repositoryDetail == nil)
	}

	@Test("from the repository's own row, its sheet gets the answer and closes")
	func fromHeaderRow() async {
		let store = makeStore { _, sessionIds in .pasted(sessionId: sessionIds[0]) }
		await scan(store)
		await store.send(.repositoryGroups(.element(id: "/repos/alpha", action: .header(.openTerminalForRepo))))
		await store.receive(\.repositoryGroups[id: "/repos/alpha"].rowDelegate)

		await store.send(headerRow(.openRepositoryDetail))
		#expect(store.state.repositoryGroups[id: "/repos/alpha"]?.header.repositoryDetail != nil)
		await store.send(headerRow(.repositoryDetail(.presented(.delegate(
			.sendNotesToClaude(repositoryPath: "/repos/alpha", messages: messages)
		)))))
		await store.receive(\.diffNotesPasted)
		await store.finish()
		await store.skipReceivedActions(strict: false) // the dismissal, and the row refresh after it

		#expect(store.state.repositoryGroups[id: "/repos/alpha"]?.header.repositoryDetail == nil)
	}

	@Test("when no Claude takes them, the sheet stays and no terminal opens", arguments: [
		ClaudePasteOutcome.blocked, .notRunning,
	])
	func notTaken(outcome: ClaudePasteOutcome) async {
		let store = makeStore { _, _ in outcome }
		await scan(store)

		await sendFromRow(store)
		await store.finish()
		await store.skipReceivedActions(strict: false)

		#expect(store.state.terminalLayout == nil)
		#expect(store.state.repositoryGroups[id: "/repos/alpha"]?.worktrees[id: "/repos/alpha-fix"]?.repositoryDetail != nil)
	}

	// MARK: - Helpers

	private func sendFromRow(_ store: TestStoreOf<RepositoryListReducer>) async {
		await store.send(worktreeRow(.openRepositoryDetail))
		await store.send(worktreeRow(.repositoryDetail(.presented(.delegate(
			.sendNotesToClaude(repositoryPath: "/repos/alpha-fix", messages: messages)
		)))))
	}

	private func headerRow(_ action: RepositoryRowReducer.Action) -> RepositoryListReducer.Action {
		.repositoryGroups(.element(id: "/repos/alpha", action: .header(action)))
	}

	private func worktreeRow(_ action: RepositoryRowReducer.Action) -> RepositoryListReducer.Action {
		.repositoryGroups(.element(
			id: "/repos/alpha",
			action: .worktrees(.element(id: "/repos/alpha-fix", action: action))
		))
	}

	private func makeStore(
		paste: @escaping @MainActor @Sendable ([String], [UUID]) -> ClaudePasteOutcome
	) -> TestStoreOf<RepositoryListReducer> {
		let store = TestStore(initialState: RepositoryListReducer.State()) {
			RepositoryListReducer()
		} withDependencies: {
			$0[ClaudePaneClient.self].paste = paste
			$0.continuousClock = ImmediateClock()
			$0[GitClient.self].getOriginRemote = { _ in nil }
			$0[GitClient.self].getCurrentBranch = { _ in
				GitPorcelainStatus(parsing: "", didSucceed: false)
			}
			$0[XcodeClient.self].findXcodeProject = { _, _, _ in nil }
			$0[XcodeClient.self].projectGenerator = { _, _ in nil }
			$0[LastOpenedDirectoryClient.self].load = { nil }
		}
		store.exhaustivity = .off
		return store
	}

	private func scan(_ store: TestStoreOf<RepositoryListReducer>) async {
		await store.send(.didScanGroup(rootPath: "/repos/alpha", rows: [
			ScannedRepository(path: "/repos/alpha", name: "alpha", directory: "/repos/alpha", isWorktree: false, branchName: "master"),
			ScannedRepository(path: "/repos/alpha-fix", name: "alpha-fix", directory: "/repos/alpha-fix", isWorktree: true, branchName: "fix"),
		]))
	}
}
