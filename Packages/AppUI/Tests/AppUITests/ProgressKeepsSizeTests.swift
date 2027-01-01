import AppKit
import SwiftUI
import Testing
@testable import AppUI

/// The terminal toolbar jumped whenever one of its buttons started working and changed size.
@MainActor
@Suite("Progress keeps the button's size")
struct ProgressKeepsSizeTests {

	private func size(_ view: some View) -> CGSize {
		NSHostingView(rootView: view.fixedSize()).fittingSize
	}

	@Test("an action button is as large with its spinner as with its icon")
	func actionButton() {
		let idle = size(ActionButton(icon: .systemImage("hammer"), tooltip: "", action: {}))
		let processing = size(ActionButton(icon: .systemImage("hammer"), tooltip: "", isProcessing: true, action: {}))

		#expect(idle.width > 0)
		#expect(processing == idle)
	}

	@Test("a menu among the action buttons is as large as they are")
	func actionMenuButton() {
		let button = size(ActionButton(icon: .systemImage("hammer"), tooltip: "", action: {}))

		#expect(size(ActionMenuButton(icon: .systemImage("hammer"), tooltip: "") {}) == button)
		#expect(size(ActionMenuButton(icon: .systemImage("hammer"), tooltip: "", isProcessing: true) {}) == button)
		#expect(size(ActionMenuButton(icon: .systemImage("hammer"), tooltip: "", activeCount: 3) {}) == button)
	}

	@Test("a menu's progress is as large as the menu, at every text scale", arguments: [1, 1.5])
	func menu(scale: Double) {
		let menu = size(PopUpMenuButton("Tuist") {}.uiFontScale(scale))
		let progress = size(
			GitOperationProgressView(
				menuTitle: "Tuist",
				text: "Installing, Caching & Generating...",
				color: .purple,
				helpText: ""
			)
			.environment(\.progressKeepsMenuSize, true)
			.uiFontScale(scale)
		)

		#expect(menu.width > 0)
		#expect(progress == menu)
	}
}
