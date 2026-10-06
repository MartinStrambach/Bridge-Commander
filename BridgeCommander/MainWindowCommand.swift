import AppKit
import SwiftUI

/// The main window while it is open. Every main window would show the same store and terminal
/// panes, and a pane can only be in one window, so there must never be two (see README).
@MainActor
final class MainWindowTracker {
	static let shared = MainWindowTracker()

	/// A closed window can stay alive for a while after it closes, so one still referenced here
	/// counts only while it is on screen or in the Dock. Hiding the app takes its windows off
	/// screen without closing them, so then it counts unless it had closed before.
	private var window: NSWindow? {
		guard
			let recordedWindow,
			recordedWindow.isVisible || recordedWindow.isMiniaturized || (NSApp.isHidden && !hasClosed)
		else {
			return nil
		}

		return recordedWindow
	}

	private weak var recordedWindow: NSWindow?
	private var hasClosed = false
	private var closeObserver: NSObjectProtocol?

	/// Brings the main window forward, or opens it when it is closed — as a Dock click does.
	func showWindow(_ openWindow: OpenWindowAction) {
		guard let window else {
			openWindow(id: "main")
			return
		}

		if NSApp.isHidden {
			NSApp.unhide(nil)
		}
		if window.isMiniaturized {
			window.deminiaturize(nil)
		}
		window.makeKeyAndOrderFront(nil)
		NSApp.activate()
	}

	fileprivate func record(_ window: NSWindow) {
		recordedWindow = window
		hasClosed = false
		if let closeObserver {
			NotificationCenter.default.removeObserver(closeObserver)
		}
		closeObserver = NotificationCenter.default.addObserver(
			forName: NSWindow.willCloseNotification,
			object: window,
			queue: .main
		) { [weak self] _ in
			MainActor.assumeIsolated {
				self?.hasClosed = true
			}
		}
	}
}

extension View {
	/// Marks the window holding this view as the app's main window.
	func tracksMainWindow() -> some View {
		background(MainWindowReader())
	}
}

/// File ▸ New Window (⌘N): opens the main window when it is closed — as a Dock click does —
/// and otherwise brings the open one forward instead of a second. Replaces the WindowGroup's
/// own item rather than removing it: with nothing of SwiftUI's own left in it, SwiftUI drops the
/// whole File menu, Close (⌘W) included.
struct NewMainWindowCommand: View {
	@Environment(\.openWindow)
	private var openWindow

	var body: some View {
		Button("New Window") {
			MainWindowTracker.shared.showWindow(openWindow)
		}
		.keyboardShortcut("n")
	}
}

private struct MainWindowReader: NSViewRepresentable {
	func makeNSView(context: Context) -> NSView {
		WindowReportingView(frame: .zero)
	}

	func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class WindowReportingView: NSView {
	override func viewDidMoveToWindow() {
		super.viewDidMoveToWindow()
		if let window {
			MainWindowTracker.shared.record(window)
		}
	}
}
