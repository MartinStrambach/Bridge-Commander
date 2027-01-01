import AppSettings
import AppUI
import Sharing
import SwiftUI

private struct AppUIFontSize: ViewModifier {
	@Shared(.uiFontSize)
	private var uiFontSize = UIFontSize.default

	func body(content: Content) -> some View {
		content.uiFontScale(UIFontSize.scale(for: uiFontSize))
	}
}

public extension View {
	/// Draws the app's text at the size picked in Settings. Applied at the root of each scene.
	func appUIFontSize() -> some View {
		modifier(AppUIFontSize())
	}
}
