import AppSettings
import ClaudeCode
import ComposableArchitecture
import Foundation
import PullRequestMenu
import TerminalFeature

/// The tabs that close by themselves unless something happens in them for `delay`.
struct IdleAutomaticTabs: Equatable {
	/// Nil when nothing closes by itself, and then there are no tabs either.
	var delay: Duration?
	var sessionIds: Set<UUID> = []
}

extension RepositoryListReducer.State {
	/// The finished tabs of the app's own fixes that are not on screen. What a fix did is in the
	/// branch; what a command of the user's found may be in its tab alone.
	var idleAutomaticTabs: IdleAutomaticTabs {
		guard let delay = automaticTabCloseDelay.duration else {
			return IdleAutomaticTabs()
		}

		let sessions = terminalSessions.filter {
			$0.isFinishedAutomaticRun
				&& $0.automaticRunKind == DueFix.fixTabKind
				&& $0.id != terminalLayout?.activeSessionId
		}
		return IdleAutomaticTabs(delay: delay, sessionIds: Set(sessions.map(\.id)))
	}
}

/// Tells whether the Claude in a tab has a wake-up scheduled, which its status does not.
@DependencyClient
struct ClaudeWakeUpClient: Sendable {
	var isPending: @Sendable (_ sessionId: UUID) -> Bool = { _ in false }
}

extension ClaudeWakeUpClient {
	/// What a tab's shell needs for its Claude to tell.
	static func terminalEnvironment(sessionId: UUID) -> String {
		ClaudeWakeUpHook.environment(marker: marker(sessionId: sessionId))
	}

	private static func marker(sessionId: UUID) -> URL {
		FileManager.default.temporaryDirectory.appending(component: "claude-wake-up-\(sessionId.uuidString)")
	}
}

extension ClaudeWakeUpClient: DependencyKey {
	static let liveValue = Self(
		isPending: { sessionId in
			FileManager.default.fileExists(atPath: marker(sessionId: sessionId).path(percentEncoded: false))
		}
	)
}

extension ClaudeWakeUpClient: TestDependencyKey {
	static let testValue = Self()
}
