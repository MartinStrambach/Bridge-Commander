import ComposableArchitecture
import Foundation
import GitCore
import GitHosting
import Testing
import ToolsIntegration
@testable import WorktreeRemovalFeature

@Suite("Cleaning up merged worktrees")
@MainActor
struct MergedWorktreeCleanupTests {
	private nonisolated static let remote = GitRemote(host: "github.com", owner: "o", repo: "app")

	// MARK: - Checking

	@Test("lists merged worktrees in the group's order, the safe ones ticked")
	func checksEveryWorktree() async {
		let store = makeStore(worktrees: ["a", "b", "c", "d"]) {
			$0[PullRequestClient.self].fetchDetails = { _, branch in
				switch branch {
				case "a", "d": Self.pullRequest(.merged, head: branch)
				case "b": Self.pullRequest(.closed, head: branch)
				default: nil
				}
			}
			$0[GitClient.self].getCurrentBranch = { path in
				Self.status(branch: Self.branch(at: path), changes: path == "/wt/d" ? 1 : 0)
			}
		}

		await store.send(.task)
		await store.receive(\.checkFinished)

		#expect(store.state.phase == .choosing)
		#expect(store.state.checkedCount == 4)
		#expect(store.state.worktrees.map(\.branchName) == ["a", "d"])
		#expect(store.state.worktrees.map(\.isSelected) == [true, false])
		#expect(store.state.worktrees[id: "/wt/d"]?.obstacles == [.uncommittedChanges(1)])
	}

	@Test("a PR already known as merged is not asked for again, but its worktree is read afresh")
	func knownMergeIsNotFetched() async {
		let known = Self.target(
			"a",
			knownMerge: .init(url: "https://github.com/o/app/pull/1", provider: .github, commit: "a")
		)
		// No `fetchDetails`: calling it fails the test.
		let store = makeStore(targets: [known]) {
			$0[GitClient.self].getCurrentBranch = { _ in Self.status(branch: "a", commit: "newer") }
		}

		await store.send(.task)
		await store.receive(\.checkFinished)

		#expect(store.state.worktrees[id: "/wt/a"]?.obstacles == [.otherCommits])
		#expect(store.state.selectedCount == 0)
	}

	@Test("a worktree that has another branch checked out by now is left out")
	func switchedBranch() async {
		let store = makeStore(worktrees: ["a"]) {
			$0[PullRequestClient.self].fetchDetails = { _, _ in Self.pullRequest(.merged, head: "a") }
			$0[GitClient.self].getCurrentBranch = { _ in Self.status(branch: "other", commit: "a") }
		}

		await store.send(.task)
		await store.receive(\.checkFinished)

		#expect(store.state.worktrees.isEmpty)
	}

	@Test("a missing folder's branch is read from the repository, and the worktree is ticked only by the user")
	func missingFolder() async {
		let store = makeStore(targets: [Self.target("a", isFolderMissing: true)]) {
			$0[PullRequestClient.self].fetchDetails = { _, _ in Self.pullRequest(.merged, head: "a") }
			$0[GitClient.self].branchCommit = { path, branch in path == "/repo" ? branch : nil }
		}

		await store.send(.task)
		await store.receive(\.checkFinished)

		#expect(store.state.worktrees[id: "/wt/a"]?.obstacles == [.folderMissing])
		#expect(store.state.selectedCount == 0)

		await store.send(.selectionChanged(id: "/wt/a", isSelected: true))
		#expect(store.state.selectedCount == 1)
	}

	@Test("a lookup that failed is reported once, not taken for an unmerged PR")
	func failedLookups() async {
		let store = makeStore(worktrees: ["a", "b"]) {
			$0[PullRequestClient.self].fetchDetails = { _, _ in throw GitHostingError.httpFailure(statusCode: 401) }
		}

		await store.send(.task)
		await store.receive(\.checkFinished)

		#expect(store.state.checkErrors.count == 1)
		#expect(store.state.worktrees.isEmpty)
	}

	@Test("a repository without a remote has nothing merged, and is no error")
	func noRemote() async {
		// No `fetchDetails`: calling it fails the test.
		let store = makeStore(worktrees: ["a"]) {
			$0[GitClient.self].getOriginRemote = { _ in nil }
		}

		await store.send(.task)
		await store.receive(\.checkFinished)

		#expect(store.state.checkedCount == 1)
		#expect(store.state.worktrees.isEmpty)
		#expect(store.state.checkErrors.isEmpty)
	}

