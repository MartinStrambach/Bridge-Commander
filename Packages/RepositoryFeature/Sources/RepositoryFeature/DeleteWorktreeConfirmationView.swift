import AppUI
import ComposableArchitecture
import SwiftUI

struct DeleteWorktreeConfirmationView: View {
	@Bindable
	var store: StoreOf<DeleteWorktreeConfirmationReducer>

	var body: some View {
		VStack(spacing: 20) {
			Image(systemName: "trash")
				.scaledFont(size: 32)
				.foregroundStyle(.secondary)

			Text("Remove Worktree")
				.scaledFont(.title2)
				.fontWeight(.medium)

			// Every multi-line text grows vertically: the sheet sizes itself from its content, and
			// without this it truncates them to one line at the fixed width.
			Text(description)
				.foregroundStyle(.secondary)
				.multilineTextAlignment(.center)
				.fixedSize(horizontal: false, vertical: true)

			Text(store.name)
				.scaledFont(.body, design: .monospaced)
				.multilineTextAlignment(.center)
				.fixedSize(horizontal: false, vertical: true)
				.padding(.horizontal)
				.padding(.vertical, 8)
				.background(Color.secondary.softFill)
				.cornerRadius(CornerRadius.control)
				.frame(maxWidth: .infinity)

			// Nothing is left that could hold uncommitted changes.
			if !store.isFolderMissing {
				Toggle(isOn: $store.forceRemoval) {
					VStack(alignment: .leading, spacing: 4) {
						Text("Force removal")
							.scaledFont(.body)
						Text("Remove even if there are uncommitted changes")
							.scaledFont(.caption)
							.foregroundStyle(.secondary)
							.fixedSize(horizontal: false, vertical: true)
					}
				}
				.toggleStyle(.checkbox)
				.frame(maxWidth: .infinity, alignment: .leading)
				.padding(.horizontal)
			}

			Toggle(isOn: $store.deleteLocalBranch) {
				VStack(alignment: .leading, spacing: 4) {
					Text("Delete local branch")
						.scaledFont(.body)
					Text("Also delete the checked-out branch, even if it is unmerged; the default branch is never deleted")
						.scaledFont(.caption)
						.foregroundStyle(.secondary)
						.fixedSize(horizontal: false, vertical: true)
				}
			}
			.toggleStyle(.checkbox)
			.frame(maxWidth: .infinity, alignment: .leading)
			.padding(.horizontal)

			HStack(spacing: 12) {
				Button("Cancel") {
					store.send(.cancelTapped)
				}
				.keyboardShortcut(.cancelAction)
				.buttonStyle(.scaledBordered)

				Button("Remove", role: .destructive) {
					store.send(.confirmTapped(
						forceRemoval: store.forceRemoval,
						deleteLocalBranch: store.deleteLocalBranch
					))
				}
				.keyboardShortcut(.defaultAction)
				.buttonStyle(.scaledBorderedProminent)
				.tint(.statusError)
			}
		}
		.padding(24)
		.frame(width: 400)
	}

	/// Names everything the removal deletes.
	private var description: String {
		let folders = switch (store.isFolderMissing, store.deletesDerivedData) {
		case (false, false): "Deletes the worktree's folder."
		case (false, true): "Deletes the worktree's folder and its Xcode DerivedData."
		case (true, false): "The worktree's folder is already gone. This clears it from the repository."
		case (true, true):
			"The worktree's folder is already gone. This clears it from the repository and deletes its Xcode DerivedData."
		}
		return folders + " The branch stays unless you delete it below."
	}
}

#Preview {
	DeleteWorktreeButtonView(
		store: Store(
			initialState: DeleteWorktreeButtonReducer.State(
				name: "worktree",
				path: "/path/to/worktree",
				defaultBranch: ""
			),
			reducer: {
				DeleteWorktreeButtonReducer()
			}
		)
	)
}
