import ComposableArchitecture
import Foundation
import GitCore

@Reducer
public struct MergeStatus: Sendable {
	@ObservableState
	public struct State: Equatable {
		let repositoryPath: String
		var isMergeInProgress = false
		var isLoading = false
		/// Off while the panel shows the whole branch, where nothing is written to git.
		var canFinish = true
	}

	public enum Action {
		case finishMergeButtonTapped
		case finishMergeCompleted(Result<Void, Error>)
		case loadStatusResponse(Bool)
		case delegate(Delegate)

		public enum Delegate {
			case operationCompleted(Result<Void, Error>)
		}
	}

	public var body: some Reducer<State, Action> {
		Reduce { state, action in
			switch action {
			case let .loadStatusResponse(isMergeInProgress):
				state.isMergeInProgress = isMergeInProgress
				return .none

			case .finishMergeButtonTapped where !state.canFinish:
				return .none

			case .finishMergeButtonTapped:
				state.isLoading = true
				return .run { [path = state.repositoryPath] send in
					await send(.finishMergeCompleted(Result { try await GitMergeHelper.finishMerge(at: path) }))
				}

			case let .finishMergeCompleted(result):
				state.isLoading = false
				return .send(.delegate(.operationCompleted(result)))

			case .delegate:
				return .none
			}
		}
	}
}
