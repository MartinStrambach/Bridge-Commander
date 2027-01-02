import AppUI
import GitHosting
import SwiftUI
import ToolsIntegration

/// Says that the branch's open PR/MR conflicts with its target branch, and opens it in the browser.
///
/// Shared by `RepositoryRowView` and the terminal header (`TerminalPanelView`). Callers show it only
/// while there are conflicts (`RepositoryRowReducer.State.prConflictsUrl`), whatever the pipeline is
/// doing: a conflicting PR may have none.
struct MergeConflictsButton: View {
	static let systemImageName = "arrow.triangle.merge"

	let url: URL
	let provider: PullRequestProvider?

	var body: some View {
		ActionButton(
			icon: .systemImage(Self.systemImageName),
			tooltip: tooltip,
			color: .statusError
		) {
			openInBrowser(url)
		}
	}

	var tooltip: String {
		let noun = provider == .gitlab ? "merge request" : "pull request"
		return "Conflicts with the target branch — open \(noun)"
	}
}

#Preview {
	MergeConflictsButton(url: URL(string: "https://github.com")!, provider: .github)
		.padding()
}
