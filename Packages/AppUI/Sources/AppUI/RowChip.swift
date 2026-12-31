import SwiftUI

/// A small tinted capsule — an SF Symbol and a short text — for the counts and flags on a row
/// (changes, worktrees, merge, no remote).
public struct RowChip: View {
	let systemImage: String
	let text: String
	let color: Color
	var help: String?

	public init(systemImage: String, text: String, color: Color, help: String? = nil) {
		self.systemImage = systemImage
		self.text = text
		self.color = color
		self.help = help
	}

	public var body: some View {
		// No tooltip modifier at all without help text: most chips have none.
		if let help {
			chip.help(help)
		}
		else {
			chip
		}
	}

	private var chip: some View {
		HStack(spacing: 3) {
			Image(systemName: systemImage)
				.scaledFont(.caption2)
				.fontWeight(.semibold)
			Text(text)
				.scaledFont(.caption)
				.fontWeight(.medium)
				.monospacedDigit()
				.lineLimit(1)
		}
		.foregroundStyle(color)
		.padding(.horizontal, 6)
		.padding(.vertical, 2)
		.background(color.badgeFill, in: Capsule())
		.fixedSize()
	}
}
