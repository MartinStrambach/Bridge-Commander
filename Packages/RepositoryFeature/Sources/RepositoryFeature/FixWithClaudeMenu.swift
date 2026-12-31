import AppUI
import SwiftUI

/// Asks Claude Code to fix what keeps the branch's PR/MR from merging, in a new terminal tab.
///
/// A menu even for a single problem: choosing starts Claude working at once, so what it is asked
/// is named before the click that sends it. Shared by `RepositoryRowView` and the terminal header
/// (`TerminalPanelView`); callers hide it while there are no problems.
struct FixWithClaudeMenu: View {
	static let systemImage = "wand.and.sparkles"

	let problems: [PullRequestProblem]
	let onFix: @MainActor ([PullRequestProblem.Kind]) -> Void

	var body: some View {
		PopUpMenuButton {
			Self.entries(problems: problems, onFix: onFix)
		} label: {
			Image(systemName: Self.systemImage)
				.scaledFont(size: 13)
				.foregroundColor(.purple)
		}
		.help("Fix with Claude in a new terminal tab")
		.accessibilityLabel("Fix with Claude")
	}

	/// The menu's entries, shared with the submenu in the row's "⋯" menu.
	@PopUpMenuBuilder
	static func entries(
		problems: [PullRequestProblem],
		onFix: @escaping @MainActor ([PullRequestProblem.Kind]) -> Void
	) -> [PopUpMenuEntry] {
		PopUpMenuEntry.section("Fix with Claude") {
			for problem in problems {
				PopUpMenuAction(problem.menuTitle, systemImage: problem.systemImage) {
					onFix([problem.kind])
				}
			}
			if problems.count > 1 {
				PopUpMenuEntry.divider
				PopUpMenuAction("Fix All", systemImage: systemImage) {
					onFix(problems.map(\.kind))
				}
			}
		}
	}
}

#Preview {
	FixWithClaudeMenu(
		problems: [.conflicts, .failedPipeline(url: nil), .unresolvedDiscussions(3)],
		onFix: { _ in }
	)
	.padding()
}
