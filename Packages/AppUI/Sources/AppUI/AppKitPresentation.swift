import AppKit
import SwiftUI

public extension View {
	/// Shows something AppKit draws relative to this view — a menu, a share picker — while
	/// `isPresented` is true. `onEnd` runs once it is gone and sets the caller's state back to false.
	///
	/// `isPresented` is a plain value, not a binding, so that the caller's `body` reads its state. In
	/// a `List` row that was scrolled into view, a `@State` only handed on as a binding updates nothing
	/// when it is set: the button took its clicks and never presented.
	///
	/// An anchor `NSView` sits behind this view only meanwhile, so a view that offers such a thing
	/// costs nothing extra until it is used: the repository list builds a row each time it scrolls
	/// into view. `present` gets the anchor (whose bounds are this view's frame) and a closure to
	/// call when the presentation has ended. It runs after the SwiftUI update that added the
	/// anchor, so it may run a tracking loop (`NSMenu.popUp`).
	func appKitPresentation(
		isPresented: Bool,
		onEnd: @escaping @MainActor () -> Void,
		present: @escaping @MainActor (NSView, _ ended: @escaping @MainActor () -> Void) -> Void
	) -> some View {
		modifier(AppKitPresentation(isPresented: isPresented, onEnd: onEnd, present: present))
	}
}

private struct AppKitPresentation: ViewModifier {
	let isPresented: Bool
	let onEnd: @MainActor () -> Void
	let present: @MainActor (NSView, _ ended: @escaping @MainActor () -> Void) -> Void

	/// Gives each presentation an anchor of its own. Asked for again before SwiftUI has removed the
	/// last anchor (in the same update, or while an animation around the view fades it out), it
	/// would keep that one, which has presented already: nothing would show, and `isPresented`
	/// would stay true for good.
	@State
	private var presentation = 0

	func body(content: Content) -> some View {
		content.background {
			if isPresented {
				AppKitPresentationAnchor(present: present) {
					onEnd()
					presentation += 1
				}
				.id(presentation)
			}
		}
	}
}

/// Presents once, when it is made: it is added when the presentation starts and removed when
/// it ends.
private struct AppKitPresentationAnchor: NSViewRepresentable {
	let present: @MainActor (NSView, _ ended: @escaping @MainActor () -> Void) -> Void
	let onEnd: @MainActor () -> Void

	func makeNSView(context: Context) -> NSView {
		let view = NSView()
		// After the SwiftUI update that added the view, once it has a frame.
		Task { @MainActor [weak view, present, onEnd] in
			guard let view, view.window != nil else {
				onEnd()
				return
			}

			present(view, onEnd)
		}
		return view
	}

	func updateNSView(_ view: NSView, context: Context) {}
}
