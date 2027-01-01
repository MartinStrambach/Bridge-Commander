import AppSettings
import AppUI
import ComposableArchitecture
import GitHosting
import SwiftUI
import ToolsIntegration

public struct MergedWorktreeCleanupView: View {
	let store: StoreOf<MergedWorktreeCleanupReducer>

	public init(store: StoreOf<MergedWorktreeCleanupReducer>) {
		self.store = store
	}

	public var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			header
				.padding(20)
			Divider()
			content
				.frame(maxWidth: .infinity, maxHeight: .infinity)
			Divider()
			footer
				.padding(20)
		}
		.frame(
			minWidth: 560,
			idealWidth: 720,
			maxWidth: .infinity,
			minHeight: 380,
			idealHeight: 520,
			maxHeight: .infinity
		)
		// A removal under way has to report somewhere.
		.interactiveDismissDisabled(store.isRemoving)
		.task { await store.send(.task).finish() }
	}

	private var header: some View {
		VStack(alignment: .leading, spacing: 4) {
			Text("Clean Up Merged Worktrees")
				.scaledFont(.title2)
				.fontWeight(.medium)
			Text("Worktrees of \(store.repositoryName) whose pull request is merged. Those that are safe to remove are ticked.")
				.scaledFont(.callout)
				.foregroundStyle(.secondary)
				.fixedSize(horizontal: false, vertical: true)
			ForEach(store.checkErrors, id: \.self) { message in
				Label("Some worktrees could not be checked: \(message)", systemImage: "exclamationmark.triangle.fill")
					.scaledFont(.callout)
					.foregroundStyle(Color.statusWarning)
					.fixedSize(horizontal: false, vertical: true)
			}
		}
	}

	@ViewBuilder
	private var content: some View {
		if !store.worktrees.isEmpty {
			List(store.worktrees) { worktree in
				MergedWorktreeRow(
					worktree: worktree,
					isBeingRemoved: store.phase == .removing(worktree.id),
					wasSkipped: store.phase == .finished && worktree.outcome == nil && store.queue.contains(worktree.id),
					canChangeSelection: store.phase == .checking || store.phase == .choosing,
					onSelectionChange: { store.send(.selectionChanged(id: worktree.id, isSelected: $0)) }
				)
			}
		}
		else if store.phase == .checking {
			ProgressView()
		}
		else {
			EmptyStateView(
				title: "Nothing to Clean Up",
				systemImage: "checkmark.circle",
				description: store.checkErrors.isEmpty
					? "No worktree of this repository has a merged pull request."
					: "None of the worktrees that could be checked has a merged pull request."
			)
		}
	}

	private var footer: some View {
		HStack(spacing: 12) {
			status
				.scaledFont(.callout)
				.foregroundStyle(.secondary)
			// Not a flexible frame on the status, which has nothing to show for an empty list and
			// would then let the buttons slide to the leading edge.
			Spacer(minLength: 0)

			// One button through every phase, so its shortcut is registered from the start: one added
			// while the sheet is up can miss its key.
			Button(closeTitle) {
				store.send(store.isRemoving ? .stopTapped : .closeTapped)
			}
			.keyboardShortcut(.cancelAction)
			.buttonStyle(.scaledBordered)
			.disabled(store.isRemoving && store.isStopping)
			.help(store.isRemoving ? "Finishes the worktree being removed and leaves the rest" : "")

			if store.phase == .checking || (store.phase == .choosing && !store.worktrees.isEmpty) {
				Button(removeTitle, role: .destructive) {
					store.send(.removeTapped)
				}
				.buttonStyle(.scaledBorderedProminent)
				.tint(.statusError)
				.disabled(store.phase == .checking || store.selectedCount == 0)
			}
		}
	}

	private var closeTitle: String {
		switch store.phase {
		case .checking: "Cancel"
		case .choosing: store.worktrees.isEmpty ? "Close" : "Cancel"
		case .removing: store.isStopping ? "Stopping…" : "Stop"
		case .finished: "Done"
		}
	}

	private var removeTitle: String {
		switch store.selectedCount {
		case 0: "Remove"
		case 1: "Remove 1 Worktree"
		default: "Remove \(store.selectedCount) Worktrees"
		}
	}

	@ViewBuilder
	private var status: some View {
		switch store.phase {
		case .checking:
			HStack(spacing: 8) {
				ProgressView()
					.controlSize(.small)
				Text("Checking \(min(store.checkedCount + 1, store.targets.count)) of \(store.targets.count)")
					.monospacedDigit()
			}

		case .choosing:
			if !store.worktrees.isEmpty {
				Text(consequences)
					.fixedSize(horizontal: false, vertical: true)
			}

		case .removing:
			Text("Removing \(min(store.endedCount + 1, store.queue.count)) of \(store.queue.count)")
				.monospacedDigit()

		case .finished:
			Text("Removed \(store.removedCount) of \(store.queue.count)")
				.monospacedDigit()
		}
	}

	/// Names everything the removal takes, like the single delete's sheet.
	private var consequences: String {
		let deleted = store.deleteDerivedDataOnWorktreeDelete
			? "the folder, the local branch and the Xcode DerivedData"
			: "the folder and the local branch"
		return "Deletes \(deleted) of each ticked worktree, and closes its terminal tabs. "
			+ "Files git ignores, such as local configuration, go with the folder."
	}
}

