import AppSettings
import ComposableArchitecture
import Sharing
import SwiftUI
import TerminalFeature

/// Starts the shells of tabs opened in the background while the terminal panel is hidden. A pane
/// is otherwise made only when the panel shows it, so an automatic fix would wait for the user.
///
/// Only tabs opened for a one-time command: ones restored at launch are meant to wait.
///
/// While the main window is closed there is no view to do this, so `RepositoryAppModel` calls
/// `start` itself.
struct BackgroundTerminalStarter: View {
	let sessions: [TerminalSession]
	let terminalViewStore: TerminalViewStore
	let events: TerminalPaneEvents

	static func waiting(in sessions: some Sequence<TerminalSession>) -> [TerminalSession] {
		sessions.filter { $0.runsCommandOnce && $0.status == .launching }
	}

	/// Makes the sessions' panes, which starts their shells. A session that has one keeps it.
	static func start(
		_ sessions: [TerminalSession],
		in terminalViewStore: TerminalViewStore,
		events: TerminalPaneEvents
	) {
		@Shared(.terminalColorTheme)
		var colorTheme = TerminalThemeSelection.builtIn(.basicDark)
		@Shared(.terminalProfiles)
		var profiles: [TerminalProfile] = []
		@Shared(.terminalReadsImageFiles)
		var readsImageFiles = false

		for session in sessions {
			_ = terminalViewStore.view(
				for: session,
				colors: TerminalColors(colorTheme.resolve(profiles: profiles)),
				readsImageFiles: readsImageFiles,
				events: events
			)
		}
	}

	var body: some View {
		Color.clear
			.frame(width: 0, height: 0)
			.accessibilityHidden(true)
			.onChange(of: sessions.map(\.id), initial: true) {
				Self.start(sessions, in: terminalViewStore, events: events)
			}
	}
}

extension TerminalPaneEvents {
	/// What a pane reports, whether the panel shows it or it runs behind the list.
	@MainActor
	init(store: StoreOf<RepositoryListReducer>) {
		self.init(
			onStatusChange: { sessionId, status, report in
				MainActor.assumeIsolated {
					_ = store.send(.view(.terminalSessionStatusChanged(sessionId: sessionId, status: status, report: report)))
				}
			},
			onNotification: { sessionId, notification in
				MainActor.assumeIsolated {
					_ = store.send(.view(.terminalNotificationReceived(sessionId: sessionId, notification: notification)))
				}
			},
			onTitleChange: { sessionId, title in
				MainActor.assumeIsolated {
					_ = store.send(.view(.terminalSessionTitleChanged(sessionId: sessionId, title: title)))
				}
			},
			onOpenFile: { sessionId, link in
				MainActor.assumeIsolated {
					_ = store.send(.view(.terminalFileLinkClicked(sessionId: sessionId, link: link)))
				}
			}
		)
	}
}

extension TerminalColors {
	/// Resolved here so TerminalFeature needs no AppSettings dependency.
	init(_ theme: ResolvedTerminalTheme) {
		self.init(
			foreground: theme.foreground,
			background: theme.background,
			ansiPalette: theme.ansiPalette,
			cursor: theme.cursor,
			selection: theme.selection
		)
	}
}
