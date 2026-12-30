import SwiftUI

/// Reusable action button component for repository row actions
public struct ActionButton: View {
	public enum ButtonIcon {
		case systemImage(String)
		case customImage(String)
	}

	private let icon: ButtonIcon
	private let tooltip: String
	private let color: Color?
	private let isProcessing: Bool
	private let action: () -> Void

	public var body: some View {
		Button(action: action) {
			Group {
				if isProcessing {
					ProgressView()
						.controlSize(.small)
				}
				else {
					Group {
						switch icon {
						case let .systemImage(name):
							Image(systemName: name)
								.resizable()

						case let .customImage(name):
							Image(name)
								.resizable()
								.renderingMode(.template)
						}
					}
					.scaledToFit()
					.padding(4)
				}
			}
			// Around the spinner too, so the button keeps its size while it works.
			.frame(width: 25, height: 25)
		}
		.disabled(isProcessing)
//		.fixedSize()
		.foregroundColor(color ?? .secondary)
		.help(tooltip)
		// A spinner has no name of its own for VoiceOver to read.
		.accessibilityLabel(tooltip)
	}

	public init(
		icon: ButtonIcon,
		tooltip: String,
		color: Color? = nil,
		isProcessing: Bool = false,
		action: @escaping () -> Void
	) {
		self.icon = icon
		self.tooltip = tooltip
		self.color = color
		self.isProcessing = isProcessing
		self.action = action
	}
}

#Preview {
	HStack(spacing: 8) {
		ActionButton(
			icon: .systemImage("doc.on.doc"),
			tooltip: "Copy",
			action: {}
		)
		ActionButton(
			icon: .systemImage("folder"),
			tooltip: "Open in Finder",
			action: {}
		)
		ActionButton(
			icon: .customImage("gitlab"),
			tooltip: "Open GitLab",
			action: {}
		)
		ActionButton(
			icon: .systemImage("hammer"),
			tooltip: "Opening Xcode...",
			isProcessing: true,
			action: {}
		)
	}
	.padding()
}
