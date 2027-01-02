import AppSettings
import ComposableArchitecture
import Foundation
import AppUI

@Reducer
public struct DeleteWorktreeButtonReducer {
	@ObservableState
	public struct State: Equatable {
		let name: String
		let path: String
		/// The group's configured default branch, which a delete never removes. Empty = master/main.
		public var defaultBranch: String
		/// The group's repository, where git runs once the worktree's own folder is gone.
		public var repositoryPath: String?
		/// See `ScannedRepository.isFolderMissing`.
		public var isFolderMissing = false
		public internal(set) var isRemoving: Bool = false
		@Shared(.deleteDerivedDataOnWorktreeDelete)
		var deleteDerivedDataOnWorktreeDelete = true
		@Presents
		var confirmationSheet: DeleteWorktreeConfirmationReducer.State?
		@Presents
		var errorAlert: AlertState<Action.ErrorAlert>?
		@Presents
		var removalWarningAlert: AlertState<Action.RemovalWarningAlert>?

		/// Whether the worktree's row has to stay although a scan no longer finds the worktree.
		/// Git drops it from its list before the delete has cleared the branch and DerivedData,
		/// and the watcher rescans within the second: a row taken then leaves the delete's result
		/// with nowhere to go, and takes the warning alert, which hangs off the row, with it. Not
		/// for an error: git refused, so the worktree is still there and still scanned.
		public var holdsRowAfterRemoval: Bool {
			isRemoving || removalWarningAlert != nil
		}

		public init(
			name: String,
			path: String,
			defaultBranch: String,
			repositoryPath: String? = nil,
			isFolderMissing: Bool = false
		) {
			self.name = name
			self.path = path
			self.defaultBranch = defaultBranch
			self.repositoryPath = repositoryPath
			self.isFolderMissing = isFolderMissing
		}
	}

	public enum Action {
		case showConfirmation
		case derivedDataChecked(found: Bool)
		case confirmationSheet(PresentationAction<DeleteWorktreeConfirmationReducer.Action>)
		case errorAlert(PresentationAction<ErrorAlert>)
		case removalWarningAlert(PresentationAction<RemovalWarningAlert>)
		case didRemoveSuccessfully
		case didRemoveSuccessfullyWithWarning(String)
		case didFailWithError(String)

		public enum ErrorAlert: Equatable {}
		public enum RemovalWarningAlert: Equatable {}
	}

	@Dependency(WorktreeRemovalClient.self)
	private var worktreeRemovalClient

	public init() {}

	public var body: some Reducer<State, Action> {
		Reduce { state, action in
			switch action {
			case .showConfirmation:
				state.confirmationSheet = DeleteWorktreeConfirmationReducer.State(
					name: state.name,
					isFolderMissing: state.isFolderMissing
				)
				guard state.deleteDerivedDataOnWorktreeDelete else {
					return .none
				}
				return .run { [path = state.path, worktreeRemovalClient] send in
					await send(.derivedDataChecked(found: worktreeRemovalClient.hasDerivedData(worktreePath: path)))
				}

			case let .derivedDataChecked(found):
				state.confirmationSheet?.deletesDerivedData = found
				return .none

			case let .confirmationSheet(.presented(.confirmTapped(forceRemoval: force, deleteLocalBranch: deleteLocalBranch))):
				// What the sheet said, not `state.isFolderMissing`: a rescan while the sheet is up
				// clears that once the folder is back, and the user agreed to losing no folder.
				let saidFolderIsMissing = state.confirmationSheet?.isFolderMissing ?? false
				state.confirmationSheet = nil
				state.isRemoving = true
				let removal = WorktreeRemoval(
					name: state.name,
					path: state.path,
					repositoryPath: state.repositoryPath,
					defaultBranch: state.defaultBranch,
					force: force,
					deletesLocalBranch: deleteLocalBranch,
					deletesDerivedData: state.deleteDerivedDataOnWorktreeDelete,
					onlyIfFolderMissing: saidFolderIsMissing
				)
				return .run { [worktreeRemovalClient] send in
					do {
						let warnings = try await worktreeRemovalClient.remove(removal)
						if warnings.isEmpty {
							await send(.didRemoveSuccessfully)
						}
						else {
							await send(.didRemoveSuccessfullyWithWarning(warnings.joined(separator: "\n\n")))
						}
					}
					catch {
						await send(.didFailWithError(error.localizedDescription))
					}
				}

			case .confirmationSheet(.presented(.cancelTapped)):
				state.confirmationSheet = nil
				return .none

			case .confirmationSheet:
				return .none

			case .didRemoveSuccessfully:
				state.isRemoving = false
				return .none

			case let .didRemoveSuccessfullyWithWarning(message):
				state.isRemoving = false
				state.removalWarningAlert = AlertState {
					TextState("Worktree Removed")
				} actions: {
					ButtonState(role: .cancel) { TextState("OK") }
				} message: {
					TextState("Worktree was removed successfully, but:\n\n\(message)")
				}
				return .none

			case let .didFailWithError(error):
				state.isRemoving = false
				state.errorAlert = AlertState {
					TextState("Removal Error")
				} actions: {
					ButtonState(role: .cancel) {
						TextState("OK")
					}
				} message: {
					TextState(error)
				}
				return .none

			case .errorAlert:
				return .none

			case .removalWarningAlert:
				return .none
			}
		}
		.ifLet(\.$confirmationSheet, action: \.confirmationSheet) {
			DeleteWorktreeConfirmationReducer()
		}
		.ifLet(\.$errorAlert, action: \.errorAlert)
		.ifLet(\.$removalWarningAlert, action: \.removalWarningAlert)
	}
}
