import ComposableArchitecture
import Foundation
import GitCore

// MARK: - Abort Button Reducer

/// Aborts the merge, rebase or `git am` under way.
@Reducer
public struct AbortButtonReducer {
	@ObservableState
	public struct State: Equatable {
		let repositoryPath: String
		/// What is being aborted right now.
		var abortingOperation: GitOngoingOperation?
		@Presents var confirmationDialog: ConfirmationDialogState<Action.ConfirmAction>?
	}

	public enum Action: Equatable {
		case abortTapped(GitOngoingOperation)
		case confirmationDialog(PresentationAction<ConfirmAction>)
		case abortCompleted(GitOngoingOperation, success: Bool, error: String?)

		public enum ConfirmAction: Equatable {
			case confirmAbort(GitOngoingOperation)
		}
	}

	@Dependency(GitClient.self)
	private var gitClient

	public var body: some Reducer<State, Action> {
		Reduce { state, action in
			switch action {
			case let .abortTapped(operation):
				state.confirmationDialog = Self.confirmation(for: operation)
				return .none

			case let .confirmationDialog(.presented(.confirmAbort(operation))):
				state.abortingOperation = operation
				return .run { [path = state.repositoryPath, gitClient] send in
					do {
						try await gitClient.abort(operation: operation, at: path)
						await send(.abortCompleted(operation, success: true, error: nil))
					}
					catch {
						await send(.abortCompleted(operation, success: false, error: error.localizedDescription))
					}
				}

			case .confirmationDialog:
				return .none

			case .abortCompleted:
				state.abortingOperation = nil
				return .none
			}
		}
		.ifLet(\.$confirmationDialog, action: \.confirmationDialog)
	}

	static func confirmation(for operation: GitOngoingOperation) -> ConfirmationDialogState<Action.ConfirmAction> {
		ConfirmationDialogState {
			TextState("Abort the \(operation.name)?")
		} actions: {
			ButtonState(role: .destructive, action: .confirmAbort(operation)) {
				TextState("Abort \(operation.title)")
			}
			ButtonState(role: .cancel) {
				TextState("Cancel")
			}
		} message: {
			TextState(operation.abortExplanation)
		}
	}
}
