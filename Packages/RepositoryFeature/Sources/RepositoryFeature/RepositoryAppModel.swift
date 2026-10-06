import AppKit
import ComposableArchitecture
import Observation
import SimulatorFeature
import TerminalFeature

/// The app's repository state and its terminal panes, owned by the app rather than the main
/// window so that the menu bar extra can show them while the window is closed — and so that
/// closing the window no longer hangs up every shell.
///
/// Work that used to start and stop with the window starts here instead: the launch (scan,
/// periodic refresh, tab restore), saving the tabs at quit, hanging up the shell of any session
/// that leaves the state, and starting background tabs while there is no window to do it.
@MainActor
public final class RepositoryAppModel {
	let store: StoreOf<RepositoryListReducer>
	/// Every pane's shell is told where the simulator MCP server listens and which session it is,
	/// so a `claude` started in it reaches the pane beside it (`ClaudeCodeRegistration`) and acts on
	/// its repository's device.
	let terminalViewStore: TerminalViewStore

	private var notificationObservers: [NSObjectProtocol] = []

	public init() {
		let terminalViewStore = TerminalViewStore(additionalEnvironment: { session in
			SimulatorMCPServer.shared.terminalEnvironment(sessionId: session.id, repositoryPath: session.repositoryPath)
		})
		self.terminalViewStore = terminalViewStore
		// Made together with the panes, so the store's `ClaudePaneClient` reaches them.
		self.store = Store(initialState: RepositoryListReducer.State()) {
			RepositoryListReducer()
		} withDependencies: {
			$0[ClaudePaneClient.self] = .live(terminalViewStore)
		}

		let center = NotificationCenter.default
		notificationObservers = [
			// Created with the app, before it has finished launching.
			center.addObserver(
				forName: NSApplication.didFinishLaunchingNotification,
				object: nil,
				queue: .main
			) { [weak self] _ in
				MainActor.assumeIsolated {
					_ = self?.store.send(.appLaunched)
				}
			},
			center.addObserver(
				forName: NSApplication.willTerminateNotification,
				object: nil,
				queue: .main
			) { [weak self] _ in
				MainActor.assumeIsolated {
					self?.saveTerminalTabs()
				}
			},
		]
		hangUpRemovedSessions()
		startBackgroundTabs()
	}

	/// Records the open tabs for the next launch. The shells' directories and Claude conversations
	/// are read here because only the panes know them; the reducer writes the file before `send`
	/// returns — while Claude is still running, before quitting hangs it up.
	private func saveTerminalTabs() {
		store.send(.view(.saveTerminalTabsRequested(panes: terminalViewStore.paneSnapshots())))
	}

	/// The reducer can drop a session without going through the buttons that kill panes directly,
	/// as it does when a worktree is deleted. Whatever the reason, a session that has left the
	/// state must hang up its shell rather than run on unseen — window or no window.
	private func hangUpRemovedSessions() {
		let ids = withObservationTracking {
			store.terminalSessions.ids
		} onChange: { [weak self] in
			// `onChange` fires before the change lands; read the new ids after it.
			Task { @MainActor in
				self?.hangUpRemovedSessions()
			}
		}
		terminalViewStore.killSessions(notIn: Set(ids))
	}

	/// The periodic refresh keeps running with the window closed, and can open a tab for an
	/// automatic fix; the window's `BackgroundTerminalStarter` is not there to start its shell.
	private func startBackgroundTabs() {
		let waiting = withObservationTracking {
			store.isWindowOpen ? [] : BackgroundTerminalStarter.waiting(in: store.terminalSessions)
		} onChange: { [weak self] in
			Task { @MainActor in
				self?.startBackgroundTabs()
			}
		}
		BackgroundTerminalStarter.start(waiting, in: terminalViewStore, events: TerminalPaneEvents(store: store))
	}
}
