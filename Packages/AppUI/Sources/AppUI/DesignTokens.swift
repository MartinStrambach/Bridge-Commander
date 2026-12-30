import SwiftUI

/// The corner radii the app draws with, smallest to largest. One nested in another is a step
/// smaller, so the two curves stay parallel.
public enum CornerRadius {
	/// Labels and thumbnails set into a line of content: a ticket id, an image preview.
	public static let small: CGFloat = 4
	/// Things to click or select, and text boxes: buttons, tabs, sidebar rows.
	public static let control: CGFloat = 6
	/// A group of controls or a block of content: search fields, lists, settings sections.
	public static let panel: CGFloat = 8
	/// A surface other content sits on: repository rows, dialog sections, floating banners.
	public static let card: CGFloat = 10
}

/// What a colour says about the thing it is on, so one hue means the same everywhere. A colour
/// that identifies something rather than judging it stays a literal: a tool's own colour, a
/// worktree's blue icon, a branch in the graph, a state in the colour its web page gives it.
public extension Color {
	/// Finished, passed, ready.
	static let statusSuccess = Color.green
	/// Wants the user's attention, but nothing is lost: a merge to finish, no remote.
	static let statusWarning = Color.orange
	/// Failed, or about to destroy something. Never a routine state.
	static let statusError = Color.red
	/// Neutral news: work under way, commits to push or pull.
	static let statusInfo = Color.blue
}

/// The strengths a colour is laid down at.
public extension Color {
	/// Behind a wide area, such as a banner, in the area's own colour.
	var softFill: Color { opacity(0.1) }
	/// Behind something small, such as a chip, in the colour of its text.
	var badgeFill: Color { opacity(0.15) }

	/// Behind the selected one of several.
	static let selectionFill = Color.accentColor.opacity(0.15)
	/// Behind a borderless control under the pointer.
	static let hoverFill = Color.primary.opacity(0.08)
	/// Behind a text field or section set into the window.
	static let insetFill = Color.primary.opacity(0.04)
	/// The outline of a card, section or field.
	static let hairline = Color.primary.opacity(0.1)
}
