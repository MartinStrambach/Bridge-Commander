import AppKit
import Foundation
import SwiftTerm
import Testing

@testable import TerminalFeature

/// Copy-on-select, driven by real mouse events through SwiftTerm's own gesture handling, which
/// decides when a selection is finished.
@Suite("Copy on select", .serialized)
@MainActor
struct CopyOnSelectTests {

	/// A pane with a real terminal buffer, no shell attached: `startProcess` is the store's job, and
	/// feeding bytes straight in is enough to have something to select. It sits in a window that is
	/// never shown, so that event locations resolve to cells.
	private func makeView(
		showing text: String = "git status",
		writingTo pasteboard: NSPasteboard,
		copyOnSelect: Bool = true
	) -> TerminalPaneView {
		let view = TerminalPaneView(
			repositoryPath: "/tmp/repo",
			sessionId: UUID(),
			events: TerminalPaneEvents()
		)
		view.frame = NSRect(x: 0, y: 0, width: 600, height: 300)
		let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
		window.isReleasedWhenClosed = false
		window.contentView = view
		view.selectionPasteboard = pasteboard
		view.copiesSelectionAutomatically = copyOnSelect
		view.feed(text: text)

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

	@Test("highlighting text copies it")
	func copiesTheSelection() {
		let pasteboard = makePasteboard()
		defer { pasteboard.releaseGlobally() }
		let view = makeView(writingTo: pasteboard)

		dragAcrossFirstRow(of: view)

		#expect(pasteboard.string(forType: .string) == "git status")
	}

	/// Copied something elsewhere in between: the highlight must win again, though its text is the
	/// text this pane copied last.
	@Test("highlighting the same text again copies it again")
	func copiesTheSameTextAgain() {
		let pasteboard = makePasteboard()
		defer { pasteboard.releaseGlobally() }
		let view = makeView(writingTo: pasteboard)

		dragAcrossFirstRow(of: view)
		pasteboard.clearContents()
		pasteboard.setString("something the user copied elsewhere", forType: .string)
		dragAcrossFirstRow(of: view)

		#expect(pasteboard.string(forType: .string) == "git status")
	}

	@Test("Select All copies too")
	func copiesOnSelectAll() {
		let pasteboard = makePasteboard()
		defer { pasteboard.releaseGlobally() }
		let view = makeView(writingTo: pasteboard)

		view.selectAll(nil)

		#expect(pasteboard.string(forType: .string) == "git status")
	}

	@Test("a copied Claude Code quote loses its gutter")
	func dropsTheQuoteGutter() {
		let pasteboard = makePasteboard()
		defer { pasteboard.releaseGlobally() }
		let view = makeView(showing: "  \u{258E} quoted", writingTo: pasteboard)

		dragAcrossFirstRow(of: view)

		#expect(pasteboard.string(forType: .string) == "quoted")
	}

	@Test("a click that selects nothing, or a drag over blank cells, leaves the pasteboard alone")
	func writesNothingWithoutText() {
		let pasteboard = makePasteboard()
		defer { pasteboard.releaseGlobally() }
		pasteboard.setString("something the user copied elsewhere", forType: .string)
		let view = makeView(showing: "          ", writingTo: pasteboard)

		send(.leftMouseDown, x: 1, to: view)
		send(.leftMouseUp, x: 1, to: view)
		#expect(pasteboard.string(forType: .string) == "something the user copied elsewhere")

		dragAcrossFirstRow(of: view)
		#expect(view.getSelection() != nil)
		#expect(pasteboard.string(forType: .string) == "something the user copied elsewhere")
	}

	@Test("the pasteboard is left alone when the setting is off")
	func doesNotCopyWhenDisabled() {
		let pasteboard = makePasteboard()
		defer { pasteboard.releaseGlobally() }
		pasteboard.setString("something the user copied elsewhere", forType: .string)
		let view = makeView(writingTo: pasteboard, copyOnSelect: false)

		dragAcrossFirstRow(of: view)

		#expect(view.getSelection() == "git status")
		#expect(pasteboard.string(forType: .string) == "something the user copied elsewhere")
	}

	/// Drags from the first cell of the top row to near its end, well past the text.
	private func dragAcrossFirstRow(of view: TerminalPaneView) {
		send(.leftMouseDown, x: 1, to: view)
		send(.leftMouseDragged, x: 200, to: view)
		send(.leftMouseDragged, x: 400, to: view)
		send(.leftMouseUp, x: 400, to: view)
	}

	/// Hands the view a mouse event in its top row.
	private func send(_ type: NSEvent.EventType, x: CGFloat, to view: TerminalPaneView) {
		let event = NSEvent.mouseEvent(
			with: type,
			location: NSPoint(x: x, y: view.bounds.maxY - 6),
			modifierFlags: [],
			timestamp: ProcessInfo.processInfo.systemUptime,
			windowNumber: view.window?.windowNumber ?? 0,
			context: nil,
			eventNumber: 0,
			clickCount: 1,
			pressure: 1
		)!
		switch type {
		case .leftMouseDown:
			view.mouseDown(with: event)
		case .leftMouseDragged:
			view.mouseDragged(with: event)
		default:
			view.mouseUp(with: event)
		}
	}
}
