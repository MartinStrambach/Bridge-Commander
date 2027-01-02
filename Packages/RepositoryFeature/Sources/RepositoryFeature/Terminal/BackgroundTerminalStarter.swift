import AppSettings
import Sharing
import SwiftUI
import TerminalFeature

/// Starts the shells of tabs opened in the background while the terminal panel is hidden. A pane
/// is otherwise made only when the panel shows it, so an automatic fix would wait for the user.
///
/// Only tabs opened for a one-time command: ones restored at launch are meant to wait.
struct BackgroundTerminalStarter: View {
	let sessions: [TerminalSession]
	let terminalViewStore: TerminalViewStore
	let events: TerminalPaneEvents

	@Shared(.terminalColorTheme)
	private var colorTheme = TerminalThemeSelection.builtIn(.basicDark)

	@Shared(.terminalProfiles)
	private var profiles: [TerminalProfile] = []

	@Shared(.terminalReadsImageFiles)
	private var readsImageFiles = false

	static func waiting(in sessions: some Sequence<TerminalSession>) -> [TerminalSession] {
		sessions.filter { $0.runsCommandOnce && $0.status == .launching }
	}

	var body: some View {
		Color.clear
			.frame(width: 0, height: 0)
			.accessibilityHidden(true)
			.onChange(of: sessions.map(\.id), initial: true) {
				for session in sessions {
					_ = terminalViewStore.view(
						for: session,
						colors: TerminalColors(colorTheme.resolve(profiles: profiles)),
						readsImageFiles: readsImageFiles,
						events: events
					)
				}
			}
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
