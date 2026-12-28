import AppUI
import ComposableArchitecture
import SimulatorFeature
import SwiftUI
import TerminalFeature

/// The main window's Repositories section: the list with the terminal panel over it.
public struct RepositoriesView: View {
	private let window: RepositoriesWindow
	private let sectionSwitcher: AppSectionSwitcher

	/// `sectionSwitcher` heads the list, where the window title used to be.
	public init(window: RepositoriesWindow, sectionSwitcher: AppSectionSwitcher) {
		self.window = window
		self.sectionSwitcher = sectionSwitcher
	}

	public var body: some View {
		RepositoryListView(
			store: window.store,
			sectionSwitcher: sectionSwitcher,
			terminalViewStore: window.terminalViewStore
		)
	}
}

/// A window's repository store and the terminal panes it pastes into, made together so the store's
/// `ClaudePaneClient` reaches this window's panes. Whoever shows `RepositoriesView` keeps it for as
/// long as the window is open.
@MainActor
public struct RepositoriesWindow {
	/// Every pane's shell is told where the simulator MCP server listens and given a token of its
	/// own, so a `claude` started in it is let in, reaches the pane beside it
	/// (`ClaudeCodeRegistration`) and acts on its repository's device. It is also given the settings
	/// an automatic fix's Claude starts with (`ClaudeWakeUpClient`).
	let terminalViewStore: TerminalViewStore
	let store: StoreOf<RepositoryListReducer>

	/// Whether the terminal panel covers the list, its header included.
	public var isTerminalOpen: Bool {
		store.terminalLayout != nil
	}

	public init() {
		let terminalViewStore = TerminalViewStore(additionalEnvironment: { session in
			SimulatorMCPServer.shared.terminalEnvironment(sessionId: session.id, repositoryPath: session.repositoryPath)
				+ [ClaudeWakeUpClient.terminalEnvironment(sessionId: session.id)]
		})
		self.terminalViewStore = terminalViewStore
		self.store = Store(initialState: RepositoryListReducer.State()) {
			RepositoryListReducer()
		} withDependencies: {
			$0[ClaudePaneClient.self] = .live(terminalViewStore)
		}
	}
}
