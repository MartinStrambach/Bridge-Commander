import SwiftUI

public struct HunkActionButton: View {
	public let title: String
	public let action: () -> Void

	public init(title: String, action: @escaping () -> Void) {
		self.title = title
		self.action = action
	}

	public var body: some View {
		Button(action: action) {
			Text(title)
				.scaledFont(.caption)
				.padding(.horizontal, 10)
				.padding(.vertical, 4)
				.background(Color(nsColor: .controlBackgroundColor))
				.foregroundStyle(.primary)
				.cornerRadius(CornerRadius.small)
				.overlay(
					RoundedRectangle(cornerRadius: CornerRadius.small)
						.stroke(Color(nsColor: .separatorColor), lineWidth: 0.5)
				)
		}
		.buttonStyle(.plain)
	}
}
