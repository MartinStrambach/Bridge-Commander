import AppSettings
import ComposableArchitecture
import Testing
@testable import RepositoryFeature

@Suite("Repository group passing on what its rows ask for")
@MainActor
struct RepoGroupRowDelegateTests {
	/// The group's id is the folder the user added, here a symlink to the repository git reports.
	private let group = RepoGroupReducer.State(
		id: "/links/app",
		isCollapsed: false,
		header: RepositoryRowReducer.State(path: "/repos/app", name: "app", branchName: "main"),
		worktrees: [
			RepositoryRowReducer.State(path: "/repos/app-fix", name: "app-fix", branchName: "fix", isWorktree: true),
		],
		settings: RepoGroupSettings()
	)

	@Test("the header's request comes with its own path, not the group's id")
	func header() async {
		let store = TestStore(initialState: group) { RepoGroupReducer() }

		await store.send(.header(.openTerminalForRepo))
		await store.receive(\.header.delegate.openTerminal)
		await store.receive {
			guard case let .rowDelegate(path, action) = $0 else { return false }
			return path == "/repos/app" && action == .openTerminal
		}
	}

	@Test("a worktree's request comes with the worktree's path")
	func worktree() async {
		let store = TestStore(initialState: group) { RepoGroupReducer() }

		await store.send(.worktrees(.element(id: "/repos/app-fix", action: .openTerminalForRepo)))
		await store.receive(\.worktrees[id: "/repos/app-fix"].delegate.openTerminal)
		await store.receive {
			guard case let .rowDelegate(path, action) = $0 else { return false }
			return path == "/repos/app-fix" && action == .openTerminal
		}
	}
}
