import AppUI
import ComposableArchitecture
import SwiftUI

/// Above the branch's files: how many unresolved discussions there are, why they could not be read,
/// and the ones that are about none of the files. Empty when there is nothing to say.
struct ReviewDiscussionsBar: View {
	let store: StoreOf<RepositoryDetail>

	@State private var isExpanded = false

	private var discussions: ReviewDiscussions.State { store.discussions }

	var body: some View {
		VStack(alignment: .leading, spacing: 4) {
			if let failure = discussions.failure {
				Label(failure, systemImage: "exclamationmark.triangle")
					.foregroundStyle(Color.statusWarning)
					.textSelection(.enabled)
			}
			if discussions.discussions == nil, discussions.isLoading {
				Label("Reading the unresolved discussions…", systemImage: "bubble.left.and.bubble.right")
					.foregroundStyle(.secondary)
			}
			if let count = discussions.discussions?.count, count > 0 {
				summary(count: count)
			}
			if isExpanded, !store.discussionsElsewhere.isEmpty {
				ScrollView {
					VStack(spacing: 8) {
						ForEach(store.discussionsElsewhere) { discussion in
							DiffDiscussionCard(
								discussion: discussion,
								isChosen: store.diffViewer.chosenDiscussionIds.contains(discussion.id),
								onChoose: { store.send(.diffViewer(.discussionChosen(discussion.id, $0))) }
							)
						}
					}
				}
				.scrollBounceBehavior(.basedOnSize)
				.frame(maxHeight: 260)
				.fixedSize(horizontal: false, vertical: true)
			}
		}
		.scaledFont(.caption)
		.frame(maxWidth: .infinity, alignment: .leading)
		.padding(.horizontal)
		.padding(.vertical, isEmpty ? 0 : 6)

		if !isEmpty {
			Divider()
		}
	}

	private var isEmpty: Bool {
		discussions.failure == nil
			&& (discussions.discussions.map(\.isEmpty) ?? !discussions.isLoading)
	}

	private func summary(count: Int) -> some View {
		HStack(spacing: 8) {
			Label(
				count == 1 ? "1 unresolved discussion" : "\(count) unresolved discussions",
				systemImage: "bubble.left.and.bubble.right"
			)
			.foregroundStyle(.secondary)

			let elsewhere = store.discussionsElsewhere.count
			if elsewhere > 0 {
				Button(isExpanded ? "Hide the \(elsewhere) Not on These Files" : "Show \(elsewhere) Not on These Files") {
					isExpanded.toggle()
				}
				.buttonStyle(.link)
			}
		}
	}
}
