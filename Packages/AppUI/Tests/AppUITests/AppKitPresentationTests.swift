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
		@Bindable
		var model: Model

		var body: some View {
			Color.clear
				.frame(width: 20, height: 20)
				.appKitPresentation(isPresented: $model.isPresented) { _, ended in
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
