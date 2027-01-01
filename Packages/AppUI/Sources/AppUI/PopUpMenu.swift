import AppKit
import SwiftUI

// MARK: - Entries

/// One entry of a `PopUpMenuButton`'s menu. Written in a `@PopUpMenuBuilder` block, where a
/// `PopUpMenuAction` stands for itself.
public enum PopUpMenuEntry {
	case action(PopUpMenuAction)
	/// A titled group of entries (a section header in the menu).
	case section(String, [PopUpMenuEntry])
	case submenu(title: String, systemImage: String?, [PopUpMenuEntry])
	/// An item opening the system share picker (Messages, Mail, AirDrop…) for `text` under the
	/// menu's button once the menu closes.
	case share(title: String, text: String)
	case divider

	public static func section(_ title: String, @PopUpMenuBuilder entries: () -> [PopUpMenuEntry]) -> Self {
		.section(title, entries())
	}

	public static func submenu(
		_ title: String,
		systemImage: String? = nil,
		@PopUpMenuBuilder entries: () -> [PopUpMenuEntry]
	) -> Self {
		.submenu(title: title, systemImage: systemImage, entries())
	}
}

/// A menu item that runs `action` when chosen — the menu's `Button`.
public struct PopUpMenuAction {
	public let title: String
	/// A second, smaller line under the title.
	public let subtitle: String?
	public let systemImage: String?
	public let isDestructive: Bool
	public let isEnabled: Bool
	/// Marks the item with a checkmark, for one that switches something on and off.
	public let isOn: Bool
	/// The item's tooltip.
	public let help: String?
	public let action: @MainActor () -> Void

	public init(
		_ title: String,
		subtitle: String? = nil,
		systemImage: String? = nil,
		isDestructive: Bool = false,
		isEnabled: Bool = true,
		isOn: Bool = false,
		help: String? = nil,
		action: @escaping @MainActor () -> Void
	) {
		self.title = title
		self.subtitle = subtitle
		self.systemImage = systemImage
		self.isDestructive = isDestructive
		self.isEnabled = isEnabled
		self.isOn = isOn
		self.help = help
		self.action = action
	}
}

/// Builds `[PopUpMenuEntry]` with `if`, `if`/`else` and `for`, like a `@ViewBuilder` menu.
@resultBuilder
public enum PopUpMenuBuilder {
	public static func buildExpression(_ entry: PopUpMenuEntry) -> [PopUpMenuEntry] {
		[entry]
	}

	public static func buildExpression(_ action: PopUpMenuAction) -> [PopUpMenuEntry] {
		[.action(action)]
	}

	public static func buildExpression(_ entries: [PopUpMenuEntry]) -> [PopUpMenuEntry] {
		entries
	}

	public static func buildBlock(_ parts: [PopUpMenuEntry]...) -> [PopUpMenuEntry] {
		parts.flatMap(\.self)
	}

	public static func buildOptional(_ entries: [PopUpMenuEntry]?) -> [PopUpMenuEntry] {
		entries ?? []
	}

	public static func buildEither(first entries: [PopUpMenuEntry]) -> [PopUpMenuEntry] {
		entries
	}

	public static func buildEither(second entries: [PopUpMenuEntry]) -> [PopUpMenuEntry] {
		entries
	}

	public static func buildArray(_ parts: [[PopUpMenuEntry]]) -> [PopUpMenuEntry] {
		parts.flatMap(\.self)
	}
}

// MARK: - Button

/// A button opening an `NSMenu` built from `entries` when pressed — by default a menu's title
/// with a chevron.
///
/// Stands in for a SwiftUI `Menu` in the repository rows. A `Menu` is an `NSPopUpButton` built,
/// with all of its items, along with the view; the list rebuilds a row each time it scrolls into
/// view, and the menus were a fifth of the scrolling cost (see RepositoryFeature's README). This
/// one is a plain button until it is pressed, and `entries` is called only then, so the menu
/// always reflects the current state.
public struct PopUpMenuButton<Label: View>: View {
	private let label: Label
	private let entries: @MainActor () -> [PopUpMenuEntry]

