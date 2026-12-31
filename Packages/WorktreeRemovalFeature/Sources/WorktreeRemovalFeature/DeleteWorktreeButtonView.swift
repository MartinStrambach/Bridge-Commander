import ComposableArchitecture
import SwiftUI
import AppUI

public struct DeleteWorktreeButtonView: View {
	@Bindable
	var store: StoreOf<DeleteWorktreeButtonReducer>

	public init(store: StoreOf<DeleteWorktreeButtonReducer>) {
		self.store = store
	}

	public var body: some View {
		ActionButton(
			icon: .systemImage("trash"),
			tooltip: "Remove worktree",
			color: .statusError,
			action: { store.send(.showConfirmation) }
		)
		.opacity(store.isRemoving ? 0 : 1)
		.overlay {
			if store.isRemoving {
				ProgressView()
					.scaleEffect(0.5)
			}
		}
		.disabled(store.isRemoving)
		.sheet(item: $store.scope(\.$confirmationSheet, action: \.confirmationSheet)) { confirmStore in
			DeleteWorktreeConfirmationView(store: confirmStore)
		}
		.alert($store.scope(\.$errorAlert, action: \.errorAlert))
		.alert($store.scope(\.$removalWarningAlert, action: \.removalWarningAlert))
	}
}
