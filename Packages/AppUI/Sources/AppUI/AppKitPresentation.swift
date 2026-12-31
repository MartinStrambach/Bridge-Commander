import AppKit
import SwiftUI

public extension View {
	/// Shows something AppKit draws relative to this view — a menu, a share picker — while
	/// `isPresented` is true, and sets it back to false once it is gone.
	///
	/// An anchor `NSView` sits behind this view only meanwhile, so a view that offers such a thing
	/// costs nothing extra until it is used: the repository list builds a row each time it scrolls
	/// into view. `present` gets the anchor (whose bounds are this view's frame) and a closure to
	/// call when the presentation has ended. It runs after the SwiftUI update that added the
	/// anchor, so it may run a tracking loop (`NSMenu.popUp`).
	func appKitPresentation(
		isPresented: Binding<Bool>,
		present: @escaping @MainActor (NSView, _ ended: @escaping @MainActor () -> Void) -> Void
	) -> some View {
		modifier(AppKitPresentation(isPresented: isPresented, present: present))
	}
}

private struct AppKitPresentation: ViewModifier {
	@Binding
	var isPresented: Bool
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
					isPresented = false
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
