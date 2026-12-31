import ComposableArchitecture
import Foundation
import GitCore
import GitHosting
import Testing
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

	@Test("a missing folder's branch is read from the repository")
	func missingFolder() async {
		let store = makeStore(targets: [Self.target("a", isFolderMissing: true)]) {
			$0[PullRequestClient.self].fetchDetails = { _, _ in Self.pullRequest(.merged, head: "a") }
			$0[GitClient.self].branchCommit = { path, branch in path == "/repo" ? branch : nil }
		}

		await store.send(.task)
		await store.receive(\.checkFinished)

		#expect(store.state.worktrees[id: "/wt/a"]?.isSelected == true)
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

	// MARK: - Helpers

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
		knownMerge: MergedWorktreeCleanupReducer.Target.Merge? = nil
	) -> MergedWorktreeCleanupReducer.Target {
		MergedWorktreeCleanupReducer.Target(
			path: "/wt/\(branch)",
			title: branch,
			branchName: branch,
			isFolderMissing: isFolderMissing,
			knownMerge: knownMerge
		)
	}

	private static func state(targets: [MergedWorktreeCleanupReducer.Target]) -> MergedWorktreeCleanupReducer.State {
		MergedWorktreeCleanupReducer.State(
			groupId: "/repo",
			repositoryPath: "/repo",
			repositoryName: "repo",
			defaultBranch: "",
			youtrackBaseURL: "",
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
		dependencies: (inout DependencyValues) -> Void
	) -> TestStoreOf<MergedWorktreeCleanupReducer> {
		let store = TestStore(initialState: Self.state(targets: targets)) {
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
