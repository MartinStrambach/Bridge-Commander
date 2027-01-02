import ComposableArchitecture
import Foundation
import TerminalFeature

/// Reaches the Claude Code running in the terminal tabs.
@DependencyClient
struct ClaudePaneClient: Sendable {
	/// Pastes the messages into the first of the sessions that has Claude at its prompt, without
	/// pressing Return.
	var paste: @MainActor @Sendable (_ messages: [String], _ sessionIds: [UUID]) -> ClaudePasteOutcome = { _, _ in .notRunning }
	/// Whether a program in any of the sessions has a dialog up, such as Claude asking for a
	/// permission in the middle of its work.
	var isBlockedOnDialog: @MainActor @Sendable (_ sessionIds: [UUID]) -> Bool = { _ in false }
}

extension ClaudePaneClient: DependencyKey {
	static let liveValue = Self(
		paste: { messages, sessionIds in
			TerminalViewStore.shared.pasteToClaude(messages, sessionIds: sessionIds)
		},
		isBlockedOnDialog: { sessionIds in
			TerminalViewStore.shared.isBlockedOnDialog(inAnyOf: sessionIds)
		}
	)
}

extension ClaudePaneClient: TestDependencyKey {
	static let testValue = Self()
}