	@State
	private var isMenuOpen = false
	@State
	private var isHovered = false

	public init(
		@PopUpMenuBuilder entries: @escaping @MainActor () -> [PopUpMenuEntry],
		@ViewBuilder label: () -> Label
	) {
		self.label = label()
		self.entries = entries
	}

	public var body: some View {
		Button {
			isMenuOpen = true
		} label: {
			label
				.popUpMenuLabelPadding()
				.background(
					isHovered || isMenuOpen ? Color.hoverFill : .clear,
					in: RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous)
				)
				.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.onHover { isHovered = $0 }
		.popUpMenu(isPresented: isMenuOpen, onEnd: { isMenuOpen = false }, entries: entries)
		.accessibilityHint("Shows a menu")
	}
}

/// An `ActionButton` opening an `NSMenu` built from `entries` when pressed: for a menu standing
/// among the icon buttons, which draws the same bezel, size and spinner as they do.
///
/// With an `activeCount`, how many of the menu's entries are switched on, the icon takes
/// `activeColor` and the count stands in the button's corner. The tooltip has to say which they
/// are: it is also what VoiceOver reads.
public struct ActionMenuButton: View {
	private let icon: ActionButton.ButtonIcon
	private let tooltip: String
	private let activeCount: Int
	private let activeColor: Color
	private let isProcessing: Bool
	private let entries: @MainActor () -> [PopUpMenuEntry]

	@State
	private var isMenuOpen = false

	public init(
		icon: ActionButton.ButtonIcon,
		tooltip: String,
		activeCount: Int = 0,
		activeColor: Color = .statusInfo,
		isProcessing: Bool = false,
		@PopUpMenuBuilder entries: @escaping @MainActor () -> [PopUpMenuEntry]
	) {
		self.icon = icon
		self.tooltip = tooltip
		self.activeCount = activeCount
		self.activeColor = activeColor
		self.isProcessing = isProcessing
		self.entries = entries
	}

	public var body: some View {
		ActionButton(
			icon: icon,
			tooltip: tooltip,
			color: activeCount > 0 ? activeColor : nil,
			isProcessing: isProcessing
		) {
			isMenuOpen = true
		}
		// Over the corner rather than beside the icon, so the button keeps its neighbours' size.
		.overlay(alignment: .topTrailing) {
			if activeCount > 0 {
				Text("\(activeCount)")
					// Fixed, like the button it sits on.
					.font(.system(size: 9, weight: .bold))
					.monospacedDigit()
					.foregroundStyle(.white)
					.frame(width: 14, height: 14)
					.background(activeColor, in: Circle())
					.offset(x: 4, y: -4)
					.allowsHitTesting(false)
					.accessibilityHidden(true)
			}
		}
		.popUpMenu(isPresented: isMenuOpen, onEnd: { isMenuOpen = false }, entries: entries)
		.accessibilityHint("Shows a menu")
	}
}

public extension PopUpMenuButton where Label == PopUpMenuTitle {
	init(_ title: String, @PopUpMenuBuilder entries: @escaping @MainActor () -> [PopUpMenuEntry]) {
		self.init(entries: entries) {
			PopUpMenuTitle(title: title)
		}
	}
}

/// A menu's title with a chevron, as a pull-down button draws it.
public struct PopUpMenuTitle: View {
	let title: String
	/// Draws a spinner where the chevron is, without changing the title's size.
	var isProcessing = false

	public var body: some View {
		HStack(spacing: 4) {
			Text(title)
				.scaledFont(size: 12)
			Image(systemName: "chevron.down")
				.scaledFont(size: 8, weight: .bold)
				.foregroundStyle(.secondary)
				.opacity(isProcessing ? 0 : 1)
				.overlay {
					if isProcessing {
						ProgressView()
							.controlSize(.mini)
					}
				}
		}
		// The label colour whatever surrounds it, as the pull-down's AppKit-drawn title had: a
		// `List` section header (the repository group's row) would make it secondary.
		.foregroundStyle(Color.primary)
	}
}

