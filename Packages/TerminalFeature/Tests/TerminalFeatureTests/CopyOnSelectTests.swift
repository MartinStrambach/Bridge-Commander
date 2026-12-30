import AppKit
import SwiftTerm
import Testing

@testable import TerminalFeature

/// Covers the pane end of copy-on-select: that the selection actually reaches a pasteboard, and
/// that nothing is written when the setting is off. The rules for *what* is worth copying are
/// `SelectionCopyDeciderTests`.
@Suite("Copy on select", .serialized)
@MainActor
struct CopyOnSelectTests {

	/// A pane with a real terminal buffer, no shell attached: `startProcess` is the store's job, and
	/// feeding bytes straight in is enough to have something to select.
	private func makeView(
		writingTo pasteboard: NSPasteboard,
		copyOnSelect: Bool
	) -> TerminalPaneView {
		let view = TerminalPaneView(
			repositoryPath: "/tmp/repo",
			sessionId: UUID(),
			events: TerminalPaneEvents()
		)
		view.frame = NSRect(x: 0, y: 0, width: 600, height: 300)
		view.selectionPasteboard = pasteboard
		view.copiesSelectionAutomatically = copyOnSelect
		view.feed(text: "git status\r\n")

		return view
	}

	/// A pasteboard of this test's own, so a run never touches the clipboard of whoever started it,
	/// nor that of the same tests running in another worktree. The test releases it when done:
	/// a named pasteboard outlives the process.
	private func makePasteboard() -> NSPasteboard {
		let pasteboard = NSPasteboard.withUniqueName()
		pasteboard.clearContents()

		return pasteboard
	}

	@Test("highlighting text puts it on the pasteboard")
	func copiesTheSelection() {
		let pasteboard = makePasteboard()
		defer { pasteboard.releaseGlobally() }
		let view = makeView(writingTo: pasteboard, copyOnSelect: true)

		view.selectAll()
		view.copySelectionToPasteboard()

		#expect(pasteboard.string(forType: .string) == "git status")
	}

	@Test("releasing the mouse over a highlight copies it")
	func copiesOnMouseUp() {
		let pasteboard = makePasteboard()
		defer { pasteboard.releaseGlobally() }
		let view = makeView(writingTo: pasteboard, copyOnSelect: true)

		view.selectAll()
		view.mouseUp(with: mouseUpEvent(in: view))

		#expect(pasteboard.string(forType: .string) == "git status")
	}

	@Test("a pane left untouched writes nothing")
	func writesNothingWithoutASelection() {
		let pasteboard = makePasteboard()
		defer { pasteboard.releaseGlobally() }
		pasteboard.setString("something the user copied elsewhere", forType: .string)
		let view = makeView(writingTo: pasteboard, copyOnSelect: true)

		view.copySelectionToPasteboard()

		#expect(pasteboard.string(forType: .string) == "something the user copied elsewhere")
	}

	@Test("the pasteboard is left alone when the setting is off")
	func doesNotCopyWhenDisabled() {
		let pasteboard = makePasteboard()
		defer { pasteboard.releaseGlobally() }
		pasteboard.setString("something the user copied elsewhere", forType: .string)
		let view = makeView(writingTo: pasteboard, copyOnSelect: false)

		view.selectAll()
		view.mouseUp(with: mouseUpEvent(in: view))

		#expect(pasteboard.string(forType: .string) == "something the user copied elsewhere")
	}

	/// A release inside the pane. `mouseUp` reads the event to resolve the cell under the pointer,
	/// so it has to be a real `NSEvent` rather than a stub.
	private func mouseUpEvent(in view: NSView) -> NSEvent {
		NSEvent.mouseEvent(
			with: .leftMouseUp,
			location: NSPoint(x: view.bounds.midX, y: view.bounds.midY),
			modifierFlags: [],
			timestamp: ProcessInfo.processInfo.systemUptime,
			windowNumber: 0,
			context: nil,
			eventNumber: 0,
			clickCount: 1,
			pressure: 0
		)!
	}
}
