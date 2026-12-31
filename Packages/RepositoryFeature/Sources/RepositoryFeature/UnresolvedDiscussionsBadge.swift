import AppUI
import GitHosting
import SwiftUI
import ToolsIntegration

/// Shows the number of unresolved review discussions on the branch's MR/PR and
/// opens it in the browser when clicked.
///
/// Shared by `RepositoryRowView` and the terminal header (`TerminalPanelView`)
/// so both present the count identically. Callers hide it when the count is zero.
struct UnresolvedDiscussionsBadge: View {
	let count: Int
	let url: URL
	let provider: PullRequestProvider?

	var body: some View {
		Button {
			openInBrowser(url)
		} label: {
			HStack(spacing: 4) {
				Image(systemName: "bubble.left.and.bubble.right.fill")
					.scaledFont(.caption2)
				Text("\(count)")
					.scaledFont(.caption)
					.lineLimit(1)
			}
			.foregroundColor(.statusWarning)
			.padding(.horizontal, 6)
			.padding(.vertical, 2)
			// Stretch the pill to whatever width the enclosing VStack settles on,
			// so the badge always matches the PR button's width above it.
			.frame(maxWidth: .infinity)
			.background(Color.statusWarning.badgeFill, in: RoundedRectangle(cornerRadius: CornerRadius.small))
			.contentShape(RoundedRectangle(cornerRadius: CornerRadius.small))
		}
		.buttonStyle(.plain)
		.help(tooltip)
	}

	private var tooltip: String {
		let noun = provider == .gitlab ? "merge request" : "pull request"
		let discussions = count == 1 ? "1 unresolved discussion" : "\(count) unresolved discussions"
		return "\(discussions) — open \(noun)"
	}
}

#Preview {
	HStack(spacing: 8) {
		UnresolvedDiscussionsBadge(
			count: 1,
			url: URL(string: "https://gitlab.com")!,
			provider: .gitlab
		)
		UnresolvedDiscussionsBadge(
			count: 12,
			url: URL(string: "https://github.com")!,
			provider: .github
		)
	}
	.padding()
}