extension View {
	/// Drops a menu of `entries` from the view's bottom edge, as a pull-down's menu is. `popUp`
	/// runs the menu's tracking loop and returns once it closes, after the chosen item's action
	/// has run.
	func popUpMenu(
		isPresented: Bool,
		onEnd: @escaping @MainActor () -> Void,
		entries: @escaping @MainActor () -> [PopUpMenuEntry]
	) -> some View {
		appKitPresentation(isPresented: isPresented, onEnd: onEnd) { anchor, ended in
			var sharedText: String?
			NSMenu(entries: entries(), share: { sharedText = $0 })
				.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.isFlipped ? anchor.bounds.maxY + 4 : -4), in: anchor)
			// The button stays highlighted while the picker is open, as it is while the menu is.
			if let sharedText {
				SharePicker.show(sharedText, below: anchor, ended: ended)
			}
			else {
				ended()
			}
		}
	}

	/// The space `PopUpMenuButton` leaves around its label, shared with the progress view that
	/// stands in for it.
	func popUpMenuLabelPadding() -> some View {
		padding(.horizontal, 4)
			.padding(.vertical, 2)
	}
}

// MARK: - NSMenu

extension NSMenu {
	/// A menu holding `entries`; an entry's action runs when it is chosen, and a share entry's
	/// text goes to `share`.
	convenience init(entries: [PopUpMenuEntry], share: @escaping @MainActor (String) -> Void = { _ in }) {
		self.init()
		autoenablesItems = false
		addItems(for: entries, share: share)
	}

	private func addItems(for entries: [PopUpMenuEntry], share: @escaping @MainActor (String) -> Void) {
		for entry in entries {
			switch entry {
			case let .action(action):
				addItem(PopUpMenuItem(action))

			case let .section(title, entries):
				if !items.isEmpty {
					addItem(.separator())
				}
				addItem(.sectionHeader(title: title))
				addItems(for: entries, share: share)

			case let .submenu(title, systemImage, entries):
				let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
				item.setSymbol(systemImage)
				item.submenu = NSMenu(entries: entries, share: share)
				addItem(item)

			case let .share(title, text):
				// Not AppKit's Share submenu (`standardShareMenuItem`): the picker under the button
				// is what the row's own Share button shows.
				addItem(PopUpMenuItem(PopUpMenuAction(title, systemImage: "square.and.arrow.up") { share(text) }))

			case .divider:
				addItem(.separator())
			}
		}
	}
}

private extension NSMenuItem {
	/// Shows the SF Symbol `name` beside the title. macOS 27 hides menu item images unless asked
	/// to show them, as it does a `Label`'s icon in a SwiftUI `Menu` without `.titleAndIcon`.
	func setSymbol(_ name: String?) {
		image = name.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
		if #available(macOS 27.0, *), image != nil {
			preferredImageVisibility = .visible
		}
	}
}

/// A menu item that runs its entry's action.
private final class PopUpMenuItem: NSMenuItem {
	private let handler: @MainActor () -> Void

	init(_ entry: PopUpMenuAction) {
		handler = entry.action
		super.init(title: entry.title, action: #selector(run), keyEquivalent: "")
		target = self
		isEnabled = entry.isEnabled
		subtitle = entry.subtitle
		state = entry.isOn ? .on : .off
		toolTip = entry.help
		setSymbol(entry.systemImage)
		if entry.isDestructive, entry.isEnabled {
			attributedTitle = NSAttributedString(
				string: entry.title,
				attributes: [.foregroundColor: NSColor.systemRed, .font: NSFont.menuFont(ofSize: 0)]
			)
		}
	}

	@available(*, unavailable)
	required init(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	/// AppKit sends menu actions on the main thread.
	@objc
	@MainActor
	private func run() {
		handler()
	}
}
