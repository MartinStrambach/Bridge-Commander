import AppKit
import SwiftUI
import Testing
@testable import AppUI

@MainActor
@Suite("AppKit presentation")
struct AppKitPresentationTests {
	@Observable
	final class Model {
		var isPresented = false
		@ObservationIgnored
		var presentations = 0
		@ObservationIgnored
		var end: (@MainActor () -> Void)?
	}

	private struct Host: View {
		let model: Model

		var body: some View {
			Color.clear
				.frame(width: 20, height: 20)
				.appKitPresentation(isPresented: model.isPresented, onEnd: { model.isPresented = false }) { _, ended in
					model.presentations += 1
					model.end = ended
				}
		}
	}

	private let model = Model()
	private let window: NSWindow

	init() {
		window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 50, height: 50), styleMask: [], backing: .buffered, defer: false)
		window.isReleasedWhenClosed = false
		window.contentView = NSHostingView(rootView: Host(model: model))
		// SwiftUI updates only a window that is on screen; this one is outside every screen.
		window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
		window.orderFrontRegardless()
	}

	@Test("it presents each time it is asked to")
	func presentsAgain() async throws {
		defer { window.close() }
		for count in 1 ... 3 {
			model.isPresented = true
			try await waitForPresentations(count)
			model.end?()
			#expect(!model.isPresented)
			try await Task.sleep(for: .milliseconds(50))
		}
	}

	@Test("it presents again when asked before SwiftUI has drawn the end of the last one")
	func presentsAgainAtOnce() async throws {
		defer { window.close() }
		model.isPresented = true
		try await waitForPresentations(1)

		model.end?()
		model.isPresented = true

		try await waitForPresentations(2)
	}

	@Test("it presents again while the end of the last one is still being animated")
	func presentsAgainDuringAnimation() async throws {
		defer { window.close() }
		model.isPresented = true
		try await waitForPresentations(1)

		withAnimation(.linear(duration: 1)) { model.end?() }
		try await Task.sleep(for: .milliseconds(200))
		model.isPresented = true

		try await waitForPresentations(2)
	}

	@Test("a view update while it is shown does not present it twice")
	func presentsOnce() async throws {
		defer { window.close() }
		model.isPresented = true
		try await waitForPresentations(1)

		window.contentView?.needsLayout = true
		(window.contentView as? NSHostingView<Host>)?.rootView = Host(model: model)
		try await Task.sleep(for: .milliseconds(100))

		#expect(model.presentations == 1)
	}

	private func waitForPresentations(_ count: Int) async throws {
		let deadline = ContinuousClock.now + .seconds(3)
		while model.presentations < count, ContinuousClock.now < deadline {
			try await Task.sleep(for: .milliseconds(10))
		}
		#expect(model.presentations == count)
	}
}

/// The repository list's case: `List` builds its rows as they scroll into view, from the ones that
/// scrolled out.
@MainActor
@Suite("AppKit presentation in a list")
struct AppKitPresentationInListTests {
	final class Log {
		/// Presses the button of a row that is in the list now.
		var press: [Int: @MainActor () -> Void] = [:]
		var presented: [Int] = []
	}

	/// Like `ActionMenuButton`, it uses its state for the presentation alone.
	private struct Row: View {
		let id: Int
		let log: Log
		@State
		private var isPresented = false

		var body: some View {
			Color.clear
				.frame(height: 50)
				.appKitPresentation(isPresented: isPresented, onEnd: { isPresented = false }) { _, ended in
					log.presented.append(id)
					ended()
				}
				.onAppear { log.press[id] = { isPresented = true } }
				.onDisappear { log.press[id] = nil }
		}
	}

	@Test("a row scrolled into view presents")
	func presentsAfterScrolling() async throws {
		let log = Log()
		let window = NSWindow(
			contentRect: NSRect(x: 0, y: 0, width: 200, height: 400), styleMask: [], backing: .buffered, defer: false
		)
		window.isReleasedWhenClosed = false
		window.contentView = NSHostingView(rootView: List(0 ..< 60, id: \.self) { Row(id: $0, log: log) })
		// SwiftUI updates only a window that is on screen; this one is outside every screen.
		window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
		window.orderFrontRegardless()
		defer { window.close() }
		try await Task.sleep(for: .milliseconds(300))

		let scrollView = try #require(window.contentView.flatMap(Self.scrollView(in:)))
		for offset in stride(from: 0, through: 1500, by: 100) {
			scrollView.contentView.scroll(to: NSPoint(x: 0, y: offset))
			scrollView.reflectScrolledClipView(scrollView.contentView)
			try await Task.sleep(for: .milliseconds(30))
		}
		try await Task.sleep(for: .milliseconds(200))

		let rows = log.press.keys.sorted()
		#expect(try #require(rows.first) > 10)
		for row in rows {
			log.press[row]?()
			try await Task.sleep(for: .milliseconds(50))
		}

		#expect(log.presented == rows)
	}

	private static func scrollView(in view: NSView) -> NSScrollView? {
		view as? NSScrollView ?? view.subviews.lazy.compactMap(scrollView(in:)).first
	}
}
