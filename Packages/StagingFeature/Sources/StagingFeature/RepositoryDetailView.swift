import AppKit
import AppUI
import ComposableArchitecture
import GitCore
import SwiftUI

public struct RepositoryDetailView: View {
	@Bindable
	var store: StoreOf<RepositoryDetail>

	public init(store: StoreOf<RepositoryDetail>) {
		self.store = store
	}

	public var body: some View {
		VStack(spacing: 0) {
			// Custom Header
			HStack {
				Text("Repository Changes")
					.scaledFont(.title2)
					.fontWeight(.semibold)

				scopePicker

				if store.changesScope == .uncommitted, let count = store.discussions.count, count > 0 {
					Button {
						store.send(.scopeChanged(.wholeBranch))
					} label: {
						Label("\(count)", systemImage: "bubble.left.and.bubble.right")
					}
					.buttonStyle(.scaledAutomatic)
					.help(count == 1
						? "Show the unresolved discussion in the whole branch's changes"
						: "Show the \(count) unresolved discussions in the whole branch's changes")
				}

				if store.hasChanges {
					LineStatsView(addedLines: store.totalAddedLines, removedLines: store.totalRemovedLines)
						.help(store.changesScope == .uncommitted
							? "Total added/removed lines across staged and unstaged changes"
							: "Total added/removed lines on this branch")
				}

				Spacer()

				if store.canCommit {
					Button {
						store.send(.commitButtonTapped)
					} label: {
						Label("Commit", systemImage: "checkmark.circle")
					}
					.help("Commit staged changes")
				}

				if store.isPushing || store.unpushedCommitsCount > 0 {
					Button {
						store.send(.pushButtonTapped)
					} label: {
						Label("Push (\(store.unpushedCommitsCount))", systemImage: "arrow.up.circle.fill")
							.opacity(store.isPushing ? 0 : 1)
							.overlay {
								if store.isPushing {
									ProgressView()
										.scaleEffect(0.4)
								}
							}
					}
					.tint(.statusInfo)
					.help(store.isPushing
						? "Pushing commits to remote…"
						: "Push \(store.unpushedCommitsCount) unpushed commit(s) to remote")
						.disabled(store.isPushing)
				}

				Button {
					store.send(.openTerminalButtonTapped)
				} label: {
					Label("Terminal", systemImage: "terminal")
				}
				.help("Open in Terminal")

				Button {
					store.send(.loadChanges)
				} label: {
					Image(systemName: "arrow.clockwise")
						.opacity(store.isLoadingChanges ? 0 : 1)
						.overlay {
							if store.isLoadingChanges {
								ProgressView()
									.scaleEffect(0.4)
							}
						}
				}
				.keyboardShortcut("r", modifiers: .command)
				.help(store.isLoadingChanges ? "Refreshing changes…" : "Refresh changes (⌘R)")
				.disabled(store.isLoadingChanges)

				Button("Close") {
					store.send(.cancelButtonTapped)
				}
				.buttonStyle(.scaledAutomatic)
				.keyboardShortcut(.cancelAction)
			}
			.padding()
			.background(Color(nsColor: .windowBackgroundColor))

			Divider()

			// Merge Status Banner
			if let operation = store.mergeStatus.ongoingOperation {
				MergeStatusBannerView(operation: operation, store: store.scope(\.mergeStatus, action: \.mergeStatus))
			}

			// Main Content
			if case let .failure(problem) = store.branchReview {
				EmptyStateView(
					title: problem.title,
					systemImage: "arrow.triangle.branch",
					description: problem.explanation
				)
			}
			else {
				if case let .success(review) = store.branchReview {
					BranchReviewBar(review: review)
					ReviewDiscussionsBar(store: store)
				}
				changes
			}
		}
		.task {
			store.send(.loadChanges)
		}
		.onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
			store.send(.loadChanges)
		}
		.scrollableAlert(store.alert, onDismiss: { store.send(.alertDismissed) })
		.sheet(item: $store.scope(\.$commitSheet, action: \.commitSheet)) { commitStore in
			CommitView(store: commitStore)
		}
	}

	private var scopePicker: some View {
		Picker("Changes to show", selection: $store.changesScope.sending(\.scopeChanged)) {
			ForEach(ChangesScope.allCases, id: \.self) { scope in
				Text(scope.title).tag(scope)
			}
		}
		.pickerStyle(.segmented)
		.labelsHidden()
		.fixedSize()
		.help("Whole Branch shows everything since the branch left its base branch, uncommitted changes included")
	}

	private var changes: some View {
		NavigationSplitView(columnVisibility: .constant(.all)) {
			// Left: File Changes Lists (Staged and Unstaged, or the branch's files)
			Group {
				switch store.changesScope {
				case .uncommitted:
					VSplitView {
						FileChangeListView(store: store.scope(\.staged, action: \.staged))
							.frame(minHeight: 100)
						FileChangeListView(store: store.scope(\.unstaged, action: \.unstaged))
							.frame(minHeight: 100)
					}
				case .wholeBranch:
					FileChangeListView(store: store.scope(\.branch, action: \.branch))
				}
			}
			.navigationSplitViewColumnWidth(min: 250, ideal: 350, max: 500)
		} detail: {
			FileDiffViewerView(store: store.scope(\.diffViewer, action: \.diffViewer))
		}
	}
}

// MARK: - Branch Review Bar

/// What the whole branch is compared with, and what to know when reading it.
private struct BranchReviewBar: View {
	let review: GitBranchReview

	var body: some View {
		VStack(alignment: .leading, spacing: 4) {
			Label(review.baseDescription, systemImage: "arrow.triangle.branch")
				.foregroundStyle(.secondary)
			ForEach(review.remarks, id: \.self) { remark in
				Label(remark, systemImage: "exclamationmark.triangle")
					.foregroundStyle(Color.statusWarning)
			}
		}
		.scaledFont(.caption)
		.textSelection(.enabled)
		.frame(maxWidth: .infinity, alignment: .leading)
		.padding(.horizontal)
		.padding(.vertical, 6)

		Divider()
	}
}

// MARK: - Preview

#Preview {
	RepositoryDetailView(
		store: Store(
			initialState: RepositoryDetail.State(
				repositoryPath: "/Users/test/repo",
				iosSubfolderPath: "",
			)
		) {
			RepositoryDetail()
		}
	)
}
