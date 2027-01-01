import AppUI
import ComposableArchitecture
import GitCore
import SwiftUI

struct MergeStatusBannerView: View {
	let operation: GitOngoingOperation
	@Bindable
	var store: StoreOf<MergeStatus>

	var body: some View {
		BannerView(
			icon: "arrow.triangle.merge",
			title: "\(operation.title) in Progress",
			actionLabel: "Finish Merge",
			actionSystemImage: "checkmark.circle",
			actionHelp: "Complete merge with git commit --no-edit",
			destructiveActionLabel: "Abort \(operation.title)",
			destructiveActionSystemImage: "xmark.circle",
			destructiveActionHelp: "Go back to before the \(operation.name) with git \(operation.rawValue) --abort",
			isLoading: store.isLoading,
			onAction: store.canFinish ? { store.send(.finishMergeButtonTapped) } : nil,
			onDestructiveAction: store.canWrite ? { store.send(.abortButtonTapped) } : nil
		)
		.confirmationDialog($store.scope(\.$confirmationDialog, action: \.confirmationDialog))
	}
}
