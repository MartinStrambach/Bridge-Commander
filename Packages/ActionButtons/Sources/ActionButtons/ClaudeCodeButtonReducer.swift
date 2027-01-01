import AppSettings
import ClaudeCode
import ComposableArchitecture
import Foundation
import ToolsIntegration

@Reducer
public struct ClaudeCodeButtonReducer {
	@ObservableState
	public struct State: Equatable {
		public let repositoryPath: String
		public var isLaunching = false

		@Shared(.terminalApp)
		public var terminalApp = TerminalApp.systemTerminal

		@Shared(.claudeCodeOpeningBehavior)
		public var claudeCodeOpeningBehavior = TerminalOpeningBehavior.newWindow

		public var mobileSubfolderPath: String

		@Presents
		public var alert: AlertState<Action.Alert>?

		public init(repositoryPath: String, mobileSubfolderPath: String = "") {
			self.repositoryPath = repositoryPath
			self.mobileSubfolderPath = mobileSubfolderPath
		}
	}

	public enum Action: Equatable {
		case launchClaudeCodeButtonTapped
		case didLaunchClaudeCode
		case launchFailed(String)
		case alert(PresentationAction<Alert>)

		public enum Alert: Equatable {}
	}

	public init() {}

	public var body: some Reducer<State, Action> {
		Reduce { state, action in
			switch action {
			case .launchClaudeCodeButtonTapped:
				state.isLaunching = true
				return .run { [
					path = state.repositoryPath,
					subfolder = state.mobileSubfolderPath.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
					app = state.terminalApp,
					behavior = state.claudeCodeOpeningBehavior
				] send in
					let targetPath = (path as NSString).appendingPathComponent(subfolder)
					do {
						try await TerminalLauncher.openTerminal(
							at: targetPath,
							app: app,
							behavior: behavior,
							command: ClaudeCommand.make()
						)
						await send(.didLaunchClaudeCode)
					}
					catch {
						await send(.launchFailed(error.localizedDescription))
					}
				}

			case .didLaunchClaudeCode:
				state.isLaunching = false
				return .none

			case let .launchFailed(errorMessage):
				state.isLaunching = false
				state.alert = AlertState {
					TextState("Failed to Launch Claude Code")
				} message: {
					TextState(errorMessage)
				}
				return .none

			case .alert:
				return .none
			}
		}
		.ifLet(\.$alert, action: \.alert)
	}
}
