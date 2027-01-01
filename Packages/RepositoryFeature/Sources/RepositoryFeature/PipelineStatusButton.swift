import AppUI
import GitHosting
import SwiftUI
import ToolsIntegration

/// Opens the PR/MR's pipeline (on GitHub, the list of its checks) in the browser, with a status-aware icon and color.
/// Mirrors `PullRequestButton`: the SF Symbol name comes from `PipelineState.systemImageName`
/// (in GitHosting, unit-tested); color and tooltip are SwiftUI-only and live here.
///
/// A merge train pipeline still in progress shows a tram instead of the running/clock
/// icon, and the tooltip names it and the MR's place on the train.
struct PipelineStatusButton: View {
	let url: URL
	let state: PipelineState
	let provider: PullRequestProvider?
	var isMergeTrain = false
	var mergeTrain: MergeTrainStatus?

	var body: some View {
		ActionButton(
			icon: .systemImage(systemImageName),
			tooltip: tooltip,
			color: color
		) {
			openInBrowser(url)
		}
	}

	var systemImageName: String {
		state.systemImageName(isMergeTrain: isMergeTrain)
	}

	var tooltip: String {
		let name = isMergeTrain ? "Merge train pipeline" : "Pipeline"
		let train = mergeTrain.map { " · \($0.summary)" } ?? ""
		return "\(name): \(state.rawValue)\(train) — open in \(provider == .github ? "GitHub" : "GitLab")"
	}

	private var color: Color {
		switch state {
		case .success:
			.statusSuccess
		case .failed:
			.statusError
		case .running:
			.statusInfo
		case .pending,
		     .created,
		     .preparing,
		     .waitingForResource,
		     .scheduled:
			.statusWarning
		case .canceled,
		     .skipped,
		     .manual:
			.gray
		}
	}
}
