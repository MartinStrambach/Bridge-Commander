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

				if store.hasChanges {
					LineStatsView(addedLines: store.totalAddedLines, removedLines: store.totalRemovedLines)
						.help("Total added/removed lines across staged and unstaged changes")
				}

				Spacer()

				if !store.staged.files.isEmpty {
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
			if store.mergeStatus.isMergeInProgress {
				MergeStatusBannerView(store: store.scope(\.mergeStatus, action: \.mergeStatus))
			}

			// Main Content
			NavigationSplitView(columnVisibility: .constant(.all)) {
				// Left: File Changes Lists (Staged and Unstaged)
				VSplitView {
					FileChangeListView(store: store.scope(\.staged, action: \.staged))
						.frame(minHeight: 100)
					FileChangeListView(store: store.scope(\.unstaged, action: \.unstaged))
						.frame(minHeight: 100)
				}
				.navigationSplitViewColumnWidth(min: 250, ideal: 350, max: 500)
			} detail: {
				FileDiffViewerView(store: store.scope(\.diffViewer, action: \.diffViewer))
			}
		}
		.task {
			store.send(.loadChanges)
		}
		.onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
			store.send(.loadChanges)
		}
		.sheet(item: $store.scope(\.$alert, action: \.alert)) { alertStore in
			ScrollableAlertView(store: alertStore)
		}
		.sheet(item: $store.scope(\.$commitSheet, action: \.commitSheet)) { commitStore in
			CommitView(store: commitStore)
		}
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
