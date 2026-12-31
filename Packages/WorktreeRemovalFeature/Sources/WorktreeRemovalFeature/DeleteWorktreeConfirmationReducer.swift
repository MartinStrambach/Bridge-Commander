import ComposableArchitecture
import Foundation

@Reducer
public struct DeleteWorktreeConfirmationReducer {
	@ObservableState
	public struct State: Equatable {
		let name: String
		/// The folder is already gone, so removing only clears git's record of the worktree.
		var isFolderMissing = false
		/// Whether removing it also deletes Xcode DerivedData: the setting is on and Xcode has
		/// built this worktree. False until that lookup comes back.
		var deletesDerivedData = false
		var forceRemoval: Bool = false
		var deleteLocalBranch: Bool = true
	}

	public enum Action: BindableAction {
		case binding(BindingAction<State>)
		case cancelTapped
		case confirmTapped(forceRemoval: Bool, deleteLocalBranch: Bool)
	}

	public init() {}

	public var body: some Reducer<State, Action> {
		BindingReducer()
		Reduce { _, action in
			switch action {
			case .binding,
			     .cancelTapped,
			     .confirmTapped:
				.none
			}
		}
	}
}