private struct MergedWorktreeRow: View {
	let worktree: MergedWorktree
	let isBeingRemoved: Bool
	/// It was to be removed, and its turn never came.
	let wasSkipped: Bool
	let canChangeSelection: Bool
	let onSelectionChange: (Bool) -> Void

	var body: some View {
		HStack(alignment: .firstTextBaseline, spacing: 10) {
			indicator
				.frame(width: 20)

			VStack(alignment: .leading, spacing: 4) {
				Text(worktree.title)
					.scaledFont(.headline)
					.lineLimit(2)
				HStack(spacing: 4) {
					Image(systemName: "arrow.trianglehead.branch")
					Text(worktree.branchName)
						.lineLimit(1)
						.truncationMode(.middle)
				}
				.scaledFont(.caption, design: .monospaced)
				.foregroundStyle(.secondary)
				.help(worktree.path)

				ForEach(notes, id: \.text) { note in
					Text(note.text)
						.scaledFont(.caption)
						.foregroundStyle(note.color)
						.textSelection(.enabled)
						.fixedSize(horizontal: false, vertical: true)
				}
			}
			.frame(maxWidth: .infinity, alignment: .leading)

			if let ticketState = worktree.ticketState {
				RowChip(
					systemImage: "ticket.fill",
					text: ticketState.title,
					color: ticketState.color,
					help: worktree.ticketId
				)
			}
			pullRequestChip
		}
		.padding(.vertical, 6)
	}

	@ViewBuilder
	private var indicator: some View {
		switch worktree.outcome {
		case .removed(warnings: []):
			Image(systemName: "checkmark.circle.fill")
				.foregroundStyle(Color.statusSuccess)
				.accessibilityLabel("Removed")

		case .removed:
			Image(systemName: "exclamationmark.circle.fill")
				.foregroundStyle(Color.statusWarning)
				.accessibilityLabel("Removed with warnings")

		case .failed:
			Image(systemName: "xmark.circle.fill")
				.foregroundStyle(Color.statusError)
				.accessibilityLabel("Not removed")

		case nil:
			if isBeingRemoved {
				ProgressView()
					.controlSize(.small)
			}
			else {
				Toggle(
					"Remove \(worktree.branchName)",
					isOn: Binding(get: { worktree.isSelected }, set: { onSelectionChange($0) })
				)
				.toggleStyle(.checkbox)
				.labelsHidden()
				.disabled(!canChangeSelection || !worktree.canBeRemoved)
			}
		}
	}

	private var notes: [(text: String, color: Color)] {
		switch worktree.outcome {
		case let .removed(warnings):
			warnings.isEmpty
				? [("Removed", .secondary)]
				: [("Removed, but:", .statusWarning)] + warnings.map { ($0, .statusWarning) }
		case let .failed(message):
			[("Not removed: \(message)", .statusError)]
		case nil:
			(wasSkipped ? [("Skipped", .secondary)] : []) + worktree.obstacles.map { ($0.explanation, .statusWarning) }
		}
	}

	@ViewBuilder
	private var pullRequestChip: some View {
		let chip = RowChip(systemImage: "arrow.triangle.merge", text: worktree.pullRequestLabel, color: .purple)
		if let url = URL(string: worktree.pullRequestURL) {
			Link(destination: url) { chip }
				.environment(\.openURL, OpenURLAction { url in
					openInBrowser(url)
					return .handled
				})
				.pointerStyle(.link)
				.help(worktree.provider == .gitlab ? "Open merge request in GitLab" : "Open pull request in GitHub")
		}
		else {
			chip
		}
	}
}

#Preview {
	let url = "https://github.com/example/app/pull/"
	func worktree(_ name: String, _ number: Int, changes: Int = 0) -> MergedWorktree {
		var worktree = MergedWorktree(
			path: "/worktrees/\(name)",
			title: name,
			branchName: name,
			isFolderMissing: false,
			pullRequestURL: url + "\(number)",
			provider: .github,
			ticketId: "MOB-\(number)",
			ticketState: .done,
			mergedCommit: "a",
			localCommit: "a",
			changeCount: changes
		)
		worktree.isSelected = worktree.isSafeToRemove
		return worktree
	}
	var state = MergedWorktreeCleanupReducer.State(
		groupId: "/projects/app",
		repositoryPath: "/projects/app",
		repositoryName: "app",
		defaultBranch: "main",
		youtrackBaseURL: "",
		targets: [],
		workingPaths: []
	)
	state.phase = .choosing
	state.worktrees = [worktree("MOB-12_search", 12), worktree("MOB-14_login", 14, changes: 3)]
	return MergedWorktreeCleanupView(store: Store(initialState: state) { EmptyReducer() })
}
