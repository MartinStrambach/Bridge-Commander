import SwiftUI

public extension EnvironmentValues {
	/// Whether a `GitOperationProgressView` takes exactly the space of the menu it stands in for.
	/// On in the terminal toolbar, where a wider pill moved every button beside it.
	@Entry
	var progressKeepsMenuSize = false
}

/// Stands in for a `PopUpMenuButton` while one of its operations runs: a pill naming the
/// operation, or with `progressKeepsMenuSize` the menu's own title with a spinner for a chevron,
/// the operation then being named by the tooltip.
public struct GitOperationProgressView: View {
	public let menuTitle: String
	public let text: String
	public let color: Color
	public let helpText: String

	@Environment(\.progressKeepsMenuSize)
	private var keepsMenuSize

	/// - Parameter menuTitle: the title of the `PopUpMenuButton` this replaces.
	public init(menuTitle: String, text: String, color: Color, helpText: String) {
		self.menuTitle = menuTitle
		self.text = text
		self.color = color
		self.helpText = helpText
	}

	public var body: some View {
		Group {
			if keepsMenuSize {
				PopUpMenuTitle(title: menuTitle, isProcessing: true)
					.popUpMenuLabelPadding()
					.accessibilityElement(children: .ignore)
					.accessibilityLabel(text)
			}
			else {
				HStack(spacing: 6) {
					ProgressView()
						.controlSize(.small)
						.scaleEffect(0.8)
					Text(text)
						.scaledFont(.caption)
						.foregroundColor(.secondary)
				}
				.padding(.horizontal, 8)
				.padding(.vertical, 4)
			}
		}
		.background(color.softFill)
		.cornerRadius(CornerRadius.control)
		.help(helpText)
	}
}

#Preview {
	VStack(spacing: 16) {
		GitOperationProgressView(
			menuTitle: "Git Actions",
			text: "Pulling...",
			color: .blue,
			helpText: "Pulling changes from remote..."
		)

		GitOperationProgressView(
			menuTitle: "Git Actions",
			text: "Merging...",
			color: .orange,
			helpText: "Merging branches..."
		)
		.environment(\.progressKeepsMenuSize, true)
	}
	.padding()
}