	@Test("a ticket state the row does not know is looked up, one it knows is not")
	func ticketStates() async {
		@Shared(.youtrackAuthToken) var token = ""
		$token.withLock { $0 = "token" }
		let lookups = LockIsolated<[String]>([])
		let store = makeStore(
			targets: [
				Self.target("a", ticketId: "MOB-1"),
				Self.target("b", ticketId: "MOB-2", ticketState: .open),
				Self.target("c"),
			],
			youtrackBaseURL: "https://yt.example/"
		) {
			Self.allMerged(&$0)
			$0[YouTrackClient.self].fetchIssueDetails = { ticketId, baseURL, authToken in
				lookups.withValue { $0.append("\(ticketId) \(baseURL) \(authToken)") }
				return Self.issue(.done)
			}
		}

		await store.send(.task)
		await store.receive(\.checkFinished)

		#expect(store.state.worktrees.map(\.ticketState) == [.done, .open, nil])
		#expect(lookups.value == ["MOB-1 https://yt.example token"])
	}

	@Test("a ticket lookup that failed only leaves the state out")
	func failedTicketLookup() async {
		@Shared(.youtrackAuthToken) var token = ""
		$token.withLock { $0 = "token" }
		let store = makeStore(
			targets: [Self.target("a", ticketId: "MOB-1")],
			youtrackBaseURL: "https://yt.example"
		) {
			Self.allMerged(&$0)
			$0[YouTrackClient.self].fetchIssueDetails = { _, _, _ in throw URLError(.timedOut) }
		}

		await store.send(.task)
		await store.receive(\.checkFinished)

		#expect(store.state.worktrees.map(\.ticketState) == [nil])
		#expect(store.state.worktrees.map(\.isSelected) == [true])
		#expect(store.state.checkErrors.isEmpty)
	}

	@Test("without a YouTrack address no ticket is looked up")
	func ticketLookupWithoutAddress() async {
		await expectNoTicketLookup(baseURL: "", token: "token")
	}

	// Not one test with two arguments: its cases would run at once and share the stored token.
	@Test("without a YouTrack token no ticket is looked up")
	func ticketLookupWithoutToken() async {
		await expectNoTicketLookup(baseURL: "https://yt.example", token: "")
	}

	private func expectNoTicketLookup(baseURL: String, token: String) async {
		@Shared(.youtrackAuthToken) var storedToken = ""
		$storedToken.withLock { $0 = token }
		// No `fetchIssueDetails`: calling it fails the test.
		let store = makeStore(targets: [Self.target("a", ticketId: "MOB-1")], youtrackBaseURL: baseURL) {
			Self.allMerged(&$0)
		}

		await store.send(.task)
		await store.receive(\.checkFinished)

		#expect(store.state.worktrees.map(\.ticketState) == [nil])
	}

	// MARK: - Selecting

	@Test("a worktree that could lose work cannot be ticked, one with a working Claude can")
	func ticking() async {
		var changed = Self.merged("a")
		changed.changeCount = 1
		changed.isSelected = false
		var working = Self.merged("b")
		working.isClaudeWorking = true
		working.isSelected = false
		let store = makeStore(choosing: [changed, working])

		await store.send(.selectionChanged(id: "/wt/a", isSelected: true))
		await store.send(.selectionChanged(id: "/wt/b", isSelected: true))

		#expect(store.state.worktrees.map(\.isSelected) == [false, true])
	}

	@Test("a Claude that starts working unticks its worktree, and one that goes on does not again")
	func claudeStartsWorking() {
		var state = Self.state(choosing: [Self.merged("a"), Self.merged("b")])

		state.setWorkingPaths(["/wt/a"])
		#expect(state.worktrees.map(\.isSelected) == [false, true])

		state.worktrees[id: "/wt/a"]?.isSelected = true
		state.setWorkingPaths(["/wt/a", "/elsewhere"])
		#expect(state.worktrees.map(\.isSelected) == [true, true])

		state.setWorkingPaths([])
		#expect(state.worktrees[id: "/wt/a"]?.isSafeToRemove == true)
	}

	// MARK: - Removing

