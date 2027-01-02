import AppKit
import SwiftUI
import TerminalFeature
import Testing
@testable import RepositoryFeature

@Suite("Background terminal starter")
@MainActor
struct BackgroundTerminalStarterTests {
	@Test("starts the shell of a tab opened for a one-time command with the panel hidden, and only that")
	func startsOneTimeTabs() async throws {
		let started = Started()
		let terminalViewStore = TerminalViewStore(shellExecutable: "/bin/cat", shellArguments: [])
		let oneTime = TerminalSession(repositoryPath: "/", startupCommand: "claude 'fix'", runsCommandOnce: true)
		let restored = TerminalSession(repositoryPath: "/", startupCommand: "claude")
		defer { terminalViewStore.killSessions(notIn: []) }

		let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [], backing: .buffered, defer: false)
		window.contentView = NSHostingView(rootView: BackgroundTerminalStarter(
			sessions: BackgroundTerminalStarter.waiting(in: [restored, oneTime]),
			terminalViewStore: terminalViewStore,
			events: TerminalPaneEvents(onStatusChange: { id, status, _ in
				MainActor.assumeIsolated {
					if status == .active { started.ids.append(id) }
				}
			})
		))
		window.contentView?.layoutSubtreeIfNeeded()

		for _ in 0 ..< 100 where started.ids.isEmpty {
			try await Task.sleep(for: .milliseconds(20))
		}
		#expect(started.ids == [oneTime.id])
	}

	@MainActor
	private final class Started {
		var ids: [UUID] = []
	}
}
