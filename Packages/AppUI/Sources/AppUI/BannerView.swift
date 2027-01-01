import SwiftUI

/// A reusable colored banner with an icon, title, optional subtitle, an optional action button with an optional
/// destructive one beside it, and an optional dismiss button.
public struct BannerView: View {
	public let icon: String
	public let title: String
	public var subtitle: String?
	public var color: Color = .statusWarning
	public var actionLabel: String?
	public var actionSystemImage: String?
	public var actionHelp: String?
	public var destructiveActionLabel: String?
	public var destructiveActionSystemImage: String?
	public var destructiveActionHelp: String?
	/// An action is running: a spinner takes the place of the action buttons.
	public var isLoading = false
	public var onAction: (() -> Void)?
	public var onDestructiveAction: (() -> Void)?
	public var onDismiss: (() -> Void)?

	public init(
		icon: String,
		title: String,
		subtitle: String? = nil,
		color: Color = .statusWarning,
		actionLabel: String? = nil,
		actionSystemImage: String? = nil,
		actionHelp: String? = nil,
		destructiveActionLabel: String? = nil,
		destructiveActionSystemImage: String? = nil,
		destructiveActionHelp: String? = nil,
		isLoading: Bool = false,
		onAction: (() -> Void)? = nil,
		onDestructiveAction: (() -> Void)? = nil,
		onDismiss: (() -> Void)? = nil
	) {
		self.icon = icon
		self.title = title
		self.subtitle = subtitle
		self.color = color
		self.actionLabel = actionLabel
		self.actionSystemImage = actionSystemImage
		self.actionHelp = actionHelp
		self.destructiveActionLabel = destructiveActionLabel
		self.destructiveActionSystemImage = destructiveActionSystemImage
		self.destructiveActionHelp = destructiveActionHelp
		self.isLoading = isLoading
		self.onAction = onAction
		self.onDestructiveAction = onDestructiveAction
		self.onDismiss = onDismiss
	}

	public var body: some View {
		HStack(spacing: 8) {
			Image(systemName: icon)
				.foregroundStyle(color)

			VStack(alignment: .leading, spacing: 2) {
				Text(title)
					.scaledFont(.headline)
					.foregroundStyle(color)

				if let subtitle {
					Text(subtitle)
						.scaledFont(.caption)
						.foregroundStyle(.secondary)
				}
			}

			Spacer()

			if onAction != nil || onDestructiveAction != nil {
				HStack(spacing: 8) {
					if let destructiveActionLabel, let onDestructiveAction {
						actionButton(
							destructiveActionLabel,
							systemImage: destructiveActionSystemImage,
							help: destructiveActionHelp,
							role: .destructive,
							tint: .statusError,
							action: onDestructiveAction
						)
					}
					if let actionLabel, let onAction {
						actionButton(
							actionLabel,
							systemImage: actionSystemImage,
							help: actionHelp,
							tint: color,
							action: onAction
						)
					}
				}
				.opacity(isLoading ? 0 : 1)
				.overlay {
					if isLoading {
						ProgressView()
							.scaleEffect(0.5)
					}
				}
				.disabled(isLoading)
			}

			if let onDismiss {
				Button(action: onDismiss) {
					Image(systemName: "xmark")
						.foregroundStyle(.secondary)
				}
				.buttonStyle(.plain)
				.help("Dismiss")
			}
		}
		.padding(.horizontal)
		.padding(.vertical, 10)
		.background(color.softFill)
	}

	private func actionButton(
		_ label: String,
		systemImage: String?,
		help: String?,
		role: ButtonRole? = nil,
		tint: Color,
		action: @escaping () -> Void
	) -> some View {
		Button(role: role, action: action) {
			if let systemImage {
				Label(label, systemImage: systemImage)
			}
			else {
				Text(label)
			}
		}
		.buttonStyle(.scaledBordered)
		.tint(tint)
		.help(help ?? "")
	}
}

#Preview {
	VStack(spacing: 0) {
		BannerView(
			icon: "arrow.triangle.merge",
			title: "Merge in Progress",
			actionLabel: "Finish Merge",
			actionSystemImage: "checkmark.circle",
			actionHelp: "Complete merge with git commit --no-edit",
			destructiveActionLabel: "Abort Merge",
			destructiveActionSystemImage: "xmark.circle",
			onAction: {},
			onDestructiveAction: {}
		)

		BannerView(
			icon: "exclamationmark.triangle.fill",
			title: "Automation permission required",
			subtitle: "Some features may not work correctly.",
			actionLabel: "Open System Settings",
			onAction: {},
			onDismiss: {}
		)
	}
	.frame(width: 600)
}
