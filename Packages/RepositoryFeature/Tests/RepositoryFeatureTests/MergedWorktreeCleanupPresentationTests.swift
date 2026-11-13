import AppSettings
import ComposableArchitecture
import Foundation
import GitCore
import GitHosting
import Observation
import TerminalFeature
import Testing
import ToolsIntegration
@testable import RepositoryFeature
@testable import WorktreeRemovalFeature

@Suite("The merged worktrees a group counts and hands to the cleanup")
@MainActor
struct MergedWorktreeCleanupPresentationTests {
	// MARK: - The header's count

	private func pullRequestRow(_ state: PullRequestState?, merged: String? = "aaa", local: String? = "aaa") -> RepositoryRowReducer.State {
		var row = RepositoryRowReducer.State(path: "/wt/a", name: "a", branchName: "a")
		row.headCommit = local
		if let state {
			row.showPullRequest(PullRequestDetails(url: "", state: state, provider: .github, headCommit: merged))
		}
		return row
	}

	@Test("only merged PRs count, and not a branch known to have moved on")
	func countedRows() {
		#expect(pullRequestRow(.merged).isMergedAndUnchanged)
		#expect(pullRequestRow(.merged, local: nil).isMergedAndUnchanged)
		#expect(pullRequestRow(.merged, merged: nil).isMergedAndUnchanged)
		#expect(!pullRequestRow(.merged, local: "bbb").isMergedAndUnchanged)
		#expect(!pullRequestRow(.closed).isMergedAndUnchanged)
		#expect(!pullRequestRow(.ready).isMergedAndUnchanged)
		#expect(!pullRequestRow(nil).isMergedAndUnchanged)
	}

	@Test("the merged PR of the branch the row was on before does not count")
	func previousBranchPullRequest() {
		var row = pullRequestRow(.merged, local: nil)
		row.branchName = "b"
		#expect(!row.isMergedAndUnchanged)
	}

	@Test("a row being deleted already is not counted")
	func deletingRow() {
		var row = pullRequestRow(.merged)
		row.deleteWorktreeButton.isRemoving = true
		#expect(!row.isMergedAndUnchanged)
	}

	@Test("a pipeline that changes does not evaluate the group's header again, a merge does")
	func headerObservesOnlyMerges() {
		let store = Store(initialState: Self.group([Self.row("a")])) {
			RepoGroupReducer()
		}
		func fetch(_ state: PullRequestState, _ pipeline: PipelineState) {
			store.send(.worktrees(.element(id: "/wt/a", action: .didFetchPullRequest(
				PullRequestDetails(
					url: "https://github.com/o/app/pull/1",
					state: state,
					provider: .github,
					pipeline: PipelineStatus(state: pipeline, url: "https://github.com/o/app/pull/1/checks")
				),
				branch: "a"
			))))
		}
		func isEvaluatedAgain(by change: () -> Void) -> Bool {
			let isNotified = LockIsolated(false)
			withObservationTracking { _ = store.state.mergedWorktreeCount } onChange: { isNotified.setValue(true) }
			change()
			return isNotified.value
		}

		fetch(.ready, .running)
		#expect(!isEvaluatedAgain { fetch(.ready, .success) })
		#expect(isEvaluatedAgain { fetch(.merged, .success) })
		#expect(store.state.mergedWorktreeCount == 1)
	}

	// MARK: - What the sheet starts from

	@Test("a merged PR the row has seen is passed on")
	func knownMerge() {
		let target = MergedWorktreeCleanupReducer.Target(row: Self.mergedRow(pullRequestBranch: "a"))
		#expect(target?.knownMerge == .init(url: "https://github.com/o/app/pull/1", provider: .github, commit: "a"))
	}

	@Test("a merged PR of the branch the row was on before is not taken for this one's")
	func previousBranchMergeIsNotKnown() {
		let target = MergedWorktreeCleanupReducer.Target(row: Self.mergedRow(pullRequestBranch: "previous"))
		#expect(target != nil)
		#expect(target?.knownMerge == nil)
	}

	@Test("what the row knows of the folder and the ticket is passed on")
	func rowDetails() {
		var row = Self.row("a")
		row.isFolderMissing = true
		row.ticketId = "MOB-1"
		row.ticketState = .done
		let target = MergedWorktreeCleanupReducer.Target(row: row)
		#expect(target?.path == "/wt/a")
		#expect(target?.isFolderMissing == true)
		#expect(target?.ticketId == "MOB-1")
		#expect(target?.ticketState == .done)
	}