	@Test("removes the ticked ones without force, at the commit that was checked, and closes")
	func removesSelected() async {
		let removals = LockIsolated<[WorktreeRemoval]>([])
		let isDismissed = LockIsolated(false)
		var unticked = Self.merged("b")
		unticked.isSelected = false
		let store = makeStore(choosing: [Self.merged("a"), unticked, Self.merged("c")]) {
			$0[WorktreeRemovalClient.self].remove = { removal in
				removals.withValue { $0.append(removal) }
				return []
			}
			$0.dismiss = DismissEffect { isDismissed.setValue(true) }
		}

		await store.send(.removeTapped)
		await store.finish()
		await store.skipReceivedActions()

		#expect(removals.value.map(\.path) == ["/wt/a", "/wt/c"])
		#expect(removals.value.allSatisfy { !$0.force && $0.deletesLocalBranch && $0.repositoryPath == "/repo" })
		#expect(removals.value.map(\.expectedBranch) == [
			WorktreeRemoval.ExpectedBranch(name: "a", commit: "a"),
			WorktreeRemoval.ExpectedBranch(name: "c", commit: "c"),
		])
		#expect(isDismissed.value)
	}

	@Test("a failure does not stop the rest, and keeps the sheet up with the summary")
	func failureIsReported() async {
		let store = makeStore(choosing: [Self.merged("a"), Self.merged("b")]) {
			$0[WorktreeRemovalClient.self].remove = { removal in
				guard removal.path == "/wt/a" else {
					return ["left files"]
				}

				throw GitError.worktreeRemovalFailed("contains modified files")
			}
			$0.dismiss = DismissEffect { Issue.record("The summary was dismissed") }
		}

		await store.send(.removeTapped)
		await store.finish()
		await store.skipReceivedActions()

		#expect(store.state.phase == .finished)
		#expect(store.state.removedCount == 1)
		#expect(store.state.worktrees[id: "/wt/b"]?.outcome == .removed(warnings: ["left files"]))
		guard case let .failed(message) = store.state.worktrees[id: "/wt/a"]?.outcome else {
			Issue.record("The failure is not on its worktree")
			return
		}
		#expect(message.contains("contains modified files"))
	}

	@Test("Stop, and a Claude that starts working, leave what has not had its turn")
	func leavesTheRest() async {
		let store = makeStore(choosing: [Self.merged("a"), Self.merged("b")], phase: .removing("/wt/a")) {
			$0.dismiss = DismissEffect { Issue.record("The summary was dismissed") }
		}
		await store.send(.stopTapped)
		await store.send(.removalEnded(id: "/wt/a", .removed(warnings: [])))
		#expect(store.state.phase == .finished)
		#expect(store.state.worktrees[id: "/wt/b"]?.outcome == nil)

		var state = Self.state(choosing: [Self.merged("a"), Self.merged("b")], phase: .removing("/wt/a"))
		state.setWorkingPaths(["/wt/b"])
		let interrupted = TestStore(initialState: state) {
			MergedWorktreeCleanupReducer()
		} withDependencies: {
			$0.dismiss = DismissEffect { Issue.record("The summary was dismissed") }
		}
		interrupted.exhaustivity = .off
		await interrupted.send(.removalEnded(id: "/wt/a", .removed(warnings: [])))
		#expect(interrupted.state.phase == .finished)
		#expect(interrupted.state.worktrees[id: "/wt/b"]?.outcome == nil)
	}

	@Test("Remove does nothing before the checks are through, or with nothing ticked")
	func removeNeedsASelection() async {
		var unticked = Self.merged("a")
		unticked.isSelected = false
		// No `remove`: calling it fails the test.
		let checking = makeStore(choosing: [Self.merged("a")], phase: .checking)
		await checking.send(.removeTapped)
		#expect(checking.state.phase == .checking)

		let nothingTicked = makeStore(choosing: [unticked])
		await nothingTicked.send(.removeTapped)
		#expect(nothingTicked.state.phase == .choosing)
	}

	// MARK: - Closing

	@Test("Close is ignored while a worktree is being removed, and closes otherwise", arguments: [
		(phase: MergedWorktreeCleanupReducer.State.Phase.checking, closes: true),
		(phase: .choosing, closes: true),
		(phase: .removing("/wt/a"), closes: false),
		(phase: .finished, closes: true),
	])
	func close(phase: MergedWorktreeCleanupReducer.State.Phase, closes: Bool) async {
		let isDismissed = LockIsolated(false)
		let store = makeStore(choosing: [Self.merged("a")], phase: phase) {
			$0.dismiss = DismissEffect { isDismissed.setValue(true) }
		}

		await store.send(.closeTapped)
		await store.finish()

		#expect(isDismissed.value == closes)
	}

	// MARK: - Helpers

	/// Every target's PR/MR is merged and its worktree clean.
	private static func allMerged(_ dependencies: inout DependencyValues) {
		dependencies[PullRequestClient.self].fetchDetails = { _, branch in pullRequest(.merged, head: branch) }
		dependencies[GitClient.self].getCurrentBranch = { path in status(branch: branch(at: path)) }
	}

	private nonisolated static func issue(_ state: TicketState) -> IssueDetails {
		IssueDetails(
			androidCR: nil,
			iosCR: nil,
			androidReviewerName: nil,
			iosReviewerName: nil,
			ticketState: state,
			stateFieldId: nil,
			stateTransitions: []
		)
	}

	private nonisolated static func branch(at path: String) -> String {
		String(path.dropFirst("/wt/".count))
	}

	/// The fixtures' branches are at a commit named like the branch.
	private nonisolated static func status(branch: String, commit: String? = nil, changes: Int = 0) -> GitPorcelainStatus {
		let files = (0 ..< changes).map { "? file\($0)" }
		return GitPorcelainStatus(
			parsing: (["# branch.oid \(commit ?? branch)", "# branch.head \(branch)"] + files).joined(separator: "\n")
		)
	}

	private nonisolated static func pullRequest(_ state: PullRequestState, head: String) -> PullRequestDetails {
		PullRequestDetails(url: "https://github.com/o/app/pull/1", state: state, provider: .github, headCommit: head)
	}

	private static func target(
		_ branch: String,
		isFolderMissing: Bool = false,
		ticketId: String? = nil,
		ticketState: TicketState? = nil,
		knownMerge: MergedWorktreeCleanupReducer.Target.Merge? = nil
	) -> MergedWorktreeCleanupReducer.Target {
		MergedWorktreeCleanupReducer.Target(
			path: "/wt/\(branch)",
			title: branch,
			branchName: branch,
			isFolderMissing: isFolderMissing,
			ticketId: ticketId,
			ticketState: ticketState,
			knownMerge: knownMerge
		)
	}

	private static func state(
		targets: [MergedWorktreeCleanupReducer.Target],
		youtrackBaseURL: String = ""
	) -> MergedWorktreeCleanupReducer.State {
		MergedWorktreeCleanupReducer.State(
			groupId: "/repo",
			repositoryPath: "/repo",
			repositoryName: "repo",
			defaultBranch: "",
			youtrackBaseURL: youtrackBaseURL,
			targets: targets,
			workingPaths: []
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

	private static func state(
		choosing worktrees: [MergedWorktree],
		phase: MergedWorktreeCleanupReducer.State.Phase = .choosing
	) -> MergedWorktreeCleanupReducer.State {
		var state = state(targets: [])
		state.phase = phase
		state.worktrees = IdentifiedArray(uniqueElements: worktrees)
		if phase != .choosing {
			state.queue = worktrees.map(\.id)
		}
		return state
	}

	private func makeStore(
		choosing worktrees: [MergedWorktree],
		phase: MergedWorktreeCleanupReducer.State.Phase = .choosing,
		dependencies: (inout DependencyValues) -> Void = { _ in }
	) -> TestStoreOf<MergedWorktreeCleanupReducer> {
		let store = TestStore(initialState: Self.state(choosing: worktrees, phase: phase)) {
			MergedWorktreeCleanupReducer()
		} withDependencies: {
			dependencies(&$0)
		}
		store.exhaustivity = .off
		return store
	}

	private func makeStore(
		worktrees: [String],
		dependencies: (inout DependencyValues) -> Void
	) -> TestStoreOf<MergedWorktreeCleanupReducer> {
		makeStore(targets: worktrees.map { Self.target($0) }, dependencies: dependencies)
	}

	private func makeStore(
		targets: [MergedWorktreeCleanupReducer.Target],
		youtrackBaseURL: String = "",
		dependencies: (inout DependencyValues) -> Void
	) -> TestStoreOf<MergedWorktreeCleanupReducer> {
		let store = TestStore(initialState: Self.state(targets: targets, youtrackBaseURL: youtrackBaseURL)) {
			MergedWorktreeCleanupReducer()
		} withDependencies: {
			$0[GitClient.self].getOriginRemote = { _ in Self.remote }
			$0[GitClient.self].isOperationInProgress = { _ in false }
			dependencies(&$0)
		}
		store.exhaustivity = .off
		return store
	}
}
