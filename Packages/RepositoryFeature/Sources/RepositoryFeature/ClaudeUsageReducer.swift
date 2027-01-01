import ClaudeCode
import ComposableArchitecture
import Foundation
import Settings

/// Keeps the terminal toolbar's Claude usage limits current while the panel is open.
@Reducer
struct ClaudeUsageReducer {
	@ObservableState
	struct State: Equatable {
		/// Empty unless the limits are connected in Settings and Claude has answered since.
		var limits = ClaudeRateLimits()
	}

	enum Action {
		/// The indicator is on screen: reads the numbers now and every ten seconds, until the panel
		/// hides.
		case task
		case limitsChanged(ClaudeRateLimits)
	}

	@Dependency(ClaudeUsageClient.self)
	private var client

	@Dependency(\.continuousClock)
	private var clock

	@Dependency(\.date)
	private var date

	private enum CancelID {
		case updates
	}

	var body: some Reducer<State, Action> {
		Reduce { state, action in
			switch action {
			case .task:
				// Read again rather than watched: a limit also goes away by time alone, when it is
				// reset, and a read is a few small files.
				return .run { [client, clock, date, shown = state.limits] send in
					var shown = shown
					while !Task.isCancelled {
						let limits = await client.limits(date.now)
						if limits != shown {
							shown = limits
							await send(.limitsChanged(limits))
						}
						try await clock.sleep(for: .seconds(10))
					}
				}
				.cancellable(id: CancelID.updates, cancelInFlight: true)

			case let .limitsChanged(limits):
				state.limits = limits
				return .none
			}
		}
	}
}
