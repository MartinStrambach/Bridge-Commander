import AppKit
import SwiftUI
import Testing
@testable import AppUI

@MainActor
@Suite("Scrollable alert")
struct ScrollableAlertTests {
	@Observable
	final class Model {
		var alert: ScrollableAlert?
		@ObservationIgnored
		var dismissals = 0
	}

	private struct Host: View {
		let model: Model

		var body: some View {
			Color.clear
				.frame(width: 20, height: 20)
				.scrollableAlert(
					model.alert,
					onDismiss: {
						model.dismissals += 1
						model.alert = nil
					}
				)
		}
	}

	private let model = Model()
	private let window: NSWindow
	private let alert = ScrollableAlert(title: "Push Failed", message: "rejected", isError: true, actionTitle: "Force Push")

	init() {
		window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 50, height: 50), styleMask: [], backing: .buffered, defer: false)
		window.isReleasedWhenClosed = false
		window.contentView = NSHostingView(rootView: Host(model: model))
		// SwiftUI updates only a window that is on screen; this one is outside every screen.
		window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
		window.orderFrontRegardless()
	}

	@Test("OK closes it, tells the caller once, and the same alert can be shown again")
	func okDismisses() async throws {
		defer { window.close() }
		for count in 1 ... 2 {
			model.alert = alert
			try await waitForSheet(shown: true)

			try pressReturn(in: #require(window.attachedSheet))
			try await waitForSheet(shown: false)

			#expect(model.dismissals == count)
			#expect(model.alert == nil)
		}
	}

	@Test("clearing the alert closes it without reporting a dismissal")
	func callerCloses() async throws {
		defer { window.close() }
		model.alert = alert
		try await waitForSheet(shown: true)

		model.alert = nil
		try await waitForSheet(shown: false)

		#expect(model.dismissals == 0)
	}

	@Test("another alert takes the place of the one shown, and is not taken for dismissed")
	func replaced() async throws {
		defer { window.close() }
		model.alert = alert
		try await waitForSheet(shown: true)

		let next = ScrollableAlert(title: "Operation Failed", message: "conflict", isError: true)
		model.alert = next
		// Long enough for a sheet to close and another to open.
		try await Task.sleep(for: .seconds(1.5))
		#expect(model.alert == next)
		#expect(model.dismissals == 0)

		try pressReturn(in: #require(window.attachedSheet))
		try await waitForSheet(shown: false)
		#expect(model.dismissals == 1)
	}

	private func pressReturn(in sheet: NSWindow) throws {
		let event = try #require(NSEvent.keyEvent(
			with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: sheet.windowNumber,
			context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
		))
		#expect(sheet.performKeyEquivalent(with: event))
	}

	private func waitForSheet(shown: Bool) async throws {
		let deadline = ContinuousClock.now + .seconds(5)
		while (window.attachedSheet != nil) != shown, ContinuousClock.now < deadline {
			try await Task.sleep(for: .milliseconds(10))
		}
		#expect((window.attachedSheet != nil) == shown)
	}
}
