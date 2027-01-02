import AppSettings
import ComposableArchitecture
import Foundation
import TerminalFeature

@Reducer
struct RepoGroupReducer {
	@ObservableState
	struct State: Equatable, Identifiable {
		/// Normalized root repo path — used as the unique ID.
		let id: String
		var isCollapsed: Bool
		/// The main (non-worktree) repository row.
		var header: RepositoryRowReducer.State
		/// Worktree rows, sorted by the active sortMode.
		var worktrees: IdentifiedArrayOf<RepositoryRowReducer.State>
		var settings: RepoGroupSettings
	}

	enum Action {
		/// Flips isCollapsed. RepositoryListReducer intercepts this to persist the change.
		case toggleCollapse
		/// Signals intent to remove this group. RepositoryListReducer intercepts and handles removal.
		case remove
		/// The header's "merged" chip. RepositoryListReducer intercepts and presents the cleanup sheet.
		case cleanUpMergedTapped
		/// What the row at `path`, the header or a worktree, asks the list to do.
		/// RepositoryListReducer intercepts and does it. Not the group's id for the header: that is the
		/// folder the user added, which can be a linked worktree or a symlink.
		case rowDelegate(path: String, RepositoryRowReducer.Action.Delegate)
		/// Delegates to the header row reducer.
		case header(RepositoryRowReducer.Action)
		/// Delegates to child worktree row reducers.
		case worktrees(IdentifiedActionOf<RepositoryRowReducer>)
	}

	var body: some Reducer<State, Action> {
		Scope(\.header, action: \.header) {
			RepositoryRowReducer()
		}
		Reduce { state, action in
			switch action {
			case .toggleCollapse:
				state.isCollapsed.toggle()
				return .none

			case let .header(.delegate(action)):
				return .send(.rowDelegate(path: state.header.path, action))

			case let .worktrees(.element(id: path, action: .delegate(action))):
				return .send(.rowDelegate(path: path, action))

			case .cleanUpMergedTapped,
			     .header,
			     .remove,
			     .rowDelegate,
			     .worktrees:
				return .none
			}
		}
		.forEach(\.worktrees, action: \.worktrees) {
			RepositoryRowReducer()
		}
	}
}
