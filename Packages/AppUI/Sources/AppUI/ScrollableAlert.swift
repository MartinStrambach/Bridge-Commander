import SwiftUI

// MARK: - ScrollableAlert

/// What `View.scrollableAlert` shows: for a message that can be long, like a command's output. A
/// native alert has no scroll view and grows past the screen.
public struct ScrollableAlert: Hashable, Identifiable, Sendable {
	public let title: String
	public let message: String
	public let isError: Bool
	/// Title of an extra button beside OK, offering a way out of what the alert reports. With
	/// none there is only OK.
	public let actionTitle: String?

	public var id: Self {
		self
	}

	public init(title: String, message: String, isError: Bool, actionTitle: String? = nil) {
		self.title = title
		self.message = message
		self.isError = isError
		self.actionTitle = actionTitle
	}
}

public extension View {
	/// Shows `alert` in a sheet while there is one.
	///
	/// - Parameters:
	///   - onDismiss: The sheet was closed; the caller clears its alert.
	///   - onAction: The alert's extra button was pressed. The sheet stays until the caller
	///     clears its alert.
	func scrollableAlert(
		_ alert: ScrollableAlert?,
		onDismiss: @escaping @MainActor () -> Void,
		onAction: @escaping @MainActor () -> Void = {}
	) -> some View {
		sheet(
			item: Binding(
				get: { alert },
				set: { newValue in
					if newValue == nil, alert != nil {
						onDismiss()
					}
				}
			)
		) { alert in
			ScrollableAlertView(alert: alert, onAction: onAction)
		}
	}
}

// MARK: - ScrollableAlertView

struct ScrollableAlertView: View {
	let alert: ScrollableAlert
	var onAction: @MainActor () -> Void = {}

	@Environment(\.dismiss)
	private var dismiss

	var body: some View {
		VStack(alignment: .leading, spacing: 16) {
			HStack(alignment: .center, spacing: 12) {
				Image(systemName: alert.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
					.foregroundStyle(alert.isError ? Color.statusError : .statusSuccess)
					.scaledFont(size: 32)
				Text(alert.title)
					.scaledFont(.headline)
			}

			ScrollView {
				Text(alert.message)
					.scaledFont(.body, design: alert.isError ? .monospaced : .default)
					.textSelection(.enabled)
					.frame(maxWidth: .infinity, alignment: .leading)
					.padding(8)
					.lineLimit(nil)
			}
			.frame(height: 200)
			.background(Color(NSColor.textBackgroundColor))
			.clipShape(RoundedRectangle(cornerRadius: CornerRadius.control))
			.overlay(
				RoundedRectangle(cornerRadius: CornerRadius.control)
					.stroke(Color(NSColor.separatorColor), lineWidth: 1)
			)

			HStack {
				Spacer()
				if let actionTitle = alert.actionTitle {
					Button(actionTitle) {
						onAction()
					}
					.buttonStyle(.scaledAutomatic)
				}
				Button("OK") {
					dismiss()
				}
				.buttonStyle(.scaledAutomatic)
				.keyboardShortcut(.defaultAction)
			}
		}
		.padding(24)
		.frame(width: 440)
	}
}

#Preview("Error") {
	ScrollableAlertView(
		alert: ScrollableAlert(
			title: "Pull Failed",
			message: """
			error: Your local changes to the following files would be overwritten by merge:
			\tsome/very/long/path/to/a/file.swift
			\tanother/path/to/file.swift
			Please commit your changes or stash them before you merge.
			Aborting
			""",
			isError: true
		)
	)
}

#Preview("Error with action") {
	ScrollableAlertView(
		alert: ScrollableAlert(
			title: "Push Failed",
			message: """
			Failed to push: To github.com:owner/repo.git
			 ! [rejected]        feature -> feature (non-fast-forward)
			error: failed to push some refs to 'github.com:owner/repo.git'
			""",
			isError: true,
			actionTitle: "Force Push"
		)
	)
}

#Preview("Success") {
	ScrollableAlertView(
		alert: ScrollableAlert(
			title: "Pull Successful",
			message: "Successfully pulled 3 commits from remote branch.",
			isError: false
		)
	)
}
