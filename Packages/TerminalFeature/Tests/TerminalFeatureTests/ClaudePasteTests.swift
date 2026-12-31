import AppKit
import Darwin
import Foundation
import SwiftTerm
import Testing

@testable import TerminalFeature

/// Polls `condition` until it holds or `timeout` passes.
@MainActor
private func eventually(
	within timeout: Duration = .seconds(5),
	_ condition: @MainActor () -> Bool
) async -> Bool {
	let clock = ContinuousClock()
	let deadline = clock.now + timeout
	while clock.now < deadline {
		if condition() {
			return true
		}

		try? await Task.sleep(for: .milliseconds(50))
	}
	return condition()
}

/// Pasting for Claude must reach only a Claude that is at its prompt: in a shell, or one that has
/// not turned bracketed paste on, the line breaks would run the text.
@MainActor
@Suite(.serialized)
struct ClaudePasteTests {
	private static let bracketedPasteOn = "\u{1B}[?2004h"

	/// `cat` under the name `claude` in the foreground of a real pseudo-terminal, as in
	/// `ClaudeSessionTests`. What is pasted shows up through the terminal's echo.
	@MainActor
	private final class Panes {
		let store: TerminalViewStore
		private let directory: URL

		init(name: String = "claude") throws {
			directory = FileManager.default.temporaryDirectory
				.appending(component: "ClaudePasteTests-\(UUID().uuidString)")
			try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
			let program = directory.appending(component: name)
			try FileManager.default.createSymbolicLink(at: program, withDestinationURL: URL(fileURLWithPath: "/bin/cat"))
			store = TerminalViewStore(shellExecutable: program.path, shellArguments: [])
		}

		func open() async throws -> TerminalPaneView {
			let view = store.view(
				for: TerminalSession(repositoryPath: "/"),
				colors: TerminalColors(foreground: .white, background: .black),
				events: TerminalPaneEvents()
			)
			let pid = view.process.shellPid
			try #require(pid > 0)
			// Until the exec lands, the child still carries the test runner's arguments.
			try #require(await eventually {
				PtyForegroundProcess.arguments(ofProcess: pid)?.first?.hasPrefix(self.directory.path) == true
			})
			return view
		}

		func close() {
			store.killSessions(notIn: [])
			try? FileManager.default.removeItem(at: directory)
		}
	}

	private func text(of view: TerminalPaneView) -> String {
		String(decoding: view.getBufferAsData(), as: UTF8.self)
	}

	@Test func pastesEachMessageAsItsOwnPaste() async throws {
		let panes = try Panes()
		defer { panes.close() }
		let view = try await panes.open()
		view.feed(text: Self.bracketedPasteOn)

		#expect(panes.store.pasteToClaude(["first note", "second note"], sessionIds: [view.sessionId])
			== .pasted(sessionId: view.sessionId))

		// The echo shows the escapes around each paste as `^[[200~` and `^[[201~`.
		#expect(await eventually { self.text(of: view).contains("second note") })
		#expect(await eventually { self.text(of: view).components(separatedBy: "[201~").count == 3 })
		#expect(text(of: view).components(separatedBy: "[200~").count == 3)
	}

	@Test func skipsPanesThatWouldRunTheText() async throws {
		let shells = try Panes(name: "zsh")
		defer { shells.close() }
		let shell = try await shells.open()
		shell.feed(text: Self.bracketedPasteOn)
		#expect(shells.store.pasteToClaude(["note"], sessionIds: [shell.sessionId]) == .notRunning)

		let panes = try Panes()
		defer { panes.close() }
		let starting = try await panes.open()
		#expect(panes.store.pasteToClaude(["note"], sessionIds: [starting.sessionId]) == .notRunning)
		#expect(panes.store.pasteToClaude(["note"], sessionIds: [UUID()]) == .notRunning)
	}

	@Test func goesToTheFirstSessionWithoutADialog() async throws {
		let panes = try Panes()
		defer { panes.close() }
		let asking = try await panes.open()
		let free = try await panes.open()
		for view in [asking, free] {
			view.feed(text: Self.bracketedPasteOn)
		}
		asking.feed(text: "\u{1B}]7501;state=blocked:app=claude-code:kind=permission\u{1B}\\")
		try #require(await eventually { asking.isBlockedOnDialog })

		#expect(panes.store.isBlockedOnDialog(inAnyOf: [free.sessionId, asking.sessionId]))
		#expect(!panes.store.isBlockedOnDialog(inAnyOf: [free.sessionId, UUID()]))
		#expect(panes.store.pasteToClaude(["note"], sessionIds: [asking.sessionId]) == .blocked)
		#expect(panes.store.pasteToClaude(["note"], sessionIds: [asking.sessionId, free.sessionId])
			== .pasted(sessionId: free.sessionId))
	}
}
