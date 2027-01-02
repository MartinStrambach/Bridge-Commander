import AppKit
import AppUI
import Combine
import SwiftUI

/// "2 waiting": how many terminal tabs want the user, and the way to the next of them. Nothing
/// while there are none.
struct WaitingTerminalsButton: View {
	let count: Int
	let action: () -> Void

	var body: some View {
		if count > 0 {
			Button(action: action) {
				Label("\(count) waiting", systemImage: "bell.fill")
					.labelStyle(.titleAndIcon)
					.monospacedDigit()
			}
			.buttonStyle(.scaledBordered)
			.controlSize(.small)
			.tint(.statusWarning)
			.fixedSize()
			.help("Go to the next terminal waiting for you (⇧⌘U)")
			.accessibilityLabel(count == 1 ? "1 terminal waiting" : "\(count) terminals waiting")
			.accessibilityHint("Goes to the next one")
		}
	}
}

/// ⇧⌘U. Always registered, with the terminal panel open or closed, and `perform` decides at press
/// time: on macOS 27 a shortcut that is inserted conditionally can stop being delivered.
struct NextWaitingTerminalShortcut: View {
	/// Goes to the next waiting terminal; false when there is none, which beeps.
	let perform: () -> Bool

	var body: some View {
		Button("") {
			// Under a sheet the terminal would change unseen. Asked of the window, since the sheets
			// of the rows and the panel each have a state of their own.
			guard NSApp.keyWindow?.isSheet != true else {
				return
			}

			if !perform() {
				NSSound.beep()
			}
		}
		.keyboardShortcut("u", modifiers: [.command, .shift])
		.hidden()
	}
}

extension View {
	/// Reports whether the app is frontmost with this view's window out of the Dock, now and
	/// whenever that may have changed. Now as well, because a window opened in an app that is
	/// already active hears of no change.
	func onAppActivityChange(_ report: @escaping (_ isActive: Bool) -> Void) -> some View {
		modifier(AppActivityModifier(report: report))
	}
}

private struct AppActivityModifier: ViewModifier {
	let report: (_ isActive: Bool) -> Void

	@State private var host = HostWindow()

	private static let changes = Publishers.MergeMany([
		NSApplication.didBecomeActiveNotification,
		NSApplication.didResignActiveNotification,
		NSWindow.didMiniaturizeNotification,
		NSWindow.didDeminiaturizeNotification,
	].map { NotificationCenter.default.publisher(for: $0) })

	func body(content: Content) -> some View {
		content
			.background(HostWindowReader(host: host))
			.onAppear { reportActivity() }
			// Any window's notification will do, as the answer is read from this view's own.
			.onReceive(Self.changes) { _ in reportActivity() }
	}

	private func reportActivity() {
		report(NSApp.isActive && host.window?.isMiniaturized != true)
	}
}

/// The window a view is in, filled in by `HostWindowReader`.
@MainActor
private final class HostWindow {
	weak var window: NSWindow?
}

private struct HostWindowReader: NSViewRepresentable {
	let host: HostWindow

	func makeNSView(context: Context) -> HostWindowView {
		HostWindowView(host: host)
	}

	func updateNSView(_ nsView: HostWindowView, context: Context) {}
}

private final class HostWindowView: NSView {
	private let host: HostWindow

	init(host: HostWindow) {
		self.host = host
		super.init(frame: .zero)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		nil
	}

	override func viewDidMoveToWindow() {
		super.viewDidMoveToWindow()
		host.window = window
	}
}
