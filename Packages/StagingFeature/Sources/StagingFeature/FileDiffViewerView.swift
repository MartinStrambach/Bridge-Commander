import AppUI
import ComposableArchitecture
import GitCore
import SwiftUI

struct FileDiffViewerView: View {
	let store: StoreOf<FileDiffViewer>

	var body: some View {
		VStack(spacing: 0) {
			diffContent
			DiffNotesBar(store: store)
		}
	}

	@ViewBuilder
	private var diffContent: some View {
		if let diff = store.displayDiff {
			diffViewer(for: diff)
				.id(diff.fileChange.id)
		}
		else if let failure = store.loadFailure {
			EmptyStateView(
				title: "Could Not Read the Diff",
				systemImage: "exclamationmark.triangle",
				description: "\(failure.path) has changes, but they could not be read.\n\(failure.message)"
			)
			.textSelection(.enabled)
			.background(Color(nsColor: .textBackgroundColor))
		}
		else {
			EmptyStateView(
				title: "No File Selected",
				systemImage: "doc.text.magnifyingglass",
				description: "Select a file to view its changes"
			)
			.background(Color(nsColor: .textBackgroundColor))
		}
	}

	@ViewBuilder
	private func diffViewer(for diff: AppUI.FileDiff) -> some View {
		let selection = Binding(
			get: { store.selectedLineIds },
			set: { store.send(.lineSelectionChanged($0)) }
		)
		if store.displayVersion.isBranch {
			DiffViewer(
				diff: diff,
				selection: selection,
				discussions: store.displayDiscussions,
				chosenDiscussionIDs: store.chosenDiscussionIds,
				onChooseDiscussion: { store.send(.discussionChosen($0, $1)) }
			)
		}
		else {
			DiffViewer(
				diff: diff,
				isStaged: store.displayVersion == .staged,
				selection: selection,
				onStageHunk: { store.send(.stageHunk(hunkId: $0.id)) },
				onUnstageHunk: { store.send(.unstageHunk(hunkId: $0.id)) },
				onDiscardHunk: { store.send(.discardHunk(hunkId: $0.id)) }
			)
		}
	}
}
