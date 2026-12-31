import ComposableArchitecture
import Foundation
import TerminalFeature

/// Reaches the Claude Code running in the window's terminal tabs.
@DependencyClient
struct ClaudePaneClient: Sendable {
	/// Pastes the messages into the first of the sessions that has Claude at its prompt, without
	/// pressing Return.
	var paste: @MainActor @Sendable (_ messages: [String], _ sessionIds: [UUID]) -> ClaudePasteOutcome = { _, _ in .notRunning }
}

extension ClaudePaneClient {
	/// Holds the panes' store weakly: the window owns it, and closing the window must release it,
	/// since that is what hangs up the shells.
	@MainActor
	static func live(_ terminalViewStore: TerminalViewStore) -> Self {
		Self(
			paste: { [weak terminalViewStore] messages, sessionIds in
				terminalViewStore?.pasteToClaude(messages, sessionIds: sessionIds) ?? .notRunning
			}
		)
	}
}

extension ClaudePaneClient: DependencyKey {
	/// No panes: `RootRepositoryView` puts in the client for its window's (`live(_:)`).
	static let liveValue = Self(paste: { _, _ in .notRunning })
}

extension ClaudePaneClient: TestDependencyKey {
	static let testValue = Self()
}
