import ComposableArchitecture
import Foundation
import GitCore

@Reducer
public struct MergeStatus: Sendable {
	@ObservableState
	public struct State: Equatable {
		let repositoryPath: String
		/// The merge, rebase or `git am` under way.
		var ongoingOperation: GitOngoingOperation?
		var isLoading = false
		/// Off while the panel shows the whole branch, where nothing is written to git.
		var canWrite = true
		/// Finishing commits, which finishes only a merge.
		var canFinish: Bool {
			canWrite && ongoingOperation == .merge
		}

		@Presents
		var confirmationDialog: ConfirmationDialogState<Action.ConfirmAction>?
	}

	public enum Action {
		case finishMergeButtonTapped
		case finishMergeCompleted(Result<Void, Error>)
		case abortButtonTapped
		case abortCompleted(Result<Void, Error>)
		case confirmationDialog(PresentationAction<ConfirmAction>)
		case loadStatusResponse(GitOngoingOperation?)
		case delegate(Delegate)

		public enum ConfirmAction: Equatable, Sendable {
			case confirmAbort(GitOngoingOperation)
		}

		public enum Delegate {
			case operationCompleted(Result<Void, Error>)
		}
	}

	@Dependency(GitClient.self)
	private var gitClient

	public var body: some Reducer<State, Action> {
		Reduce { state, action in
			switch action {
			case let .loadStatusResponse(operation):
				if operation != state.ongoingOperation {
					// It asks about the operation that was; left set, it would come up with the next one's banner.
					state.confirmationDialog = nil
				}
				state.ongoingOperation = operation
				return .none

			case .finishMergeButtonTapped where !state.canFinish,
			     .abortButtonTapped where !state.canWrite:
				return .none

			case .finishMergeButtonTapped:
				state.isLoading = true
				return .run { [path = state.repositoryPath] send in
					await send(.finishMergeCompleted(Result { try await GitMergeHelper.finishMerge(at: path) }))
				}

			case .abortButtonTapped:
				state.confirmationDialog = state.ongoingOperation.map(Self.abortConfirmation)
				return .none

			case let .confirmationDialog(.presented(.confirmAbort(operation))):
				state.isLoading = true
				return .run { [path = state.repositoryPath, gitClient] send in
					await send(.abortCompleted(Result { try await gitClient.abort(operation: operation, at: path) }))
				}

			case .confirmationDialog:
				return .none

			case let .finishMergeCompleted(result),
			     let .abortCompleted(result):
				state.isLoading = false
				return .send(.delegate(.operationCompleted(result)))

			case .delegate:
				return .none
			}
		}
		.ifLet(\.$confirmationDialog, action: \.confirmationDialog)
	}

	static func abortConfirmation(of operation: GitOngoingOperation) -> ConfirmationDialogState<Action.ConfirmAction> {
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
