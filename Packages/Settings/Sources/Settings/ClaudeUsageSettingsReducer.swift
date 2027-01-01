import ComposableArchitecture
import Foundation

/// Connects Claude Code's usage limits to the terminal toolbar and disconnects them again. The two
/// buttons are the only place where the app changes the user's Claude Code settings.
@Reducer
public struct ClaudeUsageSettingsReducer {
	@ObservableState
	public struct State: Equatable {
		/// `nil` until it is known, and when Claude Code's settings cannot be read (see `problem`).
		public var status: ClaudeUsageConnectionStatus?
		public var isWorking = false
		/// What the last Disconnect did, for as long as nothing else was done.
		public var disconnection: ClaudeUsageDisconnection?
		public var problem: String?

		public init() {}
	}

	public enum Action {
		/// The settings page appeared, or the user asks to look again.
		case refreshStatus
		case statusRefreshed(Result<ClaudeUsageConnectionStatus, any Error>)
		case connectButtonTapped
		case disconnectButtonTapped
		case connectFinished(Result<ClaudeUsageConnectionStatus, any Error>)
		case disconnectFinished(Result<ClaudeUsageDisconnection, any Error>)
	}

	@Dependency(ClaudeUsageClient.self)
	private var client

	private enum CancelID {
		case status
	}

	public init() {}

	public var body: some Reducer<State, Action> {
		Reduce { state, action in
			switch action {
			case .refreshStatus:
				guard !state.isWorking else {
					return .none
				}

				return .run { [client] send in
					await send(.statusRefreshed(Result { try await client.status() }))
				}
				.cancellable(id: CancelID.status, cancelInFlight: true)

			case let .statusRefreshed(.success(status)):
				if state.status != status {
					state.disconnection = nil
				}
				state.status = status
				state.problem = nil
				return .none

			case let .statusRefreshed(.failure(error)):
				state.status = nil
				state.problem = error.localizedDescription
				return .none

			case .connectButtonTapped:
				guard !state.isWorking else {
					return .none
				}

				Self.start(&state)
				return .merge(
					.cancel(id: CancelID.status),
					.run { [client] send in
						await send(.connectFinished(Result {
							try await client.connect()
							return try await client.status()
						}))
					}
				)

			case .disconnectButtonTapped:
				guard !state.isWorking else {
					return .none
				}

				Self.start(&state)
				return .merge(
					.cancel(id: CancelID.status),
					.run { [client] send in
						await send(.disconnectFinished(Result { try await client.disconnect() }))
					}
				)

			case let .connectFinished(.success(status)):
				state.isWorking = false
				state.status = status
				return .none

			case let .disconnectFinished(.success(disconnection)):
				state.isWorking = false
				state.status = disconnection == .keptForOtherApp ? .inSettingsOnly(usedByOtherApp: true) : .notConnected
				state.disconnection = disconnection
				return .none

			// The status stays as it was: a change that fails leaves things as they were.
			case let .connectFinished(.failure(error)), let .disconnectFinished(.failure(error)):
				state.isWorking = false
				state.problem = error.localizedDescription
				return .none
			}
		}
	}

	private static func start(_ state: inout State) {
		state.isWorking = true
		state.problem = nil
		state.disconnection = nil
	}
}
