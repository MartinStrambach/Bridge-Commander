import AppSettings
import ComposableArchitecture
import Foundation
import ToolsIntegration

// MARK: - Terminal Button Reducer

@Reducer
struct TerminalButtonReducer {
	@ObservableState
	struct State: Equatable {
		let repositoryPath: String

		@Shared(.terminalApp)
		var terminalApp = TerminalApp.systemTerminal

		@Shared(.terminalOpeningBehavior)
		var terminalOpeningBehavior = TerminalOpeningBehavior.newTab

		var mobileSubfolderPath: String

		init(repositoryPath: String, mobileSubfolderPath: String = "") {
			self.repositoryPath = repositoryPath
			self.mobileSubfolderPath = mobileSubfolderPath
		}
	}

	enum Action: Equatable {
		case openTerminalButtonTapped
	}

	var body: some Reducer<State, Action> {
		Reduce { state, action in
			switch action {
			case .openTerminalButtonTapped:
				.run { [
					path = state.repositoryPath,
					subfolder = state.mobileSubfolderPath.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
					app = state.terminalApp,
					behavior = state.terminalOpeningBehavior
				] _ in
					let targetPath = (path as NSString).appendingPathComponent(subfolder)
					try? await TerminalLauncher.openTerminal(at: targetPath, app: app, behavior: behavior)
				}
			}
		}
	}
}