	@Test("the default branch, a detached HEAD and a row being deleted are not checked")
	func targets() {
		var deleting = Self.row("deleting")
		deleting.deleteWorktreeButton.isRemoving = true
		let detached = RepositoryRowReducer.State(path: "/wt/detached", name: "detached", branchName: nil)
		let state = MergedWorktreeCleanupReducer.State(
			group: Self.group([Self.row("main"), detached, deleting, Self.row("a")]),
			workingPaths: []
		)
		#expect(state.targets.map(\.branchName) == ["a"])
	}

	@Test("git runs in the main checkout, also when the group was added as one of its worktrees")
	func mainCheckout() {
		let group = RepoGroupReducer.State(
			id: "/wt/a",
			isCollapsed: false,
			header: RepositoryRowReducer.State(path: "/repo", name: "repo", branchName: "main", isWorktree: false),
			worktrees: [Self.row("a")],
			settings: RepoGroupSettings()
		)
		let state = MergedWorktreeCleanupReducer.State(group: group, workingPaths: [])
		#expect(state.repositoryPath == "/repo")
		#expect(state.groupId == "/wt/a")
	}

	// MARK: - In the list

	@Test("the chip opens the sheet; a removed worktree's tabs close, a kept one's stay")
	func terminalsFollowTheRemoval() async throws {
		let removedTab = TerminalSession(repositoryPath: "/wt/a")
		let keptTab = TerminalSession(repositoryPath: "/wt/b")
		var initialState = RepositoryListReducer.State()
		initialState.repositoryGroups = [Self.group([Self.row("a"), Self.row("b")])]
		initialState.terminals.sessions = [removedTab, keptTab]
		initialState.terminals.sessions[id: keptTab.id]?.status = .working
		let store = TestStore(initialState: initialState) {
			RepositoryListReducer()
		} withDependencies: {
			$0.dismiss = DismissEffect {}
			$0[WorktreeRemovalClient.self].remove = { removal in
				guard removal.path == "/wt/a" else {
					throw GitError.worktreeRemovalFailed("refused")
				}

				return []
			}
			$0[TerminalNotificationClient.self].remove = { _ in }
			$0[TerminalPanesClient.self].kill = { _ in }
		}
		store.exhaustivity = .off

		await store.send(.repositoryGroups(.element(id: "/repo", action: .cleanUpMergedTapped)))
		#expect(store.state.mergedCleanup?.workingPaths == ["/wt/b"])
		await store.send(.mergedCleanup(.presented(.checked(.merged(Self.merged("a"))))))
		await store.send(.mergedCleanup(.presented(.checked(.merged(Self.merged("b"))))))
		await store.send(.mergedCleanup(.presented(.checkFinished)))
		#expect(store.state.mergedCleanup?.worktrees.map(\.isSelected) == [true, false])

		// Its turn over, Claude no longer stands in the way.
		await store.send(.view(.terminalSessionStatusChanged(sessionId: keptTab.id, status: .active)))
		await store.send(.mergedCleanup(.presented(.selectionChanged(id: "/wt/b", isSelected: true))))
		let scansBefore = store.state.latestScanRequests["/repo"] ?? 0
		await store.send(.mergedCleanup(.presented(.removeTapped)))
		await store.receive(\.mergedCleanup.presented.removalEnded)
		await store.receive(\.mergedCleanup.presented.removalEnded)

		#expect(store.state.terminals.sessions.map(\.id) == [keptTab.id])
		#expect(store.state.latestScanRequests["/repo"] == scansBefore + 1)
		#expect(store.state.mergedCleanup?.phase == .finished)
		await store.skipInFlightEffects()
	}

	// MARK: - Helpers

	private static func row(_ branch: String) -> RepositoryRowReducer.State {
		RepositoryRowReducer.State(path: "/wt/\(branch)", name: branch, branchName: branch)
	}

	private static func mergedRow(pullRequestBranch: String) -> RepositoryRowReducer.State {
		var row = row("a")
		row.showPullRequest(
			PullRequestDetails(url: "https://github.com/o/app/pull/1", state: .merged, provider: .github, headCommit: "a"),
			of: pullRequestBranch
		)
		return row
	}

	private static func group(_ rows: [RepositoryRowReducer.State]) -> RepoGroupReducer.State {
		RepoGroupReducer.State(
			id: "/repo",
			isCollapsed: false,
			header: RepositoryRowReducer.State(path: "/repo", name: "repo", branchName: "main", isWorktree: false),
			worktrees: IdentifiedArray(uniqueElements: rows),
			settings: RepoGroupSettings()
		)
	}

	private static func merged(_ branch: String) -> MergedWorktree {
		var worktree = MergedWorktree(
			path: "/wt/\(branch)",
			title: branch,
			branchName: branch,
			isFolderMissing: false,
			pullRequestURL: "https://github.com/o/app/pull/1",
			provider: .github,
			mergedCommit: branch,
			localCommit: branch
		)
		worktree.isSelected = true
		return worktree
	}
}
